"""Check native CLI write destinations against Aster and against the actual bytes."""
import argparse
from collections import Counter
from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from zipfile import ZipFile

from toolchain import ROOT, aster_office_baseline, sha256_file


def exercise(cli, reference):
    koffice, aster = cli.resolve(strict=True), reference.resolve(strict=True)
    hashes = [sha256_file(p) for p in (koffice, aster)]
    if hashes[0] == hashes[1]:
        raise ValueError("Two distinct programs are required")
    counts = Counter()

    def check(label, actual, expected):
        if actual != expected:
            raise AssertionError((app.name, label, str(actual)[:250], str(expected)[:250]))
        counts["checks"] += 1

    def run(*args, output, same=None, error=None):
        counts["aster" if app == aster else "koffice"] += 1
        proc = subprocess.run([app, *args, "--json"], cwd=base, capture_output=True, timeout=30)
        value = json.loads(proc.stdout or proc.stderr)
        check(args, (proc.returncode, value["ok"]), (int(bool(error)), not error))
        dest = base / output
        if error:
            check(args, value["error"]["code"], error)
            check(args, dest.exists(), False)
            return
        row = value["data"]
        data = dest.read_bytes()
        check(args, row["revision"], dict(archiveBytes=len(data), sha256=sha256(data).hexdigest()))
        check(args, (base / row["outputPath"]).resolve(strict=True), dest.resolve(strict=True))
        if same is not None:
            check(args, row["inPlace"], same)
        return row

    for app in (aster, koffice):
        with TemporaryDirectory(prefix="KOffice 写入路径 ") as home:
            base = Path(home).resolve()
            sub = base / "子 目录"
            sub.mkdir()
            word, sheet, slides = "合同 1.docx", "台账 2.xlsx", "演示 3.pptx"
            for file in (word, sheet, slides):
                run("create", file, output=file)
            run("add", word, "/body", "--type", "paragraph", "--text", "初始", output=word, same=True)
            run("add", slides, "/", "--type", "slide", "--text", "开场", "--output", "./" + slides,
                output=slides, same=True)
            start = (base / word).read_bytes()
            cases = [(word, word, True), (word, "./" + word, True), (word, str(base / word), True),
                     (word, "子 目录/../" + word, False), (word, "新 合同.docx", False),
                     ("子 目录/" + word, "子 目录//" + word, True)]
            if os.name != "nt":
                (base / "link").symlink_to(sub, target_is_directory=True)
                cases += [("子 目录/" + word, "link/" + word, False),
                          ("子 目录/" + word, "子 目录\\" + word, False)]
            for src, dest, same in cases:
                (base / src).write_bytes(start)
                run("set", src, "/body/p[1]", "--text", "更新", "--output", dest, output=dest, same=same)
                check("file edited", (base / dest).read_bytes() != start, True)
                if (base / src).resolve() != (base / dest).resolve():
                    check("source preserved", (base / src).read_bytes(), start)
            missing = "缺失/" + word
            original = (base / word).read_bytes()
            run("set", word, "/body/p[1]", "--text", "失败", "--output", missing,
                output=missing, error="use.office.package_save_failed")
            check("rejection", (base / word).read_bytes(), original)
            (base / "values.csv").write_text("Name,Monthly\n甲,123\n乙,555\n", encoding="utf-8")
            run("import", sheet, "/Sheet1", "values.csv", "--header", "--output", sheet, output=sheet, same=True)
            run("sort", sheet, "/Sheet1", "--key", "B:desc", "--header", "true", "--output", "./" + sheet,
                output=sheet, same=True)
            (base / "empty.csv").write_bytes(b"")
            with ZipFile(base / sheet, "a") as archive:
                archive.comment = b"preserve custom ZIP metadata"
            before = (base / sheet).read_bytes()
            for name, same in (("./" + sheet, True), ("copy.xlsx", False)):
                row = run("import", sheet, "/Sheet1", "empty.csv", "--output", name,
                          output=name, same=same)
                check("empty CSV", row["changed"], False)
                if app == koffice:
                    check("no-op output", (base / name).read_bytes(), before)
                    check("no-op original", (base / sheet).read_bytes(), before)
    return dict(hashes=hashes, **counts)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
