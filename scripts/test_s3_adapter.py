"""Local S3 integration. Test-only signer, ephemeral credentials and versioned bucket."""
import argparse
import base64
from contextlib import contextmanager, ExitStack
from datetime import datetime, timezone
import hashlib
import hmac
import http.client
import json
import os
from pathlib import Path
import secrets
import shutil
import subprocess
import tempfile
import time
from urllib.parse import quote, urlencode, urlsplit
from xml.etree import ElementTree as ET

from generate_fixtures import make_docx, make_xlsx
from sdk_build import SDK, LIBRARY, check
from sdk_walk import Library
import test_postgres_adapter as postgres
from toolchain import ROOT, k_compiler, sha256_file, tool_env

IMAGE = "bitnamilegacy/minio:2025.7.23"
BUCKET = "koffice-local"
OUT = ROOT / "target/verification/s3-adapter"
SOURCES = [ROOT / "deploy/s3" / name for name in ("objects.k", "client.k")]


def docker(*args, env=None):
    proc = subprocess.run(["docker", *args], capture_output=True, text=True, env=env, timeout=60)
    check(proc.returncode == 0, f"Local container operation failed: {args[0]}")
    return proc.stdout.strip()


@contextmanager
def local_store():
    image = docker("image", "inspect", IMAGE, "--format", "{{.Id}}")
    user, password = secrets.token_hex(10), secrets.token_hex(24)
    cid = docker("create", "-p", "127.0.0.1::9000", "-e", "MINIO_ROOT_USER", "-e", "MINIO_ROOT_PASSWORD",
                 "-e", "MINIO_BROWSER=off", "-e", "MINIO_UPDATE=off", "--entrypoint", "/opt/bitnami/minio/bin/minio",
                 image, "server", "/tmp/office", "--address", ":9000",
                 env={**os.environ, "MINIO_ROOT_USER": user, "MINIO_ROOT_PASSWORD": password})
    try:
        docker("start", cid)
        addr = docker("port", cid, "9000/tcp")
        host, sep, port = addr.partition(":")
        check(host == "127.0.0.1" and sep and port.isdigit() and 0 < int(port) <= 65535, "Non-local mapping")
        for _ in range(120):
            try:
                if send("GET", "http://" + addr + "/minio/health/ready")[0] == 200:
                    break
            except OSError:
                pass
            time.sleep(0.25)
        else:
            raise RuntimeError("S3 service not ready")
        yield Signer(addr, user, password), port, image
    finally:
        docker("rm", "-f", "-v", cid)


def send(method, url, headers=None, body=b""):
    parts = urlsplit(url)
    check(parts.hostname == "127.0.0.1", "Unexpected service URL")
    conn = http.client.HTTPConnection(parts.hostname, parts.port, timeout=5)
    try:
        target = parts.path + ("?" + parts.query if parts.query else "")
        conn.request(method, target, body=body, headers=headers or {})
        response = conn.getresponse()
        return response.status, response.headers, response.read()
    finally:
        conn.close()


class Signer:
    """Only for one disposable service. Never read the user's credential chain."""
    def __init__(self, addr, user, secret):
        self.addr, self.user, self.secret = addr, user, secret

    def sign(self, method, key="", query=None, headers=None):
        now = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
        date = now[:8]
        scope = f"{date}/us-east-1/s3/aws4_request"
        path = "/" + BUCKET + ("/" + key if key else "")
        names = {"host": self.addr, **(headers or {})}
        signed = ";".join(sorted(names))
        fields = {"X-Amz-Algorithm": "AWS4-HMAC-SHA256", "X-Amz-Date": now,
                  "X-Amz-Expires": "120", "X-Amz-Credential": self.user + "/" + scope,
                  "X-Amz-SignedHeaders": signed, **(query or {})}
        canonical = urlencode(sorted(fields.items()), quote_via=quote, safe="-_.~")
        header_block = "".join(f"{k}:{names[k]}\n" for k in sorted(names))
        request = "\n".join([method, path, canonical, header_block, signed, "UNSIGNED-PAYLOAD"])
        to_sign = "\n".join(["AWS4-HMAC-SHA256", now, scope, hashlib.sha256(request.encode()).hexdigest()])
        key_bytes = ("AWS4" + self.secret).encode()
        for item in scope.split("/"):
            key_bytes = hmac.digest(key_bytes, item.encode(), "sha256")
        signature = hmac.digest(key_bytes, to_sign.encode(), "sha256").hex()
        return f"http://{self.addr}{path}?{canonical}&X-Amz-Signature={signature}"

    def initialize(self):
        check(send("PUT", self.sign("PUT"))[0] == 200, "Bucket creation failed")
        body = (b'<VersioningConfiguration xmlns="http://s3.amazonaws.com/doc/2006-03-01/">'
                b'<Status>Enabled</Status></VersioningConfiguration>')
        md5 = base64.b64encode(hashlib.md5(body, usedforsecurity=False).digest()).decode()
        headers = {"content-md5": md5}
        url = self.sign("PUT", query={"versioning": ""}, headers=headers)
        check(send("PUT", url, headers, body)[0] == 200, "Bucket versioning failed")
        status, _, config = send("GET", self.sign("GET", query={"versioning": ""}))
        check(status == 200 and ET.fromstring(config).findtext("{*}Status") == "Enabled",
              "Bucket did not enable object versions")


