"""Exercise the pure K loopback adapter with actual SDK proposals and PostgreSQL.

Local immutable copies stand in for a versioned object bucket. The Python test
host mediates decisions, checks files and invokes the K adapter. No SDK code
loads PostgreSQL, and no enterprise identity or S3 service is simulated as live.
"""
from contextlib import contextmanager
from decimal import Decimal
from hashlib import sha256
import json
import os
from pathlib import Path
import secrets
import shutil
import subprocess
import tempfile
from xml.etree import ElementTree as ET
from zipfile import ZipFile

from generate_fixtures import W_NS, XL_NS, make_docx, make_xlsx
from sdk_build import SDK, LIBRARY, check
from sdk_walk import Library
from test_enterprise_postgres import IMAGE, MIGRATION, ROOT, docker, ready
from toolchain import k_compiler, sha256_file, tool_env

OUT = ROOT / "target/verification/postgres-adapter"
SOURCES = [MIGRATION.parent / f for f in ("client.k", "ledger.k")]
PROVISION = r"""
\getenv writer_secret WRITER_PASSWORD
\getenv reviewer_secret REVIEWER_PASSWORD
CREATE ROLE ko_writer LOGIN PASSWORD :'writer_secret' IN ROLE koffice_service;
CREATE ROLE ko_reviewer LOGIN PASSWORD :'reviewer_secret' IN ROLE koffice_service;
INSERT INTO koffice.principals VALUES
    ('ko_writer','pilot','author',true), ('ko_reviewer','pilot','reviewer',false);
"""


def private_docker(*args, credentials, sql=None):
    # Pass the values only through the environment. Suppress command output on
    # failure so even an unexpected psql diagnostic cannot publish a password.
    proc = subprocess.run(["docker", *args], env={**os.environ, **credentials},
                          input=sql, text=True, capture_output=True, timeout=60)
    check(proc.returncode == 0, "Could not provision the isolated PostgreSQL container")
    return proc.stdout.strip()


@contextmanager
def loopback(migration=MIGRATION):
    image_id = docker("image", "inspect", IMAGE, "--format", "{{.Id}}")
    cid = private_docker("create", "-p", "127.0.0.1::5432", "-e", "POSTGRES_PASSWORD",
                         "-e", "POSTGRES_INITDB_ARGS=--auth-host=scram-sha-256", image_id,
                         credentials={"POSTGRES_PASSWORD": secrets.token_hex(32)})
    try:
        docker("start", cid)
        ready(cid)
        address = docker("port", cid, "5432/tcp")
        ip, sep, port = address.partition(":")
        check(ip == "127.0.0.1" and sep and port.isdigit() and 0 < int(port) <= 65535, "Non-local port mapping")
        db = ["psql", "-XqAt", "-U", "postgres", "-d", "postgres", "-v", "ON_ERROR_STOP=1"]
        version = docker("exec", "-i", cid, *db, sql="SHOW server_version_num;")
        check(160000 <= int(version) < 170000, "PostgreSQL 16 required")
        docker("exec", "-i", cid, *db, sql="CREATE ROLE koffice_service NOLOGIN;\n" + migration.read_text())
        passwords = dict(author=secrets.token_hex(32), reviewer=secrets.token_hex(32))
        private_docker("exec", "-i", "-e", "WRITER_PASSWORD", "-e", "REVIEWER_PASSWORD", cid, *db,
                       credentials=dict(WRITER_PASSWORD=passwords["author"], REVIEWER_PASSWORD=passwords["reviewer"]),
                       sql=PROVISION)
        yield port, passwords, version, image_id
        rows = docker("exec", "-i", cid, *db, sql="""
            SELECT doc,count(*),max(revision) FROM koffice.revisions GROUP BY doc ORDER BY doc;
            SELECT count(*) FROM koffice.audit WHERE action='apply_ai';
            SELECT count(*) FROM koffice.audit WHERE operation_id='denied';
        """)
        check(rows.splitlines() == ["contract|2|1", "report|2|1", "2", "0"], "Unexpected audit or revision history")
    finally:
        docker("rm", "-f", "-v", cid)


