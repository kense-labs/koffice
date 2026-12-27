"""Strict same-input Aster Office / KGPUI frame comparison. Capture is opt-in."""
import argparse
import itertools
import json
import os
import platform
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from urllib.parse import quote

from PIL import Image, ImageChops

from toolchain import require_current_build, ASTER_ROOT, ROOT, SPEC, dump_json, sha256_file

CAPTURE = ROOT / "scripts/visual"
OUT = ROOT / "target/verification"
REFERENCE_LOCK = ROOT / "verification/baseline/visual.json"
FIXTURES = {
    "document": "docx/doc_01.docx",
    "spreadsheet": "xlsx/sheet_01.xlsx",
    "presentation": "pptx/deck_01.pptx",
    "markdown": "md/note_01.md",
    "pdf": "pdf/page_01.pdf",
}
VIEWPORTS = [(1280, 800), (1280, 900), (900, 800), (768, 800), (640, 900), (420, 720), (375, 812)]


def matrix(smoke):
    cases = []
    settings = [(VIEWPORTS[0], "zh-CN", "light", 1)] if smoke else list(
        itertools.product(VIEWPORTS, ("zh-CN", "en-US"), ("light", "dark"), (1, 2)))
    for surface, relative in FIXTURES.items():
        fixture = Path("verification/fixtures") / relative
        digest = sha256_file(ROOT / fixture)
        for (w, h), locale, theme, dpr in settings:
            cases.append(dict(name=f"{surface}-{w}x{h}-{locale}-{theme}-{dpr}x",
                              surface=surface, locale=locale, theme=theme, width=w, height=h, dpr=dpr,
                              fixture=fixture.as_posix(), fixture_sha256=digest))
    return cases


def dimensions(scene):
    return tuple(scene[k] * scene["dpr"] for k in ("width", "height"))


def lock_key(expected):
    variant = "smoke" if expected["smoke"] else "full"
    return "-".join([expected["platform"], expected["machine"], expected["os_release"], variant])


def read_frame(path, size):
    # Do not lose precision by implicitly reducing 16-bit channel values.
    with path.open("rb") as stream:
        header = stream.read(26)
    if len(header) < 26 or header[24] != 8 or header[25] not in (2, 6):
        raise ValueError(f"{path.name} must be RGB8 or RGBA8 PNG")
    with Image.open(path, formats=["PNG"]) as img:
        if img.size != size:
            raise ValueError(f"{path.name} dimensions {img.size}, expected {size}")
        return img.convert("RGBA")


def region_diagnostics(delta, regions):
    # Parent controls and children overlap. Only the full-frame count is additive.
    result = []
    for region in regions:
        left, top, right, bottom = region["box"]
        if not (0 <= left < right <= delta.width and 0 <= top < bottom <= delta.height):
            raise ValueError(f"Out-of-frame Aster reference region: {region}")
        local = delta.crop((left, top, right, bottom))
        count = local.width * local.height - local.histogram()[0]
        result.append(dict(region, different_pixels=count, max_channel_delta=local.getextrema()[1]))
    return sorted(result, key=lambda x: x["different_pixels"], reverse=True)


def compare_frames(golden_path, actual_path, diff_path, size, regions=()):
    # RGBA.getbbox() can ignore RGB-only changes. Max across all four channels instead.
    golden = read_frame(golden_path, size)
    actual = read_frame(actual_path, size)
    r, g, b, a = ImageChops.difference(golden, actual).split()
    delta = ImageChops.lighter(ImageChops.lighter(r, g), ImageChops.lighter(b, a))
    count = size[0] * size[1] - delta.histogram()[0]
    bbox = delta.getbbox()
    result = dict(ok=count == 0, different_pixels=count,
                  max_channel_delta=delta.getextrema()[1], difference_bounds=bbox,
                  regions=region_diagnostics(delta, regions))
    if bbox:
        y = bbox[1]
        x = delta.crop((0, y, size[0], y + 1)).getbbox()[0]
        result["first_difference"] = dict(x=x, y=y, expected=golden.getpixel((x, y)),
                                          actual=actual.getpixel((x, y)))
    delta.point(lambda x: 255 if x else 0).save(diff_path)
    return result


def contract(smoke):
    return dict(schema=1, smoke=smoke, platform=platform.system(), machine=platform.machine(),
                os_release=platform.release(), aster_revision=SPEC["baseline"]["revision"],
                inventory_sha256=sha256_file(ROOT / "verification/baseline/office.json"),
                collector={p: sha256_file(CAPTURE / p) for p in ("editor.jsx", "capture.mjs")},
                fonts={p.name: sha256_file(p) for p in sorted((ROOT / "assets/fonts").glob("*.[ot]tf"))},
                scenes=matrix(smoke))