def put_headers(data):
    checksum = base64.b64encode(hashlib.sha256(data).digest()).decode()
    return {"if-none-match": "*", "x-amz-checksum-sha256": checksum}


class Store:
    def __init__(self, client, signer, port):
        self.client = client
        self.signer = signer
        self.port = port

    def call(self, method, doc, url, sha, size, version=None, data=b"", expect=0):
        argv = [self.client, method, self.port, BUCKET, "pilot", doc, sha, str(size)]
        if version is not None:
            argv.append(version)
        p = subprocess.run(argv, input=url.encode() + b"\n" + data, capture_output=True,
                           cwd=self.client.parent, timeout=30)
        check(p.returncode == expect, f"{method} expected status {expect}, got {p.returncode}")
        check(not p.stderr and (expect == 0 or not p.stdout), "Unexpected output from S3 client")
        return p.stdout

    def persist(self, doc, data):
        sha = hashlib.sha256(data).hexdigest()
        key = f"pilot/{doc}/{sha}"
        headers = put_headers(data)
        put = self.signer.sign("PUT", key, headers=headers)
        changed = bytes([data[0] ^ 1]) + data[1:]
        self.call("put", doc, put, sha, len(data), data=changed, expect=2)
        self.call("put", doc, self.signer.sign("PUT", key), sha, len(data), data=data, expect=1)
        version = self.call("put", doc, put, sha, len(data), data=data).decode()
        check(version and version != "null", "Missing server version")
        self.call("put", doc, put, sha, len(data), data=data, expect=3)
        # This request bypasses the adapter's local guard. The service must
        # still refuse the same signed URL without its mandatory condition.
        status, _, _ = send("PUT", put, {"x-amz-checksum-sha256": headers["x-amz-checksum-sha256"]}, data)
        check(status in (400, 403), f"Service accepted missing signed header ({status})")
        return dict(bucket=BUCKET, key=key, version_id=version, sha256=sha, bytes=len(data))

    def retrieve(self, doc, obj):
        version, sha, size = obj["version_id"], obj["sha256"], obj["bytes"]
        get = self.signer.sign("GET", obj["key"], query={"versionId": version})
        self.call("get", doc, get, sha, size, "other-version", expect=1)
        self.call("get", doc, get, sha, size+1, version, expect=2)
        self.call("get", doc, self.signer.sign("GET", obj["key"]), sha, size, version, expect=1)
        self.call("get", doc, get.replace("127.0.0.1", "localhost", 1), sha, size, version, expect=1)
        invalid = get[:-1] + ("1" if get[-1] == "0" else "0")
        self.call("get", doc, invalid, sha, size, version, expect=4)
        return self.call("get", doc, get, sha, size, version)

    def reject_corruption(self):
        # The gateway test fixture deliberately stores different bytes under
        # an expected content address, without altering any valid object.
        fake = hashlib.sha256(b"good").hexdigest()
        key, content = "pilot/negative/" + fake, b"oops"
        headers = put_headers(content)
        code, response, _ = send("PUT", self.signer.sign("PUT", key, headers=headers), headers, content)
        check(code == 200, "Cannot seed digest mismatch test")
        version = response["x-amz-version-id"]
        get = self.signer.sign("GET", key, query={"versionId": version})
        self.call("get", "negative", get, fake, len(content), version, expect=2)


