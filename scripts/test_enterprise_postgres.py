"""Run the KOffice document-ledger migration against an isolated PostgreSQL 16."""
import concurrent.futures
from contextlib import contextmanager
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
MIGRATION = ROOT / "deploy/postgres/001_document_ledger.sql"
OUT = ROOT / "target/verification/enterprise-postgres"
IMAGE = "postgres:16-alpine"


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def docker(*args, sql=None, fail=False):
    p = subprocess.run(["docker", *args], input=sql, capture_output=True, text=True, timeout=60)
    if fail:
        require(p.returncode != 0 and fail in p.stderr, f"Expected {fail!r}, got {p.stderr} {p.stdout}")
    else:
        require(p.returncode == 0, p.stderr)
    return p.stdout.strip()


def ready(container):
    for _ in range(80):
        if docker("exec", container, "sh", "-c",
                  'test "$(cat /proc/1/comm)" = postgres && pg_isready -q -U postgres && echo ready || :') == "ready":
            return
        time.sleep(0.25)
    raise RuntimeError("PostgreSQL did not become ready")


@contextmanager
def temporary_database():
    # The anonymous PGDATA volume survives one restart, then is removed by
    # exact container ID. No host directories, forwarded ports or shared DBs.
    image_id = docker("image", "inspect", IMAGE, "--format", "{{.Id}}")
    name = "ko-postgres-" + uuid.uuid4().hex
    cid = docker("create", "--network=none", "--name", name,
                 "-e", "POSTGRES_HOST_AUTH_METHOD=trust", image_id,
                 "postgres", "-c", "listen_addresses=")
    try:
        docker("start", cid)
        ready(cid)
        yield cid, image_id
    finally:
        docker("rm", "-f", "-v", cid)


def digest(value):
    return hashlib.sha256(value.encode()).hexdigest()


def artifact(n, tenant="acme", doc="contract"):
    sha = digest("fixture-" + str(n))
    return dict(bucket="office-demo", key=f"{tenant}/{doc}/{sha}", version_id=f"s3-v{n}", sha256=sha, bytes=256+n)


def quote(value):
    return "'" + value.replace("'", "''") + "'"


def submit(actor, op, action, payload, tenant="acme", doc="contract"):
    args = (tenant, doc, actor, op, action, json.dumps(payload))
    return "SELECT koffice.submit(" + ",".join(map(quote, args)) + ");"