def chrome_binary():
    override = os.environ.get("KOFFICE_CHROMIUM")
    if override:
        return str(Path(override).resolve(strict=True))
    for name in ("chromium", "chromium-browser", "google-chrome"):
        if shutil.which(name):
            return shutil.which(name)
    matches = sorted(Path.home().glob(".agent-browser/browsers/*/*.app/Contents/MacOS/Google Chrome for Testing"))
    if len(matches) == 1:
        return str(matches[0])
    raise SystemExit("Set KOFFICE_CHROMIUM to the pinned Chromium executable")


def capture(dest, expected):
    if dest.exists():
        raise SystemExit(f"Reference path already exists. Choose a new --baseline for review: {dest}")
    subprocess.run([sys.executable, str(ROOT / "scripts/baseline.py")], cwd=ROOT, check=True)
    baseline = json.loads((OUT / "baseline/report.json").read_text("utf-8"))
    chrome = chrome_binary()
    dest.parent.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(dir=dest.parent, prefix="visual-capture-") as tmp:
        work = Path(tmp)
        output = work / "golden"
        output.mkdir()
        shutil.copyfile(CAPTURE / "editor.jsx", work / "editor.jsx")
        dist = work / "dist"
        shutil.copytree(ASTER_ROOT / "packages/office/dist", dist)
        assets = {str(p.relative_to(dist)): sha256_file(p) for p in dist.rglob("*") if p.is_file()}
        if assets != baseline["assets"]:
            raise ValueError("Aster dist changed during capture")
        cases = [dict(s, fixture=str(ROOT / s["fixture"])) for s in expected["scenes"]]
        dump_json(work / "capture.json", dict(aster=str(ASTER_ROOT), chromium=chrome,
                                               scenes=cases, output=str(output)))
        subprocess.run(["node", str(CAPTURE / "capture.mjs")], cwd=work, check=True,
                       timeout=180 + 60 * len(cases))
        browser = json.loads((work / "browser.json").read_text("utf-8"))
        browser["sha256"] = sha256_file(Path(chrome))
        images, regions = {}, {}
        for scene in cases:
            path = output / (scene["name"] + ".png")
            read_frame(path, dimensions(scene))
            images[scene["name"]] = sha256_file(path)
            regions[scene["name"]] = sha256_file(path.with_suffix(".regions.json"))
        if expected != contract(expected["smoke"]):
            raise ValueError("Capture inputs changed during reference collection")
        dump_json(output / "manifest.json", dict(contract=expected, images=images, regions=regions, browser=browser,
                                                 dist_sha256=baseline["dist_sha256"]))
        output.rename(dest)
    print(f"Captured {len(images)} Aster reference frames in {dest}")
    print(f"Review manifest {lock_key(expected)} {sha256_file(dest / 'manifest.json')}")


def run_case(gui, baseline, out, scene, hashes, region_hashes):
    name = scene["name"]
    golden = baseline / (name + ".png")
    actual = out / (name + ".actual.png")
    diff = out / (name + ".diff.png")
    actual.unlink(missing_ok=True)
    diff.unlink(missing_ok=True)
    if not golden.is_file() or name not in hashes:
        return dict(ok=False, missing=True, error="Missing Aster frame or hash")
    if sha256_file(golden) != hashes[name]:
        return dict(ok=False, error="Aster frame has changed")
    metadata = golden.with_suffix(".regions.json")
    if not metadata.is_file() or name not in region_hashes:
        return dict(ok=False, missing=True, error="Missing Aster region metadata")
    if sha256_file(metadata) != region_hashes[name]:
        return dict(ok=False, error="Aster element bounds have changed")
    regions = json.loads(metadata.read_text("utf-8"))
    if not regions:
        raise ValueError("No Aster element bounds found")
    cmd = [str(gui), "--open", scene["fixture"], "--headless-capture", str(actual),
           "--width", str(scene["width"]), "--height", str(scene["height"]),
           "--locale", scene["locale"], "--theme", scene["theme"], "--dpr", str(scene["dpr"])]
    result = subprocess.run(cmd, text=True, capture_output=True, cwd=ROOT, timeout=30)
    if result.returncode:
        raise ValueError(f"Capture failed (rc={result.returncode}) {result.stderr[-800:]}")
    with Image.open(actual, formats=["PNG"]) as image:
        actual_size = image.size
    artifacts = dict(golden_sha256=hashes[name], actual_sha256=sha256_file(actual),
                     actual=actual.name, actual_size=actual_size)
    if actual_size != dimensions(scene):
        return dict(artifacts, ok=False, error=f"Frame size {actual_size}, expected {dimensions(scene)}")
    measured = compare_frames(golden, actual, diff, dimensions(scene), regions)
    return dict(measured, **artifacts, diff=diff.name)