def compile_client(work):
    for path in SOURCES:
        shutil.copy2(path, work)
    client = work / "ledger-client"
    subprocess.run([k_compiler(), "build", "--offline", "client.k", "-o", client],
                   check=True, cwd=work, env=tool_env(), timeout=180)
    return client


def store(folder, doc, data):
    digest = sha256(data).hexdigest()
    key = f"pilot/{doc}/{digest}"
    path = folder / key
    path.parent.mkdir(exist_ok=True, parents=True)
    with path.open("xb") as stream:
        stream.write(data)
    check(sha256_file(path) == digest, "Local object digest mismatch")
    # A quote in a real accepted parameter exercises PostgreSQL Bind encoding.
    return dict(bucket="local-test", key=key, version_id=f"local'v-{digest[:20]}", sha256=digest, bytes=len(data))


def verify_copy(path, kind):
    with ZipFile(path) as archive:
        check(archive.testzip() is None, "Invalid ZIP")
        if kind == "docx":
            xml = ET.fromstring(archive.read("word/document.xml"))
            value = "".join(node.text or "" for node in xml.iter("{" + W_NS + "}t"))
            check(value == "验收后45日付款 <甲 & 乙>。", "Wrong approved clause")
        else:
            x = "{" + XL_NS + "}"
            xml = ET.fromstring(archive.read("xl/worksheets/sheet1.xml"))
            cells = {c.get("r"): c for c in xml.iter(x + "c")}
            check(Decimal(cells["B2"].findtext(x + "v")) == Decimal("125.5")
                  and cells["C2"].findtext(x + "f") == "B2*4"
                  and Decimal(cells["C2"].findtext(x + "v")) == Decimal("125.5") * 4,
                  "Formula and stored result disagree")


def scenario(work, client, lib, port, passwords, kind):
    source = work / ("source." + kind)
    if kind == "docx":
        doc = "contract"
        make_docx(source, ["验收后30日付款。"])
        command = dict(action="replace_text", find="30日付款", text="45日付款 <甲 & 乙>")
    else:
        doc = "report"
        make_xlsx(source, [["项目", "单价", "合计"], ["服务费", 125.5, 0]])
        command = dict(action="set_formula", row=1, col=2, formula="=B2*4")

    def request(op, action, payload=None, actor="author", reject=False, wrong_password=False):
        login = "ko_writer" if actor == "author" else "ko_reviewer"
        credential = secrets.token_hex(32) if wrong_password else passwords[actor]
        lines = credential + "\n" + (json.dumps(payload) + "\n" if payload is not None else "")
        p = subprocess.run([client, port, login, "pilot", doc, actor, op, action],
                           cwd=work, input=lines, text=True, capture_output=True, timeout=30)
        check(all(secret not in (p.stdout + p.stderr) for secret in [*passwords.values(), credential]),
              "Client printed a credential")
        if wrong_password:
            check(p.returncode == 3 and p.stderr.strip() == "connection failed", "Expected failed SCRAM auth")
        elif reject:
            check(p.returncode == 5 and p.stderr.strip() == "request rejected", f"Expected rejection for {action}")
        else:
            check(p.returncode == 0, f"K adapter {action} failed with exit status {p.returncode}")
            return json.loads(p.stdout)

    original = source.read_bytes()
    seed = store(work, doc, original)
    request("seed", "receipt", wrong_password=True)
    check(request("seed", "create", dict(object=seed)) == 0, "Unable to register document")
    check(request("reviewer", "member", dict(member="reviewer", role="reviewer")) == 0, "Reviewer not assigned")
    session = lib.call("session_open", lib.runtime, kind.encode(), original, 0)
    check(session > 0, "SDK open failed")
    try:
        check(lib.call("session_bind_review", session, b"pilot", doc.encode(), b"reviewer") == 0, "SDK review binding")
        ops = json.dumps([command], ensure_ascii=False).encode()
        proposal = lib.call("ai_propose", session, 0, b"local-assistant", ops, 120000)
        check(proposal > 0, "SDK proposal failed")
        info = json.loads(lib.read("ai_preview", session, proposal))
        preview = lib.read("ai_preview_bytes", session, proposal)
        check(info["operations"] == [command] and info["baseRevision"] == 0 and info["document"] == doc
              and info["tenant"] == "pilot" and info["reviewer"] == "reviewer"
              and lib.read("session_export", session, 0) == original, "Proposal scope mismatch")
        obj = store(work, doc, preview)
        pending = dict(base=0, reviewer="reviewer", expires_ms=info["expiresAt"],
                       object=obj, digest=info["reviewDigest"])
        check(request("proposal", "request_ai", pending) == 0, "Unable to stage review")
        view = request("proposal", "read_review", actor="reviewer")
        check(view == dict(pending, requester="author", purpose="request_ai", review="proposal")
              and (work / view["object"]["key"]).read_bytes() == preview, "Reviewer saw a different object")
        accepted = dict(review="proposal", digest=info["reviewDigest"])
        request("denied", "apply_ai", accepted, reject=True)
        check(request("denied", "receipt") is None and request("false", "read_version") == dict(seed, revision=0),
              "Unapproved write committed")
        request("wrong", "approve", dict(accepted, digest="0"*64), "reviewer", reject=True)
        check(request("approve", "approve", accepted, "reviewer") == 0, "Database approval failed")
        check(lib.call("ai_review_decide", session, proposal, b"reviewer", info["reviewDigest"].encode(), 1) == 0
              and lib.call("ai_apply", session, proposal) == 1
              and lib.read("session_export", session, 1) == preview, "Local application differs from sealed preview")
        check(request("apply", "apply_ai", accepted) == 1 and request("apply", "receipt") == 1
              and request("apply", "apply_ai", accepted) == 1, "Missing receipt or non-idempotent retry")
        request("apply", "apply_ai", dict(accepted, digest="0"*64), reject=True)
        final = request("false", "read_version")
        check(final == dict(obj, revision=1) and request("true", "read_version") is None,
              "Incorrect draft or unauthorized publication")
        path = work / final["key"]
        check(path.read_bytes() == preview and sha256_file(path) == final["sha256"], "Stored object changed")
        verify_copy(path, kind)
        check(lib.call("session_acknowledge_save", session, 1) == 0, "Save acknowledgement failed")
        return dict(revision=1, proposal_digest=info["reviewDigest"], before=seed["sha256"],
                    after=final["sha256"], approved_bytes=True, independent_xml=True, retry=True,
                    denied_rollback=True, wrong_password_rejected=True)
    finally:
        check(lib.call("session_close", session, 1) == 0, "Session cleanup failed")


