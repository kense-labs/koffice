"""Run the final-file migration binary outside the checkout, against disposable inputs."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import xml.etree.ElementTree as ET
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / "verification/fixtures"
CASES = {"合同/条款.DOCX": "docx/doc_01.docx", "报表.xlsx": "xlsx/sheet_01.xlsx",
         "deck.pptx": "pptx/deck_01.pptx", "合同/附件/report.pdf": "pdf/page_01.pdf",
         "note.md": "md/note_01.md", "合同/note.MARKDOWN": "md/note_02.md"}


def check(ok, message):
    if not ok:
        raise RuntimeError(message)


def fingerprint(folder):
    return {str(p.relative_to(folder)): (sha256(p.read_bytes()).hexdigest(), p.stat().st_mtime_ns)
            for p in folder.rglob("*") if p.is_file() and not p.is_symlink()}


def independent(files):
    for rel, fixture in CASES.items():
        f = files / rel
        check(f.read_bytes() == (FIXTURES / fixture).read_bytes(), f"Changed content {rel}")
        kind = fixture.split("/")[0]
        if kind == "md":
            check("待办事项" in f.read_text("utf-8"), "Markdown text was lost")
        elif kind == "pdf":
            raw = f.read_bytes()
            check(raw.startswith(b"%PDF-") and b"(KOffice PDF Fixture 1)" in raw and
                  raw.rstrip().endswith(b"%%EOF"), "PDF content or trailer was lost")
        else:
            entry, text = {"docx": ("word/document.xml", "KOffice Document Sample 1"),
                           "xlsx": ("xl/worksheets/sheet1.xml", "Widget-1"),
                           "pptx": ("ppt/slides/slide1.xml", "KOffice Deck 1")}[kind]
            with ZipFile(f) as archive:
                check(archive.testzip() is None and text in "".join(ET.fromstring(archive.read(entry)).itertext()),
                      f"Independent XML read failed for {kind}")


def incremental(run, root, src, dst, baseline):
    frozen = root / "frozen"
    shutil.copytree(src, frozen)
    old = fingerprint(dst)
    (frozen / "note.md").write_text("员工手册，冻结版\n", encoding="utf-8")
    (frozen / "deck.pptx").unlink()
    (frozen / "new").mkdir()
    (frozen / "new/内容.md").write_text("第二批\n", encoding="utf-8")
    changes = run("compare", frozen, dst, "--base", baseline)
    pin = changes["batchSha256"]
    delta = {i["path"]: i["change"] for i in changes["delta"]["items"]}
    check(changes["delta"]["baseSha256"] == baseline and pin != baseline and
          delta["new/内容.md"] == delta["new/"] == "added" and delta["note.md"] == "modified" and
          delta["deck.pptx"] == "removed" and delta["报表.xlsx"] == "unchanged", "Incorrect batch diff")
    out = root / "updated"
    opts = ("--base", baseline, "--expect", pin)
    run("increment", frozen, dst, out, code=2, reason="invalid_arguments")
    run("increment", frozen, dst, out, "--base", pin, "--expect", pin, code=1, reason="base_changed")
    run("increment", frozen, dst, dst / "another", *opts, code=1, reason="unsafe_destination")
    run("increment", frozen, dst, frozen / "another", *opts, code=1, reason="unsafe_destination")
    run("compare", frozen, frozen, "--base", pin, code=1, reason="unsafe_batch")
    (frozen / "later.md").write_text("after freeze")
    run("increment", frozen, dst, out, *opts, code=1, reason="source_changed")
    (frozen / "later.md").unlink()
    altered = root / "modified baseline"
    shutil.copytree(dst, altered)
    (altered / "ready/files/note.md").write_text("newer")
    run("increment", frozen, altered, out, *opts, code=1, reason="base_changed")
    run("compare", frozen, altered, "--base", baseline, code=1, reason="base_changed")
    check(not out.exists() and fingerprint(dst) == old, "Blocked delta published files")
    source = fingerprint(frozen)
    if os.name == "posix":
        import resource
        import signal

        def limit_writes():
            signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
            resource.setrlimit(resource.RLIMIT_FSIZE, (128, 128))

        failed = root / "interrupted-write"
        partial = subprocess.run([root / "koffice-migrate", "increment", frozen, dst, failed, *opts],
                                 cwd=root, capture_output=True, timeout=60, preexec_fn=limit_writes)
        check(partial.returncode == 1 and json.loads(partial.stdout)["reason"] == "copy_failed" and
              (failed / ".pending").is_dir() and not (failed / "ready").exists() and
              fingerprint(dst) == old and fingerprint(frozen) == source, "Failed stage was published")
        interrupted = fingerprint(failed)
        run("increment", frozen, dst, failed, *opts, code=1, reason="destination_occupied")
        check(fingerprint(failed) == interrupted, "Interrupted output was overwritten")
    receipt = run("increment", frozen, dst, out, *opts)
    check(receipt["delta"] == changes["delta"] and receipt["status"] == "incremented" and
          receipt["observed"] == changes["source"] and receipt["batchSha256"] == pin and
          run("verify", frozen, out)["status"] == "verified", "Increment verification failed")
    copied = out / "ready/files"
    check(not (copied / "deck.pptx").exists() and
          not (copied / "报表.xlsx").samefile(dst / "ready/files/报表.xlsx") and
          not (copied / "new/内容.md").samefile(frozen / "new/内容.md"), "Output aliased an input")
    current = fingerprint(out)
    run("increment", frozen, dst, out, *opts, code=1, reason="destination_occupied")
    pending = root / "stopped"
    stage = pending / ".pending/files"
    stage.mkdir(parents=True)
    shutil.copyfile(frozen / "note.md", stage / "note.md")
    recovered = root / "recovery"

    def recover_error(why):
        before = fingerprint(pending)
        run("recover", frozen, pending, recovered, "--expect", pin, code=1, reason=why)
        check(not recovered.exists() and fingerprint(pending) == before, "Damaged an interrupted batch")

    (stage / "foreign.md").write_text("unrelated")
    recover_error("invalid_pending")
    (stage / "foreign.md").unlink()
    (stage / "external.md").symlink_to(frozen / "note.md")
    recover_error("invalid_pending")
    (stage / "external.md").unlink()
    saved = (stage / "note.md").read_bytes()
    (stage / "note.md").write_text("drift")
    recover_error("invalid_pending")
    (stage / "note.md").write_bytes(saved)
    (stage.parent / "manifest.json").write_text("{}")
    recover_error("invalid_pending")
    (stage.parent / "manifest.json").unlink()
    untouched = fingerprint(pending)
    run("recover", frozen, pending, recovered, "--expect", baseline, code=1, reason="source_changed")
    check(run("recover", frozen, pending, recovered, "--expect", pin)["status"] == "recovered" and
          run("verify", frozen, recovered)["batchSha256"] == pin and fingerprint(pending) == untouched,
          "Recovery did not preserve the stopped attempt")
    restored = root / "rollback"
    run("rollback", altered, out, restored, *opts, code=1, reason="base_changed")
    run("rollback", dst, out, restored, "--base", baseline, "--expect", baseline,
        code=1, reason="current_changed")
    check(not restored.exists(), "Rollback with a stale pin was published")
    check(run("rollback", dst, out, restored, *opts)["status"] == "rollback_ready" and
          run("verify", src, restored)["batchSha256"] == baseline, "Old batch was not restored")
    independent(restored / "ready/files")
    check(fingerprint(dst) == old and fingerprint(out) == current and fingerprint(frozen) == source,
          "New batches changed old data")
    (copied / "note.md").write_text("new user edit")
    changed = fingerprint(out)
    blocked = root / "unsafe rollback"
    run("rollback", dst, out, blocked, *opts, code=1, reason="current_changed")
    check(not blocked.exists() and fingerprint(out) == changed and fingerprint(dst) == old,
          "Rollback concealed existing edits")


def exercise(binary: Path):
    with tempfile.TemporaryDirectory(prefix="koffice migration ") as temp:
        root = Path(temp)
        exe = root / "koffice-migrate"
        shutil.copy2(binary.resolve(), exe)
        src, dst = root / "来源", root / "new batch"
        for rel, fixture in CASES.items():
            (src / rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(FIXTURES / fixture, src / rel)
        original = fingerprint(src)

        def run(action, *args, code=0, reason=None):
            rc = subprocess.run([exe, action, *args], cwd=root, capture_output=True, timeout=60)
            check(rc.returncode == code, f"{action} returned {rc.returncode}: {rc.stdout[:400]} {rc.stderr[:200]}")
            result = json.loads(rc.stdout)
            check(result["ok"] is (code == 0), f"{action} status/exit mismatch")
            if reason:
                check(result["reason"] == reason, f"{action}: {result['reason']} instead of {reason}")
            return result

        run("import", src, code=2, reason="invalid_arguments")
        scan = run("scan", src)
        dry = run("dry-run", src, dst)
        check(scan["source"]["files"] == len(CASES) and scan["source"] == dry["source"] and
              not dst.exists() and original == fingerprint(src), "Preflight modified the filesystem")
        run("verify", src, dst, code=1, reason="destination_missing")
        run("import", src, dst, "--expect", "0"*64, code=1, reason="source_changed")
        check(not dst.exists(), "Stale source admitted")
        run("import", src, src / "out", code=1, reason="unsafe_destination")
        run("import", src, src, code=1, reason="unsafe_destination")
        alias = root / "alias"
        alias.symlink_to(src, target_is_directory=True)
        run("import", src, alias / "out", code=1, reason="unsafe_destination")
        run("import", alias, dst, code=1, reason="invalid_source")
        run("import", str(alias) + "/", dst, code=1, reason="invalid_source")
        run("import", src, alias, code=1, reason="unsafe_destination")
        occupied = root / "occupied"
        occupied.mkdir()
        (occupied / "keep").write_text("original")
        run("import", src, occupied, code=1, reason="destination_occupied")
        check((occupied / "keep").read_text() == "original", "Existing destination overwritten")
        bad = root / "invalid"
        bad.mkdir()
        shutil.copyfile(src / "note.md", bad / "valid.md")
        for ext in ("html", "htm", "txt", "xls", "csv", "tsv", "ods"):
            (bad / f"unsupported.{ext}").write_bytes(b"not migrated")
        (bad / "link.md").symlink_to(src / "note.md")
        (bad / "linked-directory").symlink_to(src, target_is_directory=True)
        (bad / "broken.docx").write_bytes(b"not an office file")
        (bad / "bad.md").write_bytes(b"\xff")
        for action in ("dry-run", "import"):
            rejected = run(action, bad, dst, code=1, reason="source_invalid")
            errors = [row["reason"] for row in rejected["source"]["items"]]
            check(errors.count("unsupported_format") == 7 and errors.count("symlink") == 2
                  and errors.count("sdk_rejected") == 2 and not dst.exists(), "Incomplete blocking reasons")
        receipt = run("import", src, dst, "--expect", dry["batchSha256"])
        ready = dst / "ready"
        manifest = ready / "manifest.json"
        files = ready / "files"
        check(receipt["status"] == "imported" and receipt["source"] == receipt["observed"]
              and sha256(manifest.read_bytes()).hexdigest() == dry["batchSha256"]
              and json.loads(manifest.read_bytes()) == receipt["source"], "Wrong manifest or batch")
        for row in receipt["source"]["items"]:
            if row["kind"] != "dir":
                check(row["sha256"] == original[row["path"]][0], "Wrong per-file SHA-256")
        independent(files)
        incremental(run, root, src, dst, receipt["batchSha256"])
        before = fingerprint(dst)
        check(run("verify", src, dst)["status"] == "verified"
              and run("import", src, dst)["status"] == "unchanged"
              and fingerprint(dst) == before, "Repeat migration changed output")
        note = files / "note.md"
        note.write_text("externally changed")
        for action in ("verify", "import"):
            diff = run(action, src, dst, code=1, reason="content_mismatch")
            check(any(i["path"] == "note.md" and i["reason"] == "digest_mismatch"
                      for i in diff["observed"]["items"]), "Changed item was not identified")
        check(note.read_text() == "externally changed", "Migration replaced external content")
        note.rename(files / "unexpected.md")
        diff = run("verify", src, dst, code=1, reason="content_mismatch")
        check({(i["path"], i["reason"]) for i in diff["observed"]["items"] if i["reason"]}
              == {("note.md", "missing_entry"), ("unexpected.md", "unexpected_entry")},
              "Missing or unexpected entries not identified")
        (files / "unexpected.md").rename(note)
        note.unlink()
        note.symlink_to(src / "note.md")
        run("verify", src, dst, code=1, reason="destination_invalid")
        note.unlink()
        shutil.copyfile(src / "note.md", note)
        manifest.write_text("{}")
        run("verify", src, dst, code=1, reason="manifest_mismatch")
        check(original == fingerprint(src), "Migration changed original files")
    return dict(formats=5, files=len(CASES), final_files_only=True, independent_checks=True,
                source_preserved=True, idempotent=True, unsafe_paths_blocked=True, tampering_detected=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", type=Path, default=ROOT / "target/bin/koffice-migrate")
    print(json.dumps(exercise(parser.parse_args().binary)))