class Ledger:
    """Real K ledger client. Only the gateway sees the database credentials."""
    def __init__(self, client, port, passwords):
        self.client, self.port, self.passwords = client, port, passwords

    def call(self, doc, op, action, body=None, actor="author", reject=False):
        login = "ko_writer" if actor == "author" else "ko_reviewer"
        lines = self.passwords[actor] + "\n" + (json.dumps(body) + "\n" if body is not None else "")
        p = subprocess.run([self.client, self.port, login, "pilot", doc, actor, op, action],
                           input=lines, cwd=self.client.parent, capture_output=True, text=True, timeout=30)
        if reject:
            check(p.returncode == 5 and p.stderr.strip() == "request rejected", f"Expected rejection of {action}")
            return None
        check(p.returncode == 0 and not p.stderr, f"Ledger failed at {action}")
        return json.loads(p.stdout)

    def register(self, doc, seed):
        check(self.call(doc, "init", "create", dict(object=seed)) == 0
              and self.call(doc, "assign", "member", dict(member="reviewer", role="reviewer")) == 0,
              "Original object registration failed")
        check(self.call(doc, "false", "read_version") == dict(seed, revision=0), "Wrong base version")

    def review(self, doc, info, obj, store, preview):
        pending = dict(base=0, digest=info["reviewDigest"], expires_ms=info["expiresAt"],
                       reviewer="reviewer", object=obj)
        check(self.call(doc, "suggest", "request_ai", pending) == 0, "Proposal registration failed")
        view = self.call(doc, "suggest", "read_review", actor="reviewer")
        check(view == dict(pending, requester="author", purpose="request_ai", review="suggest")
              and store.retrieve(doc, view["object"]) == preview, "Reviewer object differs from SDK preview")
        approval = dict(review="suggest", digest=info["reviewDigest"])
        self.call(doc, "denied", "apply_ai", approval, reject=True)
        check(self.call(doc, "denied", "receipt") is None, "Unapproved operation was recorded")
        self.call(doc, "wrong", "approve", dict(approval, digest="0"*64), "reviewer", reject=True)
        check(self.call(doc, "decide", "approve", approval, "reviewer") == 0, "Proposal approval failed")

    def publish(self, doc, info, obj, store, approved):
        approval = dict(review="suggest", digest=info["reviewDigest"])
        check(self.call(doc, "apply", "apply_ai", approval) == 1
              and self.call(doc, "apply", "receipt") == 1
              and self.call(doc, "apply", "apply_ai", approval) == 1, "Cannot reconcile original write")
        check(self.call(doc, "false", "read_version") == dict(obj, revision=1)
              and self.call(doc, "true", "read_version") is None, "Unreviewed publication")
        publication = dict(base=1, reviewer="reviewer", digest=obj["sha256"], expires_ms=info["expiresAt"])
        check(self.call(doc, "release", "request_publish", publication) == 1, "Release request failed")
        view = self.call(doc, "release", "read_review", actor="reviewer")
        check(view == dict(publication, requester="author", purpose="request_publish", review="release", object=obj)
              and store.retrieve(doc, view["object"]) == approved, "Full version differs from approved output")
        vote = dict(review="release", digest=obj["sha256"])
        self.call(doc, "premature", "publish", vote, reject=True)
        check(self.call(doc, "review", "approve", vote, "reviewer") == 1
              and self.call(doc, "publish", "publish", vote) == 1, "Release approval failed")
        published = self.call(doc, "true", "read_version")
        check(published == dict(obj, revision=1), "Released object reference changed")
        return store.retrieve(doc, published)


def scenario(work, store, lib, kind, ledger):
    source = work / ("source." + kind)
    if kind == "docx":
        doc = "contract"
        make_docx(source, ["验收后30日付款。"])
        command = dict(action="replace_text", find="30日付款", text="45日付款 <甲 & 乙>")
    else:
        doc = "report"
        make_xlsx(source, [["项目", "单价", "合计"], ["服务费", 125.5, 0]])
        command = dict(action="set_formula", row=1, col=2, formula="=B2*4")
    original = source.read_bytes()
    seed = store.persist(doc, original)
    before = store.retrieve(doc, seed)
    check(before == original, "Seed document changed")
    if ledger:
        ledger.register(doc, seed)
    session = lib.call("session_open", lib.runtime, kind.encode(), before, 0)
    check(session > 0, "SDK rejected seed")
    try:
        check(lib.call("session_bind_review", session, b"pilot", doc.encode(), b"reviewer") == 0, "Cannot bind review")
        proposal = lib.call("ai_propose", session, 0, b"assistant", json.dumps([command], ensure_ascii=False).encode(), 120000)
        check(proposal > 0, "SDK could not stage proposal")
        info = json.loads(lib.read("ai_preview", session, proposal))
        preview = lib.read("ai_preview_bytes", session, proposal)
        check(info["operations"] == [command] and info["reviewer"] == "reviewer"
              and info["tenant"] == "pilot" and info["document"] == doc and info["baseRevision"] == 0,
              "Mismatched review scope")
        obj = store.persist(doc, preview)
        staged = store.retrieve(doc, obj)
        check(staged == preview and lib.read("session_export", session, 0) == original,
              "Review did not preserve the original or staged object")
        if ledger:
            ledger.review(doc, info, obj, store, preview)
        check(lib.call("ai_review_decide", session, proposal, b"reviewer", info["reviewDigest"].encode(), 1) == 0
              and lib.call("ai_apply", session, proposal) == 1 and lib.read("session_export", session, 1) == staged,
              "SDK approval differs from stored object")
        confirmed = ledger.publish(doc, info, obj, store, staged) if ledger else staged
        check(confirmed == preview and lib.call("session_acknowledge_save", session, 1) == 0,
              "Stored output differs from approved bytes")
        result = work / ("approved." + kind)
        result.write_bytes(confirmed)
        postgres.verify_copy(result, kind)
        reopened = lib.call("session_open", lib.runtime, kind.encode(), confirmed, 1)
        check(reopened > 0 and lib.read("session_export", reopened, 0) == preview
              and lib.call("session_close", reopened, 0) == 0, "Read-only reopen failed")
        check(store.retrieve(doc, seed) == original, "Original version no longer readable")
        return dict(original=seed, approved=obj, independent_xml=True, sdk_reopened=True,
                    published=bool(ledger), full_version_reviewed=bool(ledger), receipt_replayed=bool(ledger),
                    conditional_write=True, signature_checked=True, version_pinned=True)
    finally:
        check(lib.call("session_close", session, 1) == 0, "SDK session cleanup failed")