def exercise(work, client, migration):
    with loopback(migration) as (port, passwords, version, image):
        lib = Library()
        try:
            results = {kind: scenario(work, client, lib, port, passwords, kind) for kind in ("docx", "xlsx")}
        finally:
            check(lib.call("runtime_destroy", lib.runtime) == 0, "Runtime cleanup failed")
            lib.lib.k_exit()
    return results, version, image


def main():
    OUT.mkdir(exist_ok=True, parents=True)
    report = OUT / "report.json"
    report.unlink(missing_ok=True)
    files = [*SOURCES, MIGRATION, SDK / "sdk.json", SDK / LIBRARY, Path(__file__).resolve(),
             *[ROOT / "scripts" / f for f in ("test_enterprise_postgres.py", "generate_fixtures.py", "sdk_walk.py")]]
    inputs = {str(p.relative_to(ROOT)): sha256_file(p) for p in files}
    with tempfile.TemporaryDirectory(prefix="koffice ledger ") as tmp:
        work = Path(tmp)
        client = compile_client(work)
        results, version, image = exercise(work, client, MIGRATION)
    check(all(sha256_file(ROOT / p) == digest for p, digest in inputs.items()), "Test inputs changed during run")
    evidence = dict(gate="postgres-adapter", ok=True, inputs=inputs, sdk=json.loads((SDK/"sdk.json").read_bytes())["version"],
                    server_version=version, image=image, network="loopback", transport="net.pg", credentials="scram",
                    object_storage="local-files", formats=results)
    with tempfile.NamedTemporaryFile("w", dir=OUT, delete=False) as output:
        json.dump(evidence, output, indent=2)
        output.write("\n")
    Path(output.name).replace(report)
    print(f"SDK and K net.pg adapter verified on PostgreSQL {version} for DOCX and XLSX with local object copies")


if __name__ == "__main__":
    main()
