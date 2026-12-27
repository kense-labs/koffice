"""Exercise new desktop destinations on the temporary directory's actual filesystem."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

from aster_journeys import require
from test_pdf_desktop import fixture, inspect


def pending_save(source, payload):
    """Create the same KOS1 receipt a stopped save leaves next to its source."""
    key = sha256(os.fsencode(source.resolve())).digest()
    area = source.parent / (".koffice-save-" + key.hex())
    area.mkdir(mode=0o700)
    record = b"KOS1" + key + sha256(source.read_bytes()).digest() + sha256(payload).digest()
    (area / "receipt").write_bytes(record + sha256(record).digest())
    (area / "pending").write_bytes(payload)


def exercise(app, root):
    source = root / "文档 A.pdf"
    original = fixture()
    source.write_bytes(original)
    script = root / "actions.json"
    cases = []
    state, capture = "--output-state", "--headless-capture"
    single = dict(action="extract_pdf_page")
    multi = dict(action="extract_pdf_pages", pageIndexes=[2, 0])
    split = dict(action="split_pdf_after_page")

    def export(name):
        return dict(action="export_pdf", output=str(name))

    def run(label, steps, args=(), error=None):
        raw = json.dumps(steps, ensure_ascii=False).encode()
        script.write_bytes(raw)
        result = subprocess.run([app, "--open", source, "--script", script, "--json", *args],
                                cwd=root, capture_output=True, timeout=45)
        reply = json.loads(result.stdout)
        require(source.read_bytes() == original and script.read_bytes() == raw, label + " changed input")
        require(result.returncode == int(bool(error)), (label, result.stdout[:450]))
        if error:
            issue = reply["error"]
            require(issue["code"] == "use.office." + error, (label, issue))
            if error == "script_failed":
                require(issue["details"] == dict(reason="conflicting_script_output",
                                                phase="execution", stepIndex=1), (label, issue))
        else:
            require(reply["ok"], label)
        cases.append(label)

    def pdf(file, pages):
        data = file.read_bytes()
        require(data.startswith(b"%PDF-") and data.rstrip().endswith(b"%%EOF"), file)
        require([i for i in (1, 2, 3) if f"(Alpha page {i})".encode() in data] == pages, file)

    def png(file):
        require(file.read_bytes().startswith(b"\x89PNG\r\n\x1a\n"), file)

    def collide(label, steps, first, later, kind, before=()):
        # Measure equivalence with a temporary entry, including through symlinks.
        require(not first.exists() and not later.exists(), label)
        first.touch()
        same = later.exists() and first.samefile(later)
        first.unlink()
        if kind == "export":
            steps = [*steps, export(later)]
            args = before
            error = "script_failed"
        else:
            args = [*before, kind, later]
            error = "state_output_failed" if kind == state else "screenshot_output_failed"
        run(label, steps, args, error if same else None)
        if not same:
            if kind == state:
                require(json.loads(later.read_bytes())["pdfPages"] == 3, label)
            elif kind == capture:
                png(later)
            else:
                pdf(later, [1, 2, 3])
            later.unlink()
        return same

    first, later = root / "OUT", root / "out"
    require(not collide("distinct", [export(first)], first, root / "out.json", state), "unique path")
    pdf(first, [1, 2, 3])
    first.unlink()
    for kind in (state, capture, "export"):
        aliases = collide("pdf-to-" + kind.lstrip("-"), [export(first)], first, later, kind)
        pdf(first, [1, 2, 3])
        first.unlink()
    collide("capture-to-state", [], first, later, state, [capture, first])
    png(first)
    first.unlink()
    accent, combining = root / "caf\u00e9", root / "cafe\u0301"
    equivalent = collide("unicode", [export(accent)], accent, combining, state)
    pdf(accent, [1, 2, 3])
    accent.unlink()
    if os.name == "posix":
        alias = root / "alias"
        alias.symlink_to(root, target_is_directory=True)
        collide("directory-alias", [export(first)], first, alias / "out", capture)
        pdf(first, [1, 2, 3])
        first.unlink()

    for action, suffix, kind, pages in (
        (single, "extracted", state, [1]), (single, "extracted", "export", [1]),
        (multi, "extracted", capture, [1, 3]), (multi, "extracted", "export", [1, 3]),
        (split, "part-1", state, [1]), (split, "part-2", "export", [2, 3]),
    ):
        file = root / f"文档 A-{suffix}.pdf"
        other = root / f"文档 a-{suffix}.PDF"
        collide(action["action"] + "-" + suffix + "-" + kind.lstrip("-"), [action], file, other, kind)
        pdf(file, pages)
        if action == split:
            for i, group in ((1, [1]), (2, [2, 3])):
                part = root / f"文档 A-part-{i}.pdf"
                pdf(part, group)
                part.unlink()
        else:
            file.unlink()

    run("repeat", [export(first), dict(action="delete_pdf_pages", pageIndexes=[1]), export(first)])
    require(inspect(first.read_bytes()) == inspect(original)[::2], "second export missing")
    dest, shot = root / "state.json", root / "shot.png"
    dest.write_bytes(b"prior")
    shot.write_bytes(b"prior")
    run("overwrite-existing", [export(first)], [capture, shot, state, dest])
    pdf(first, [1, 2, 3])
    png(shot)
    require(json.loads(dest.read_bytes())["pdfPages"] == 3, dest)
    if os.name == "posix":
        payload = original.replace(b"Alpha page", b"Saved page")
        for name, other, kind in (("copy.PDF", "copy.pdf", state), ("another.PDF", "another.pdf", "export")):
            pending_save(source, payload)
            copy = root / name
            recover = dict(action="recover_copy", path=str(copy))
            collide("recover-to-" + kind.lstrip("-"), [recover], copy, root / other, kind)
            require(copy.read_bytes() == payload, copy)
        pending_save(source, payload)
        exact = root / "exact.pdf"
        run("recover-same-path", [dict(action="recover_copy", path=str(exact)), export(exact)],
            error="script_failed")
        require(exact.read_bytes() == payload, exact)
    return dict(ok=True, count=len(cases), caseAliases=aliases, unicodeAliases=equivalent, cases=cases)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", type=Path, required=True)
    with TemporaryDirectory(prefix="koffice 路径 ") as tmp:
        print(json.dumps(exercise(parser.parse_args().app.resolve(), Path(tmp).resolve())))