def exercise(work, objects_client, pg_client, migration):
    """Exercise built clients or clients unpacked from the server preview."""
    ledger = db = None
    with ExitStack() as stack:
        if pg_client is not None:
            pgport, passwords, pgversion, pgimage = stack.enter_context(postgres.loopback(migration))
            ledger = Ledger(pg_client.resolve(), pgport, passwords)
            db = dict(version=pgversion, image=pgimage, transport="net.pg", authentication="scram")
        signer, port, image = stack.enter_context(local_store())
        signer.initialize()
        store = Store(objects_client.resolve(), signer, port)
        store.reject_corruption()
        lib = Library()
        try:
            results = {kind: scenario(work, store, lib, kind, ledger) for kind in ("docx", "xlsx")}
        finally:
            check(lib.call("runtime_destroy", lib.runtime) == 0, "SDK runtime cleanup")
            lib.lib.k_exit()
    return dict(server=IMAGE, image=image, network="loopback", transport="http.client", versioning=True,
                wrong_digest_rejected=True, formats=results, postgres=db)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--with-postgres", action="store_true")
    opts = parser.parse_args()
    out = OUT.with_name("s3-postgres") if opts.with_postgres else OUT
    out.mkdir(exist_ok=True, parents=True)
    report = out / "report.json"
    report.unlink(missing_ok=True)
    files = [*SOURCES, SDK / "sdk.json", SDK / LIBRARY, Path(__file__).resolve(),
             *[ROOT / "scripts" / f for f in ("test_postgres_adapter.py", "generate_fixtures.py", "sdk_walk.py")]]
    if opts.with_postgres:
        files.extend([*postgres.SOURCES, postgres.MIGRATION, ROOT / "scripts/test_enterprise_postgres.py"])
    inputs = {str(p.relative_to(ROOT)): sha256_file(p) for p in files}
    with tempfile.TemporaryDirectory(prefix="koffice s3 ") as tmp:
        work = Path(tmp)
        for source in SOURCES:
            shutil.copy2(source, work)
        client = work / "objects-client"
        subprocess.run([k_compiler(), "build", "--offline", "client.k", "-o", client],
                       check=True, cwd=work, env=tool_env(), timeout=180)
        dbclient = None
        if opts.with_postgres:
            dbwork = work / "postgres"
            dbwork.mkdir()
            dbclient = postgres.compile_client(dbwork)
        result = exercise(work, client, dbclient, postgres.MIGRATION)
    check(all(sha256_file(ROOT / p) == digest for p, digest in inputs.items()), "Inputs changed during verification")
    evidence = dict(gate=out.name, ok=True, inputs=inputs, sdk=json.loads((SDK/"sdk.json").read_bytes())["version"],
                    **result)
    with tempfile.NamedTemporaryFile("w", dir=out, delete=False) as output:
        json.dump(evidence, output, indent=2)
        output.write("\n")
    Path(output.name).replace(report)
    db = result["postgres"]
    print(f"SDK and K S3 adapter verified versioned DOCX and XLSX on local {IMAGE}"
          + (f" with PostgreSQL {db['version']} and publication review" if db else ""))


if __name__ == "__main__":
    main()
