"""Negative controls for the visual gate. No browser or K build needed."""
import io
import json
import shutil
import tarfile
import hashlib
import visual_archive
import tempfile
import unittest
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
from unittest.mock import patch

from PIL import Image

import gate_visual_parity as gate
from gate_visual_parity import compare_frames, dimensions, matrix, run_case


class FrameComparison(unittest.TestCase):
    def setUp(self):
        (gate.ROOT / "target").mkdir(exist_ok=True)
        tmp = tempfile.TemporaryDirectory(dir=gate.ROOT / "target")
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.golden, self.actual, self.diff = (self.root / f"{name}.png" for name in ("golden", "actual", "diff"))
        self.frame = Image.new("RGBA", (101, 23), (27, 80, 220, 255))
        self.frame.putpixel((42, 8), (0, 0, 0, 255))
        self.frame.save(self.golden)

    def test_product_emoji_does_not_change_aster_inventory(self):
        reviewed = json.loads((gate.ROOT / "verification/baseline/office.json").read_bytes())["fonts"]
        location = self.root / "assets/fonts"
        shutil.copytree(gate.ROOT / "assets/fonts", location)
        with patch("toolchain.ROOT", self.root):
            self.assertEqual(gate.reference_fonts(), reviewed)
            for name in ("noto-emoji-regular.ttf", "noto-emoji.LICENSE.txt"):
                resource = location / name
                content = resource.read_bytes()
                resource.unlink()
                with self.assertRaises(ValueError):
                    gate.reference_fonts()
                resource.write_bytes(content + b"!")
                with self.assertRaises(ValueError):
                    gate.reference_fonts()
                resource.write_bytes(content)

    def compare(self, candidate):
        candidate.save(self.actual, compress_level=9)
        return compare_frames(self.golden, self.actual, self.diff, self.frame.size)

    def test_different_png_encodings_same_pixels(self):
        result = self.compare(self.frame.convert("RGB"))
        self.assertTrue(result["ok"])
        self.assertEqual(result["different_pixels"], 0)
        self.assertEqual(result["max_channel_delta"], 0)

    def test_one_level_in_any_channel_fails(self):
        for channel in range(4):
            with self.subTest(channel=channel):
                changed = self.frame.copy()
                pixel = list(changed.getpixel((100, 22)))
                pixel[channel] -= 1
                changed.putpixel((100, 22), tuple(pixel))
                result = self.compare(changed)
                self.assertFalse(result["ok"])
                self.assertEqual(result["different_pixels"], 1)
                self.assertEqual(result["max_channel_delta"], 1)
                self.assertEqual(result["difference_bounds"], (100, 22, 101, 23))

    def test_removed_or_moved_ink_fails(self):
        changed = self.frame.copy()
        changed.putpixel((42, 8), changed.getpixel((0, 0)))
        self.assertEqual(self.compare(changed)["different_pixels"], 1)
        changed.putpixel((43, 8), (0, 0, 0, 255))
        result = self.compare(changed)
        self.assertEqual(result["different_pixels"], 2)
        self.assertEqual(result["max_channel_delta"], 220)

    def test_never_resize(self):
        with self.assertRaisesRegex(ValueError, "dimensions"):
            self.compare(self.frame.crop((0, 0, 100, 23)))

    def test_never_drop_channel_precision(self):
        with self.assertRaisesRegex(ValueError, "RGB8"):
            self.compare(Image.new("I;16", self.frame.size))

    def test_overlapping_reference_boxes_never_mask_or_double_count(self):
        changed = self.frame.copy()
        changed.putpixel((42, 8), (0, 0, 2, 255))
        changed.putpixel((100, 22), (0, 0, 0, 255))  # Outside any component
        changed.save(self.actual)
        regions = [dict(kind="toolbar", box=[40, 0, 60, 12]),
                   dict(kind="button", label="Save", box=[42, 8, 43, 9]),
                   dict(kind="button", label="Open", box=[40, 0, 41, 8])]
        result = compare_frames(self.golden, self.actual, self.diff, self.frame.size, regions)
        self.assertEqual(result["different_pixels"], 2)
        self.assertEqual([r["different_pixels"] for r in result["regions"]], [1, 1, 0])
        self.assertEqual([r["max_channel_delta"] for r in result["regions"]], [2, 2, 0])

    def test_missing_or_changed_reference_fails_before_capture(self):
        scene = {"name": "absent"}
        self.assertTrue(run_case(None, self.root, self.root, scene, {}, {})["missing"])
        scene["name"] = "golden"
        check = run_case(None, self.root, self.root, scene, {"golden": "wrong"}, {})
        self.assertFalse(check["ok"])
        self.assertIn("changed", check["error"])

    def test_matrix_is_complete(self):
        scenes = matrix(False)
        self.assertEqual(len(scenes), 280)
        self.assertEqual(len({s["name"] for s in scenes}), 280)
        self.assertEqual(len(matrix(True)), 5)
        self.assertIn((2560, 1800), {dimensions(s) for s in scenes})

    def test_absent_manifest_replaces_stale_green_report(self):
        report = self.root / "visual-smoke/report.json"
        gate.dump_json(report, {"ok": True})
        with patch.object(gate, "OUT", self.root), redirect_stdout(StringIO()):
            with self.assertRaisesRegex(SystemExit, "Missing"):
                gate.verify(self.root / "absent", gate.contract(True))
        data = json.loads(report.read_text())
        self.assertFalse(data["ok"])
        self.assertEqual(data["missing_baselines"], 5)
        self.assertEqual(data["skipped_scenarios"], 5)

    def test_portable_reference_archive_and_hashes(self):
        expected = {"scenes": [{"name": "one"}]}
        files = {"one.png": b"image bytes", "one.regions.json": b"[]"}
        for name, value in files.items():
            (self.root / name).write_bytes(value)
        manifest = dict(contract=expected, images={"one": hashlib.sha256(files["one.png"]).hexdigest()},
                        regions={"one": hashlib.sha256(files["one.regions.json"]).hexdigest()})
        gate.dump_json(self.root / "manifest.json", manifest)
        digest = gate.sha256_file(self.root / "manifest.json")
        archive = self.root / "baseline.tar.xz"
        dest = self.root / "restored"
        visual_archive.pack(self.root, archive, expected, digest)
        with self.assertRaises(ValueError):
            visual_archive.restore(archive, dest, expected, "unreviewed")
        self.assertFalse(dest.exists())
        visual_archive.restore(archive, dest, expected, digest)
        for name, value in files.items():
            self.assertEqual((dest / name).read_bytes(), value)
        with self.assertRaises(FileExistsError):
            visual_archive.restore(archive, dest, expected, digest)
        (self.root / "one.png").write_bytes(b"altered")
        with self.assertRaises(ValueError):
            visual_archive.pack(self.root, self.root / "corrupt.tar.xz", expected, digest)

    def test_archive_refuses_traversal_and_partial_restore(self):
        archive = self.root / "bad.tar.xz"
        with tarfile.open(archive, "w:xz") as tar:
            info = tarfile.TarInfo("../outside")
            info.size = 1
            tar.addfile(info, io.BytesIO(b"X"))
        with self.assertRaises(ValueError):
            visual_archive.restore(archive, self.root / "frames", {}, "x")
        self.assertFalse((self.root / "frames").exists())
        self.assertFalse((self.root / "outside").exists())

    def test_changed_manifest_cannot_redefine_expected_hashes(self):
        expected = gate.contract(True)
        fake = self.root / "target/bin" / ("koffice.exe" if gate.os.name == "nt" else "koffice")
        fake.parent.mkdir(parents=True)
        fake.touch()
        lock = self.root / "visual.json"
        gate.dump_json(lock, {gate.lock_key(expected): "reviewed"})
        gate.dump_json(self.root / "manifest.json", dict(contract=expected, images={},
                       browser=dict(sha256="chrome"), dist_sha256="dist"))
        with patch.multiple(gate, OUT=self.root, ROOT=self.root, REFERENCE_LOCK=lock), redirect_stdout(StringIO()):
            with self.assertRaisesRegex(SystemExit, "changed reviewed Aster manifest"):
                gate.verify(self.root, expected)


if __name__ == "__main__":
    unittest.main()