def write_viewer(out, baseline, report):
    try:
        base = quote(Path(os.path.relpath(baseline, out)).as_posix())
    except ValueError:  # Separate Windows drives
        base = baseline.as_uri()
    payload = json.dumps(dict(report, reference=base), ensure_ascii=False).replace("<", "\\u003c")
    html = (CAPTURE / "report.html").read_text("utf-8")
    (out / "index.html").write_text(html.replace("REPORT_JSON", payload), encoding="utf-8")


def verify(baseline, expected):
    out = OUT / ("visual-smoke" if expected["smoke"] else "visual-parity")
    out.mkdir(exist_ok=True, parents=True)
    report = dict(gate=out.name, ok=False, expected=len(expected["scenes"]), checks=[])
    dest = out / "report.json"
    dump_json(dest, report)  # Invalidate any prior success before doing work.
    (out / "index.html").unlink(missing_ok=True)
    gui = ROOT / "target/bin" / ("koffice.exe" if os.name == "nt" else "koffice")
    manifest = baseline / "manifest.json"
    try:
        if not manifest.is_file():
            report["missing_baselines"] = report["expected"]
            raise ValueError(f"Missing {manifest}. Explicitly capture or import Aster frames first.")
        data = json.loads(manifest.read_text("utf-8"))
        # Smoke selects the same five approved frames, never a second independent truth.
        reference = contract(False) if expected["smoke"] and not data["contract"]["smoke"] else expected
        if data["contract"] != reference:
            raise ValueError("Reference platform, source, fonts, collector, or scenarios differ")
        if not data["browser"]["sha256"] or not data["dist_sha256"]:
            raise ValueError("Reference build provenance missing")
        report.update(manifest_sha256=sha256_file(manifest), binary_sha256=sha256_file(gui))
        reviewed = json.loads(REFERENCE_LOCK.read_text("utf-8"))
        key = lock_key(reference)
        if reviewed.get(key) != report["manifest_sha256"]:
            raise ValueError(f"Missing or changed reviewed Aster manifest for {key} in {REFERENCE_LOCK}")
        for scene in expected["scenes"]:
            try:
                check = run_case(gui, baseline, out, scene, data["images"], data["regions"])
            except (OSError, ValueError, KeyError, TypeError, subprocess.TimeoutExpired) as error:
                check = dict(ok=False, error=str(error))
            report["checks"].append(dict(scene, **check))
        checks = report["checks"]
        measured = [c for c in checks if "different_pixels" in c]
        report.update(missing_baselines=sum(c.get("missing", False) for c in checks),
                      passed=sum(c["ok"] for c in checks),
                      compared=len(measured), comparison_errors=len(checks) - len(measured))
        if len(measured) == len(checks):
            report.update(different_pixels=sum(c["different_pixels"] for c in measured),
                          max_channel_delta=max(c["max_channel_delta"] for c in measured))
        if report["manifest_sha256"] != sha256_file(manifest):
            raise ValueError("Aster manifest changed during the run")
        if report["binary_sha256"] != sha256_file(gui) or expected != contract(expected["smoke"]):
            raise ValueError("Candidate binary or inputs changed during the run")
        report["ok"] = report["expected"] > 0 and report["passed"] == report["expected"]
    except (OSError, ValueError, KeyError, TypeError) as error:
        report["error"] = str(error)
    report["skipped_scenarios"] = report["expected"] - len(report["checks"])
    dump_json(dest, report)
    write_viewer(out, baseline, report)
    print(f"{out.name}: {report.get('passed', 0)}/{report['expected']} exactly equal. {dest}")
    if not report["ok"]:
        raise SystemExit(report.get("error", "Aster and KOffice differ. See the per-frame report."))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--capture-reference", action="store_true", help="only capture Aster, never compare")
    parser.add_argument("--smoke", action="store_true", help="five diagnostic frames, never the release gate")
    parser.add_argument("--baseline", type=Path, help="reference directory containing manifest.json")
    args = parser.parse_args()
    capture_probe = args.smoke and args.capture_reference
    baseline = args.baseline or OUT / "visual-baseline" / ("smoke" if capture_probe else "full")
    baseline = baseline.resolve()
    expected = contract(args.smoke)
    if args.capture_reference:
        if ASTER_ROOT == baseline or ASTER_ROOT in baseline.parents:
            raise SystemExit("Aster is a read-only reference")
        capture(baseline, expected)
    else:
        require_current_build()
        verify(baseline, expected)


if __name__ == "__main__":
    main()
