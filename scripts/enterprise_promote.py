"""Re-assess original GA evidence. Only copy the approved candidate locally."""
import argparse
import json
from pathlib import Path
import sys
import tempfile

import enterprise_candidate as rc
import gate_ga as ga


def promote(root, *, check_only):
    assessment = ga.assess(root)
    ga.require(assessment["ok"] is True, f"GA blocked, {assessment['missing_receipts']} missing receipts")
    candidate = assessment["candidate"]
    if check_only:
        return candidate
    target = root / "target/enterprise" / candidate["version"]
    ga.require(target.resolve() == target and not target.exists(), "unsafe or existing enterprise version")
    target.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=target.parent) as tmp:
        work = Path(tmp) / "verified"
        work.mkdir()
        rc.copy_inputs(root / rc.CANDIDATE, work)
        # An out-of-band update must invalidate this local promotion, even when
        # a second valid snapshot has appeared during the copy.
        ga.require(ga.assess(root) == assessment, "GA evidence changed during promotion")
        # Verify the files actually being promoted after the potentially long
        # replay checks, not only at the instant when they were copied.
        ga.require(rc.validate(root, work, ga.sources(root)) == candidate, "staged artifacts changed")
        receipt = dict(gate="ga-local-promotion-v1", candidate=candidate,
                       indexes={s: assessment["scopes"][s]["index"] for s in ga.SCOPES})
        (work / "promotion.json").write_text(json.dumps(receipt, indent=2) + "\n", encoding="utf-8")
        work.rename(target)
    return candidate


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check-only", action="store_true")
    args = parser.parse_args()
    try:
        candidate = promote(ga.ROOT, check_only=args.check_only)
        print("Verified only" if args.check_only else "Promoted locally", candidate["version"], candidate["id"])
    except ga.ERRORS as exc:
        print("Enterprise promotion blocked:", exc, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
