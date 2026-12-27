"""Launch two local KOffice windows on private copies of a demo document."""
import argparse
import json
import os
from pathlib import Path
import secrets
import shutil
import subprocess
import tempfile
import time

from toolchain import ROOT, require_current_build


GUI = ROOT / "target/bin" / ("koffice.exe" if os.name == "nt" else "koffice")
FIXTURE = ROOT / "verification/fixtures/docx/doc_01.docx"


def stop(process):
    if process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=4)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()


def launch(source, frames, tls=False):
    require_current_build()
    if source.suffix.lower() not in {".docx", ".xlsx", ".pptx", ".md", ".pdf"} or not source.is_file():
        raise SystemExit("Choose a DOCX, XLSX, PPTX, Markdown or PDF document")
    work = Path(tempfile.mkdtemp(prefix="room-", dir=ROOT / "target"))
    seed = work / ("base" + source.suffix)
    shutil.copyfile(source, seed)
    members = [{"actor": name, "role": role, "token": secrets.token_hex(32)}
               for name, role in (("林", "owner"), ("周", "edit"))]
    config = work / "members.json"
    config.write_text(json.dumps(members, ensure_ascii=False), encoding="utf-8")
    config.chmod(0o600)
    port_file = work / "port"
    journal = work / "room.log"
    env = os.environ.copy()
    env.pop("KOFFICE_ROOM_TOKEN", None)
    serve_args, join_args = [], []
    if tls:
        identity = work / "identity"
        subprocess.run([GUI, "--init-room-tls", identity, "--room-host", "127.0.0.1"],
                       cwd=ROOT, env=env, check=True, stdout=subprocess.DEVNULL, timeout=30)
        serve_args = ["--room-tls", identity]
        join_args = ["--room-host", "127.0.0.1", "--room-ca", identity / "ca.der", "--room-fetch"]
    print(f"演示目录 {work}\n在两扇窗口中点击正文开始编辑。分别保存本地副本，关闭两扇窗口后服务会退出。", flush=True)
    server = subprocess.Popen([GUI, "--open", seed, "--serve-room", journal, "--members", config,
                               "--room-port", "0", "--port-file", port_file, *serve_args], cwd=ROOT, env=env,
                              stdout=subprocess.DEVNULL)
    clients = []
    try:
        deadline = time.monotonic() + 30
        while not port_file.exists():
            if server.poll() is not None or time.monotonic() > deadline:
                raise SystemExit("Failed to start the local room")
            time.sleep(0.05)
        port = port_file.read_text(encoding="ascii").strip()
        for member in members:
            local = work / (member["role"] + source.suffix)
            if not tls:
                shutil.copyfile(seed, local)
            clients.append(subprocess.Popen(
                [GUI, "--open", local, "--room-port", port, *join_args, "--gui", "--gui-max-frames",
                 str(frames), "--output-state", work / (member["role"] + ".json")],
                cwd=ROOT, env={**env, "KOFFICE_ROOM_TOKEN": member["token"]}, stdout=subprocess.DEVNULL))
        while any(p.poll() is None for p in clients):
            if server.poll() is not None or any(p.poll() not in (None, 0) for p in clients):
                raise SystemExit("A demo process exited unexpectedly")
            time.sleep(0.15)
        for member in members:
            state = work / (member["role"] + ".json")
            if not state.exists() or json.loads(state.read_text("utf-8"))["room"]["actor"] != member["actor"]:
                raise SystemExit("Room login failed")
        print(f"两个窗口已退出。原件未改动。演示副本和日志保留在 {work}")
    finally:
        for process in clients:
            stop(process)
        stop(server)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", nargs="?", type=Path, default=FIXTURE)
    parser.add_argument("--smoke", action="store_true", help="Close both windows after a short startup check")
    parser.add_argument("--tls", action="store_true", help="Fetch both copies through a local TLS room")
    args = parser.parse_args()
    launch(args.source, 12 if args.smoke else 0, args.tls)
