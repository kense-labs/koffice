"""Test the standalone, single-writer preview against a real C ABI consumer."""
import argparse
from contextlib import contextmanager
from hashlib import sha256
import json
import os
from pathlib import Path
import secrets
import subprocess
import tempfile
import time

from gate_collaboration import Room
from sdk_build import SDK, check
from sdk_walk import Library
from test_sdk_review import READ_ONLY, approval, connection, fixture, verify_xml
from toolchain import ROOT

SERVER = ROOT / "target/bin/koffice-server"


def server_env():
    return {k: v for k, v in os.environ.items() if not k.startswith(("KOFFICE_", "DYLD_", "LD_LIBRARY_"))}


def invoke(args, expected=0):
    result = subprocess.run(args, capture_output=True, timeout=15, env=server_env())
    check(result.returncode == expected, f"Unexpected standalone server exit {result.returncode} (wanted {expected})")
    if expected:
        check(not result.stdout and json.loads(result.stderr.splitlines()[-1])["ok"] is False,
              "Invalid server error status")
        return
    data = json.loads(result.stdout)
    check(data["ok"] is True, "Server command reported a failure")
    return data


@contextmanager
def serve(args, room):
    port_file = room.work / f"port-{secrets.token_hex(5)}"
    proc = subprocess.Popen([*args, "--port-file", port_file], env=server_env(), stdin=subprocess.DEVNULL,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    try:
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline and not port_file.exists():
            check(proc.poll() is None, "Standalone server exited before it was ready")
            time.sleep(0.02)
        check(port_file.is_file(), "Standalone server readiness timeout")
        room.port = int(port_file.read_text("ascii"))
        check(0 < room.port < 65536, "Unexpected standalone service port")
        yield
        check(proc.poll() is None, "Standalone server stopped unexpectedly")
    finally:
        room.port = None
        # Exercise process loss even on the successful path.
        if proc.poll() is None:
            proc.kill()
        logs, _ = proc.communicate(timeout=10)
        check(all(token.encode() not in logs for token in room.issued_tokens), "Server exposed a credential")


def exercise(server: Path, sdk: Path) -> dict:
    server, sdk = server.resolve(), sdk.resolve()
    info = invoke([server, "--version"])
    check(info["app"] == "koffice-server" and info["channel"] == "preview" and info["singleWriter"],
          "Wrong service binary")
    with tempfile.TemporaryDirectory(prefix="koffice standalone ") as tmp:
        folder = Path(tmp)
        tls = folder / "identity"
        ca = tls / "ca.der"
        init = [server, "--init-room-tls", tls, "--room-host", "127.0.0.1"]
        check(invoke(init)["authority"] == ca.name and ca.is_file(), "Missing development identity")
        original_key = (tls / "server.key").read_bytes()
        invoke(init, 1)
        check((tls / "server.key").read_bytes() == original_key, "Provisioning replaced the service key")
        lib = Library(sdk)
        try:
            for kind in ("docx", "xlsx"):
                seed = folder / f"source.{kind}"
                operations = list(fixture(seed))
                work = folder / kind
                work.mkdir(mode=0o700)
                room = Room(work, seed)
                base = [server, "--open", room.seed, "--serve-room", room.journal, "--members", room.members]
                status = [*base, "--status"]
                inactive = work / "invalid-port"
                local = [*base, "--room-port", "0", "--port-file", inactive]
                secure = [*base, "--room-port", "0", "--room-bind", "127.0.0.1", "--room-tls", tls]
                invoke(status, 1)
                invoke([*local, "--room-bind", "0.0.0.0"], 2)
                invoke([*local, "--room-port", "70000"], 2)
                invoke([*base, "--room-port", "65536"], 2)
                invoke([*base, "--port-file", str(work) + "/./session.log"], 2)
                room.members.chmod(0o644)
                invoke(local, 1)
                room.members.chmod(0o600)
                key = tls / "server.key"
                key.chmod(0o644)
                invoke([*secure, "--port-file", inactive], 1)
                key.chmod(0o600)
                check(not room.journal.exists() and not inactive.exists(), "Rejected startup changed files")
                with serve(secure, room), connection(lib, room, ca, "owner") as handle:
                    invoke([*secure, "--port-file", inactive], 1)
                    before = room.journal.read_bytes()
                    identity = before.splitlines()[0].split()[-1].decode()
                    room.members.chmod(0o644)
                    check(lib.call("room_pull", handle) == READ_ONLY, "Live ACL mode change was ignored")
                    room.members.chmod(0o600)
                    check(lib.call("room_pull", handle) == 0, "Restored ACL was ignored")
                    with approval(lib, handle, 0, identity, operations, b"0"*64, seed.read_bytes()) as (ids, digest, candidate):
                        check(lib.call("room_apply", handle, *ids) == 1, "Reviewed batch failed to commit")
                        check(lib.read("room_export", handle, 1) == candidate, "Unexpected standalone export")
                    journal = room.journal.read_bytes()
                    check(len(journal.splitlines()) == 2 and digest in journal, "Batch was split or unrecorded")
                    verify_xml(kind, seed.read_bytes(), candidate, True, True)
                check(invoke(status) == dict(ok=True, mode="journal", revision=1, singleWriter=True)
                      and room.journal.read_bytes() == journal, "Status mutated the journal or misreported its version")
                with serve(secure, room), connection(lib, room, ca, "view") as reader:
                    check(lib.call("room_pull", reader) == 1 and lib.read("room_export", reader, 1) == candidate,
                          "Reconnected reader lost the acknowledged version")
                check(room.journal.read_bytes() == journal and sha256(room.seed.read_bytes()).hexdigest() == room.digest,
                      "Server restart changed the source or journal")
                room.journal.write_bytes(journal[:-1])
                invoke(status, 1)
                invoke([*secure, "--port-file", inactive], 1)
                check(room.journal.read_bytes() == journal[:-1] and not inactive.exists(),
                      "Server accepted or silently rewrote an incomplete journal")
        finally:
            result = lib.call("runtime_destroy", lib.runtime)
            lib.lib.k_exit()
        check(result == 0, "C ABI leaked a handle")
    return dict(tls=True, batch_recovered=True, rejected_weak_deployment=True, readonly_status=True,
                live_acl=True, revision=1)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--server", type=Path, default=SERVER)
    parser.add_argument("--sdk", type=Path, default=SDK)
    args = parser.parse_args()
    print(json.dumps(exercise(args.server, args.sdk)))
