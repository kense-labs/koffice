"""Cross-read typed comments and embedded pictures without invoking an Office host."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
import struct
from tempfile import TemporaryDirectory
import xml.etree.ElementTree as ET
from zipfile import ZipFile
import zlib

from test_aster_cell_styles import invoke
from toolchain import ROOT, aster_office_baseline, sha256_file


# The same tiny GIF and JPEG fixtures used by Aster core's image_tests.rs.
GIF = bytes.fromhex("47494638396101000100800000000000ffffff2c00000000010001000002024401003b")
JPEG = bytes.fromhex(
    "ffd8ffe000104a46494600010200000100010000fffe00104c61766336322e32382e31303000"
    "ffdb004300080404040404050505050505060606060606060606060606060707070808080707"
    "0706060707080808080909090808080809090a0a0a0c0c0b0b0e0e0e111114ffc4004c0001"
    "0100000000000000000000000000000006010101000000000000000000000000000006071001"
    "00000000000000000000000000000000110100000000000000000000000000000000ffc00011"
    "080002000203012200021100031100ffda000c03010002110311003f008b004d7f7fffd9"
)


def small_png():
    def chunk(tag, payload):
        return struct.pack(">I", len(payload)) + tag + payload + struct.pack(">I", zlib.crc32(tag + payload))

    header = struct.pack(">IIBBBBB", 2, 1, 8, 2, 0, 0, 0)
    pixels = zlib.compress(bytes([0, 19, 57, 94, 32, 128, 65]))
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", pixels) + chunk(b"IEND", b"")


def exercise(cli, reference):
    binaries = (cli.resolve(strict=True), reference.resolve(strict=True))
    hashes = [sha256_file(binary) for binary in binaries]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    totals = Counter()

    def check(actual, expected):
        if actual != expected:
            raise ValueError((actual, expected))
        totals["checks"] += 1

    def call(binary, command, file, *args, error=None):
        before = file.read_bytes() if error else None
        result = invoke(binary, command, file, *args, reject=bool(error))
        totals["commands"] += 1
        if error:
            check(result, error)
            check(file.read_bytes() == before, True)
            totals["rejected"] += 1
        return result

    def verify(reader, file, node):
        path = node["path"]
        check(call(reader, "validate", file)["valid"], True)
        check(call(reader, "get", file, path)["node"], node)
        check(call(reader, "query", file, node["type"]), dict(matches=1, results=[node]))

    with TemporaryDirectory(prefix="KOffice review ") as folder:
        root = Path(folder)
        png = root / "图 标.png"
        png.write_bytes(small_png())
        broken = root / "invalid.png"
        damaged = bytearray(png.read_bytes())
        damaged[22] ^= 1
        broken.write_bytes(damaged)
        for i, writer in enumerate(binaries):
            reader = binaries[1-i]
            for ext, parent in (("docx", "/body"), ("xlsx", "/Sheet1/B2"), ("pptx", "/slide[1]")):
                file = root / f"review {i}.{ext}"
                call(reader, "create", file)
                if ext == "docx":
                    parent = call(reader, "add", file, "/body", "--type", "paragraph", "--text", "Keep this paragraph")["path"]
                if ext == "pptx":
                    call(reader, "add", file, "/", "--type", "slide", "--text", "Keep this slide")
                args = (parent, "--type", "comment", "--author", "Li & 林", "--text", "Review <items>")
                initials = () if ext == "xlsx" else ("--initials", "LL")
                position = ("--x-emu", "914400", "--y-emu", "457200") if ext == "pptx" else ()
                call(writer, "add", file, *args, "--x-emu", "1", error="use.cli.invalid_usage")
                if ext == "xlsx":
                    call(writer, "add", file, *args, "--initials", "LL", error="use.office.comment_initials_unsupported")
                if ext != "pptx":
                    call(writer, "add", file, *args, "--x-emu", "1", "--y-emu", "2",
                         error="use.office.comment_position_unsupported")
                added = call(writer, "add", file, *args, *initials, *position)
                check(added["operation"], "add-comment")
                check(added["node"]["format"]["author"], "Li & 林")
                if ext == "pptx":
                    check(added["node"]["format"]["xEmu"], "914400")
                if ext == "xlsx":
                    call(writer, "add", file, *args, error="use.office.comment_exists")
                verify(reader, file, added["node"])
                patch = ("--x-emu", "85000", "--y-emu", "42000") if ext == "pptx" else ()
                if ext != "xlsx":
                    patch += ("--initials", "BO")
                updated = call(writer, "set", file, added["path"], "--author", "Bo", "--text", "Revised & checked", *patch)
                if ext == "pptx":
                    check(updated["node"]["format"]["yEmu"], "42000")
                check(updated["operation"], "set-comment")
                check(updated["node"]["text"], "Revised & checked")
                verify(reader, file, updated["node"])
                other = "/Sheet1/C3" if ext == "xlsx" else parent
                second = call(writer, "add", file, other, "--type", "comment", "--author", "Bo", "--text", "Second")
                check(second["path"] != added["path"], True)
                check(call(reader, "query", file, "comment")["matches"], 2)
                call(writer, "remove", file, second["path"])
                verify(reader, file, updated["node"])
                call(writer, "remove", file, added["path"])
                check(call(reader, "query", file, "comment")["matches"], 0)
                if ext == "docx":
                    check(call(reader, "get", file, parent)["node"]["text"], "Keep this paragraph")
                    parent = "/body"
                for source, code in ((broken, "image_invalid"), (root, "image_input_invalid")):
                    call(writer, "add", file, parent, "--type", "picture", "--input", source,
                         error="use.office." + code)
                call(writer, "add", file, parent, "--type", "picture", "--input", png, "--width", "0",
                     error="use.office.image_invalid")
                call(writer, "add", file, parent, "--type", "picture", "--input", png, "--x-emu", "12", "--y-emu", "13",
                     error="use.cli.invalid_usage")
                output = file.with_name("preview " + file.name)
                before = file.read_bytes()
                added = call(writer, "add", file, parent, "--type", "picture", "--input", png, "--name", "图 & 例",
                             "--alt", "Chart <A>", "--width", "96", "--height", "48", "--output", output)
                check(file.read_bytes() == before, True)
                check(added["operation"], "add-image")
                image = added["createdImage"]
                check((image["format"], image["widthPx"], image["heightPx"]), ("png", 96, 48))
                check("data" in image, False)
                check(added["node"]["format"]["alt"], "Chart <A>")
                with ZipFile(output) as archive:
                    check(archive.read(image["part"].lstrip("/")) == png.read_bytes(), True)
                    for name in archive.namelist():
                        if name.endswith((".xml", ".rels")):
                            ET.fromstring(archive.read(name))
                verify(reader, output, added["node"])
                check(call(reader, "view", output, "stats")["result"]["pictureCount"], 1)
                again = call(writer, "add", output, parent, "--type", "image", "--input", png, "--height", "7")
                check(again["createdImage"]["widthPx"], 14)
                check(call(reader, "query", output, "picture")["matches"], 2)
                call(writer, "remove", output, again["path"])
                verify(reader, output, added["node"])
                call(writer, "remove", output, added["path"])
                check(call(reader, "view", output, "stats")["result"]["pictureCount"], 0)
                with ZipFile(output) as archive:
                    check(any("/media/" in name for name in archive.namelist()), False)
                if ext == "docx":
                    for fmt, content in (("gif", GIF), ("jpeg", JPEG)):
                        source = root / ("tiny." + fmt)
                        source.write_bytes(content)
                        added = call(writer, "add", file, parent, "--type", "img", "--input", source)
                        check(added["createdImage"]["format"], fmt)
                        check(call(reader, "query", file, "img")["matches"], 1)
                        check(added["createdImage"]["widthPx"], 576)
                        verify(reader, file, added["node"])
                        call(writer, "remove", file, added["path"])
                totals["lifecycles"] += 1
    return dict(hashes=hashes, **totals)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
