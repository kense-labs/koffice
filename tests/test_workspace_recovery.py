"""Exercise the real save window on macOS without failpoints in product code."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time


def require(ok, detail):
    if not ok:
        raise AssertionError(detail)


def check(binary, root):
    source = root / "审批.md"
    copy = root / "恢复.md"
    original = b"# Notes\n" + b"X" * (4 * 1024 * 1024) + b"\n"
    source.write_bytes(original)
    source.chmod(0o600)
    key = hashlib.sha256(os.fsencode(source.resolve())).hexdigest()
    area = root / (".koffice-save-" + key)
    pending = area / "pending"
    edit = [{"action": "type_text", "text": "new"}, {"action": "save"}]
    recover = [{"action": "recover_copy", "path": str(copy)}]

    def command(path, steps, name="commands.json"):
        script = root / name
        script.write_text(json.dumps(steps, ensure_ascii=False), encoding="utf-8")
        return [str(binary), "--open", str(path), "--script", str(script)]

    def execute(path, steps, expected=None):
        p = subprocess.run(command(path, steps), capture_output=True, timeout=30)
        if expected:
            require(p.returncode != 0 and expected.encode() in p.stderr, (p.returncode, p.stderr))
            return None
        require(p.returncode == 0, p.stderr)
        return json.loads(p.stdout)

    def suspend():
        child = subprocess.Popen(command(source, edit, "writer.json"), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        deadline = time.monotonic() + 30
        try:
            while time.monotonic() < deadline and child.poll() is None:
                if pending.is_file():
                    child.send_signal(signal.SIGSTOP)
                    _, status = os.waitpid(child.pid, os.WUNTRACED)
                    require(os.WIFSTOPPED(status) and pending.is_file(), "Missed the staged save")
                    return child
                time.sleep(0.0005)
            raise AssertionError("Writer did not reach a staged save")
        except BaseException:
            if child.poll() is None:
                child.kill()
            child.communicate(timeout=10)
            raise

    # Kill the actual process between the durable staging write and publication.
    child = suspend()
    try:
        require(area.stat().st_mode & 0o777 == 0o700, "Non-private staging directory")
        execute(source, edit, "file_save_busy")
    finally:
        child.kill()
        child.communicate(timeout=10)
    require(source.read_bytes() == original and pending.read_bytes() == original + b"new\n", "Bad crash image")
    execute(source, edit, "recovery_pending")
    copy.write_bytes(b"keep")
    execute(source, recover, "recovery_destination_exists")
    require(copy.read_bytes() == b"keep", "Overwrote recovery destination")
    copy.unlink()
    execute(source, recover)
    require(copy.read_bytes() == original + b"new\n" and source.read_bytes() == original, "Recovery mismatch")
    require(not area.exists() and copy.stat().st_mode & 0o777 == 0o600, "Unsafe recovered copy")
    require(execute(copy, [])["mdBytes"] == len(original) + 4, "Cannot reopen recovery")

    # Simulate an external editor racing publication while KOffice holds its lease.
    child = suspend()
    try:
        source.write_bytes(b"# external\n")
    finally:
        child.send_signal(signal.SIGCONT)
        _, err = child.communicate(timeout=30)
    require(child.returncode != 0 and b"file_changed_on_disk" in err, err)
    require(source.read_bytes() == b"# external\n", "Lost external edit")
    pending.write_bytes(b"damaged")
    execute(source, recover, "recovery_invalid")
    require(copy.read_bytes() == original + b"new\n", "Corrupt journal overwrote a file")
    state = execute(copy, edit)
    require(state["saveCount"] == 1 and not state["dirty"], "Missing save acknowledgment")
    require(copy.stat().st_mode & 0o777 == 0o600, "File permissions widened")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("binary", nargs="?", type=Path,
                        default=Path(__file__).resolve().parents[1] / "target/bin/koffice")
    binary = parser.parse_args().binary.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="koffice-save-test-") as tmp:
        check(binary, Path(tmp))
    print("Desktop save recovery, kill, writer exclusion, conflict and permissions passed")


if __name__ == "__main__":
    main()