def execute_tests(container):
    def sql(query, actor="postgres", fail=False):
        return docker("exec", "-i", container, "psql", "-XqAt", "-U", actor, "-d", "postgres",
                      "-v", "ON_ERROR_STOP=1", sql=query, fail=fail)

    passed = []

    def check(condition, title):
        require(condition, title)
        passed.append(title)

    def deny(actor, query, error, title):
        sql(query, actor, fail=error)
        passed.append(title)

    def write(actor, op, verb, body, expected, **kwargs):
        result = sql(submit(actor, op, verb, body, **kwargs), actor)
        check(result == str(expected), f"{verb}.{op}.{actor}")

    def read(actor, published=True):
        value = sql(f"SELECT koffice.read_version('acme','contract','{actor}',{str(published).lower()});", actor)
        return json.loads(value) if value else None

    version = sql("SHOW server_version_num")
    check(160000 <= int(version) < 170000, "postgres16")
    sql("CREATE ROLE koffice_service NOLOGIN; CREATE ROLE migration_owner NOLOGIN; "
        "GRANT CREATE ON DATABASE postgres TO migration_owner;")
    migration = MIGRATION.read_text(encoding="utf-8")
    sql("SET ROLE migration_owner;\n" + migration)
    deny("postgres", "SET ROLE migration_owner;\n" + migration, "already exists", "repeat_migration_blocked")
    actors = ["alice", "bob", "reviewer", "alternate", "viewer", "other"]
    for actor in actors:
        tenant = "beta" if actor == "other" else "acme"
        creator = "true" if actor in ("alice", "other") else "false"
        sql(f"CREATE ROLE {actor} LOGIN IN ROLE koffice_service; "
            f"INSERT INTO koffice.principals VALUES ('{actor}','{tenant}','{actor}',{creator});")
    seed = dict(object=artifact(0))
    write("alice", "init", "create", seed, 0)
    write("other", "init", "create", dict(object=artifact(0, "beta")), 0, tenant="beta")
    deny("bob", submit("alice", "spoof", "create", seed), "forbidden", "login_binding")
    deny("other", submit("other", "spoof", "edit", {}), "forbidden", "tenant_scope")
    deny("alice", "DELETE FROM koffice.audit", "permission denied", "immutable_audit")
    deny("bob", "UPDATE koffice.documents SET head=0", "permission denied", "no_direct_dml")
    deny("bob", "SELECT koffice.register_object('acme','contract','{}')", "permission denied", "private_helper")
    for actor, role in (("bob", "editor"), ("reviewer", "reviewer"), ("alternate", "reviewer"), ("viewer", "viewer")):
        write("alice", f"grant-{actor}", "member", dict(member=actor, role=role), 0)
    check(read("viewer") is None and read("viewer", False) is None, "no_draft_read")
    check(read("alice", False) == dict(artifact(0), revision=0), "initial_object")
    deny("bob", submit("bob", "promote", "member", dict(member="bob", role="owner")), "forbidden", "no_escalation")

    def edit(n, base):
        return dict(base=base, digest=digest(f"command-{n}"), object=artifact(n))

    change = edit(1, 0)
    deny("viewer", submit("viewer", "read-only", "edit", change), "forbidden", "viewer_cannot_edit")
    invalid = edit(1, 0)
    invalid["object"]["version_id"] = "null"
    deny("bob", submit("bob", "invalid", "edit", invalid), "check constraint", "no_unversioned_objects")
    deny("bob", submit("bob", "invalid", "edit", dict(change, object=artifact(1, "beta"))),
         "check constraint", "object_tenant_path")
    deny("bob", submit("bob", "invalid", "edit", dict(change, prompt="raw text")),
         "invalid_payload", "no_prompt_in_metadata")
    sql("BEGIN;" + submit("bob", "aborted", "edit", change) + "ROLLBACK;", "bob")
    check(sql("SELECT count(*) FROM koffice.objects WHERE tenant='acme'") == "1"
          and read("alice", False)["revision"] == 0, "transaction_rollback")
    write("bob", "manual", "edit", change, 1)
    conflict = dict(edit(1, 1), object=dict(artifact(1), bytes=500))
    deny("bob", submit("bob", "conflict", "edit", conflict), "object_conflict", "immutable_object_metadata")
    deny("bob", submit("bob", "manual", "edit", edit(2, 0)), "operation_conflict", "idempotency_payload")
    deny("alice", submit("alice", "manual", "edit", change), "operation_conflict", "idempotency_actor")
    deny("bob", submit("bob", "stale", "edit", change), "stale_revision", "stale_edit")

    def request(base, n, purpose="ai", expires=None):
        data = dict(base=base, reviewer="reviewer", expires_ms=expires or int(time.time()*1000)+120000,
                    digest=digest(f"proposal-{n}") if purpose == "ai" else artifact(n)["sha256"])
        if purpose == "ai":
            data["object"] = artifact(n)
        return data

    ai = request(1, 2)
    vote = dict(review="proposal", digest=ai["digest"])
    write("bob", "proposal", "request_ai", ai, 1)
    review_query = "SELECT koffice.read_review('acme','contract','{}','proposal')"
    preview = json.loads(sql(review_query.format("reviewer"), "reviewer"))
    check(preview == dict(ai, requester="bob", purpose="request_ai", review="proposal")
          and sql(review_query.format("alternate"), "alternate") == ""
          and sql(review_query.format("reviewer"), "bob") == "", "reviewer_only_preview")
    deny("alternate", submit("alternate", "other-review", "approve", vote), "wrong_reviewer", "assigned_reviewer")
    deny("bob", submit("bob", "self", "approve", vote), "forbidden", "no_self_review")
    deny("bob", submit("bob", "early", "apply_ai", vote), "approval_required", "no_early_apply")
    deny("reviewer", submit("reviewer", "altered", "approve", dict(vote, digest=digest("different"))),
         "invalid_review", "digest_binding")
    write("reviewer", "yes", "approve", vote, 1)
    check(sql(review_query.format("reviewer"), "reviewer") == "", "decided_review_closed")
    deny("alice", submit("alice", "steal", "apply_ai", vote), "approval_required", "requester_binding")
    deny("bob", submit("bob", "replace", "apply_ai", dict(vote, object=artifact(3))),
         "invalid_payload", "cannot_substitute_approved_output")
    write("bob", "apply", "apply_ai", vote, 2)
    check(read("alice", False) == dict(artifact(2), revision=2) and read("viewer") is None, "ai_not_published")
    write("bob", "manual", "edit", change, 1)
    check(sql("SELECT koffice.receipt('acme','contract','bob','apply')", "bob") == "2" and
          sql("SELECT koffice.receipt('acme','contract','alice','apply')", "alice") == "", "receipt_isolation")
    reject = request(2, 3)
    rejected = dict(review="will-reject", digest=reject["digest"])
    write("alice", "will-reject", "request_ai", reject, 2)
    write("reviewer", "no", "reject", rejected, 2)
    deny("alice", submit("alice", "blocked", "apply_ai", rejected), "approval_required", "reject_binding")
    deny("reviewer", submit("reviewer", "reversal", "approve", rejected), "one_decision", "decision_final")
    release = request(2, 2, "release")
    deny("alice", submit("alice", "wrong", "request_publish", dict(release, digest=digest("draft"))),
         "wrong_release_digest", "whole_version_hash")
    write("alice", "publish-check", "request_publish", release, 2)
    pub = dict(review="publish-check", digest=release["digest"])
    deny("alice", submit("alice", "early-pub", "publish", pub), "approval_required", "publish_requires_review")
    write("reviewer", "release-ok", "approve", pub, 2)
    deny("alice", submit("alice", "wrong-scope", "apply_ai", pub), "approval_required", "separate_review_purposes")
    write("alice", "release", "publish", pub, 2)
    check(read("viewer") == dict(artifact(2), revision=2), "approved_release_visible")
    expires = int(time.time()*1000) + 1200
    short = request(2, 4, expires=expires)
    short_vote = dict(review="short", digest=short["digest"])
    write("bob", "short", "request_ai", short, 2)
    write("reviewer", "short-yes", "approve", short_vote, 2)
    time.sleep(max(0, expires/1000 - time.time() + 0.1))
    deny("bob", submit("bob", "late", "apply_ai", short_vote), "invalid_review", "expiry_at_apply")
    write("bob", "revoked", "request_ai", reject, 2)
    revoked = dict(review="revoked", digest=reject["digest"])
    write("reviewer", "before-revoke", "approve", revoked, 2)
    write("alice", "revoke", "member", dict(member="bob", role="none"), 2)
    deny("bob", submit("bob", "manual", "edit", change), "forbidden", "revoked_retry")
    check(sql("SELECT koffice.receipt('acme','contract','bob','apply')", "bob") == "", "revoked_lookup")
    write("alice", "restore", "member", dict(member="bob", role="editor"), 2)
    deny("bob", submit("bob", "restored", "apply_ai", revoked), "invalid_review", "regrant_invalidates_review")
    write("alice", "pending", "request_publish", release, 2)
    pending = dict(review="pending", digest=release["digest"])
    write("reviewer", "approved-pending", "approve", pending, 2)

    def competing(n):
        query = "BEGIN;" + submit("bob", "race-" + str(n), "edit", edit(n, 2)) + "SELECT pg_sleep(0.2);COMMIT;"
        proc = subprocess.run(["docker", "exec", "-i", container, "psql", "-XqAt", "-U", "bob",
                               "-d", "postgres", "-v", "ON_ERROR_STOP=1"], input=query, text=True,
                              capture_output=True, timeout=30)
        return "commit" if proc.returncode == 0 and proc.stdout.strip() == "3" else proc.stderr

    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        results = list(pool.map(competing, (5, 6)))
    check(results.count("commit") == 1 and sum("stale_revision" in s for s in results) == 1, "competing_writes")
    winner = 5 + results.index("commit")
    deny("alice", submit("alice", "late-release", "publish", pending), "invalid_review", "revision_invalidates_release")
    check(read("viewer") == dict(artifact(2), revision=2) and
          read("bob", False) == dict(artifact(winner), revision=3), "published_snapshot_stable")
    docker("restart", "-t", "5", container)
    ready(container)
    write("bob", "apply", "apply_ai", vote, 2)
    check(sql("SELECT koffice.receipt('acme','contract','bob','apply')", "bob") == "2"
          and read("bob", False) == dict(artifact(winner), revision=3), "restart_receipt")
    check(sql("SELECT string_agg(revision::text,',' ORDER BY revision) FROM koffice.revisions "
              "WHERE tenant='acme' AND doc='contract'") == "0,1,2,3", "contiguous_revisions")
    check(sql("SELECT count(*) FROM koffice.audit WHERE tenant='acme' AND action IN ('create','edit','apply_ai')") == "4"
          and sql("SELECT count(*) FROM koffice.audit WHERE tenant='beta'") == "1", "audit_atomicity")
    page = "SELECT koffice.audit_page('acme','contract','{}',{})"
    events = [json.loads(row) for row in sql(page.format("alice", 0), "alice").splitlines()]
    check(events[0]["operation"] == "init" and events[-1]["operation"] == f"race-{winner}"
          and sum(e["operation"] == "apply" for e in events) == 1
          and all("object" not in e["metadata"] for e in events)
          and sql(page.format("bob", 0), "bob") == "", "redacted_owner_audit")
    check(json.loads(sql(page.format("alice", events[-2]["event"]), "alice")) == events[-1], "audit_cursor")
    return version, passed


def main():
    OUT.mkdir(exist_ok=True, parents=True)
    report = OUT / "report.json"
    report.unlink(missing_ok=True)
    inputs = {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in (MIGRATION, Path(__file__).resolve())}
    with temporary_database() as (cid, image_id):
        version, cases = execute_tests(cid)
    require(all(hashlib.sha256((ROOT / p).read_bytes()).hexdigest() == h for p, h in inputs.items()),
            "Migration or harness changed during verification")
    data = dict(gate="enterprise-postgres", ok=True, inputs=inputs, server_version=version,
                image=image_id, network="none", tests=cases, sdk_connected=False, object_store_connected=False)
    with tempfile.NamedTemporaryFile("w", dir=OUT, delete=False) as output:
        json.dump(data, output, indent=2)
        output.write("\n")
    Path(output.name).replace(report)
    print(f"PostgreSQL {version} passed {len(cases)} ledger checks, including restart and competing transactions")


if __name__ == "__main__":
    main()
