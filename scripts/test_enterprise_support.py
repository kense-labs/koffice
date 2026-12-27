"""Exercise diagnostic aggregation only. All daily records are synthetic."""
from datetime import date, timedelta
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from enterprise_support import summarize


END = date(2024, 3, 15)


def sample():
    return dict(open_p0=0, open_p1=0, daily=[
        dict(host_sha256=f"{host:064x}", day=(END-timedelta(days=i)).isoformat(),
             sessions=86 if i == 0 else 66, crashes=int(i == 0))
        for host in (3, 1, 2) for i in range(30)])


class PilotTests(unittest.TestCase):
    def test_unordered_across_leap_day_exact_boundary(self):
        report = summarize(sample(), END)
        self.assertEqual(report["pilots"], [
            dict(host_sha256=f"{host:064x}", consecutive_days=30, sessions=2000, crashes=1)
            for host in (1, 2, 3)])

    def test_duplicate_gap_short_window_and_missing_host(self):
        rows = sample()["daily"]
        for daily in (rows + rows[:1], rows[:14]+rows[15:], rows[1:], rows[30:],
                      rows[:14]+rows[15:]+[dict(rows[14], day="2024-02-14")]):
            with self.assertRaises(ValueError):
                summarize(dict(sample(), daily=daily), END)

    def test_each_host_must_meet_threshold(self):
        for patch in (dict(sessions=85), dict(crashes=True), dict(sessions=1, crashes=2),
                      dict(crashes=-1), dict(sessions=86.0), dict(day="2024-02-30"),
                      dict(day="2024-03-16"), dict(host_sha256="anonymous"), dict(user="private")):
            data = sample()
            data["daily"][0].update(patch)
            with self.subTest(patch=patch), self.assertRaises(ValueError):
                summarize(data, END)
        for field in ("open_p0", "open_p1"):
            with self.assertRaises(ValueError):
                summarize(dict(sample(), **{field: 1}), END)

    def test_file_diagnostic_and_duplicate_json_keys(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "counts.json"
            cmd = [sys.executable, "-B", Path(__file__).with_name("enterprise_support.py"), path]
            raw = json.dumps(sample())
            path.write_text(raw)
            out = subprocess.run(cmd, capture_output=True, check=True)
            self.assertEqual(json.loads(out.stdout), dict(diagnostic_only=True, details=summarize(sample(), END)))
            path.write_text('{"open_p0":1,' + raw[1:])
            bad = subprocess.run(cmd, capture_output=True)
            self.assertEqual((bad.returncode, bad.stdout), (1, b""))


if __name__ == "__main__":
    unittest.main()
