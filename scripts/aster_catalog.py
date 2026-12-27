"""Aster functional IDs. Loading the reviewed catalog requires only the standard library."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
CATALOG = Path("verification/baseline/functional.json")
DIGEST = "abe3edeb3fdde7dbb663a434aadc0f45698f6e1f7a870c7d69fd13d0e40514b5"


def unique(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate catalog field {key}")
        result[key] = value
    return result


def canonical(data):
    encoded = json.dumps(data, ensure_ascii=False, sort_keys=True, separators=(",", ":"), allow_nan=False)
    return sha256(encoded.encode("utf-8")).hexdigest()


def load(root):
    """Read only the local catalog. A reordered array changes its reviewed digest."""
    path = Path(root).resolve() / CATALOG
    if not path.is_file() or path.resolve() != path:
        raise ValueError(f"missing or linked catalog {CATALOG}")
    data = json.loads(path.read_text("utf-8"), object_pairs_hook=unique)
    if canonical(data) != DIGEST:
        raise ValueError("unreviewed Aster functional catalog")
    return data


def generate():
    """Rebuild IDs from the reference checkout. No ACL bodies or expectations are stored."""
    import aster_cli_contract
    import aster_journeys
    import baseline
    import enterprise_markdown

    office = json.loads((ROOT / "verification/baseline/office.json").read_text("utf-8"),
                        object_pairs_hook=unique)
    # Check the live extension/template inventory and the CLI source revision.
    try:
        live = baseline.inventory()
    except SystemExit as error:
        raise ValueError(f"Aster baseline check failed: {error}") from error
    if live != office:
        raise ValueError("reference differs from office.json")
    rows, revision = aster_journeys.reference()
    with TemporaryDirectory() as tmp:
        matrix, lock = enterprise_markdown.reference(Path(tmp))
    if revision != office["revision"] or lock != office:
        raise ValueError("inconsistent Aster scenario references")

    scenarios = {}

    def add(name, steps, assertions):
        if name in scenarios or not assertions or len(steps) != len(set(steps)):
            raise ValueError(f"invalid scenario or duplicate step {name}")
        if [step for step in steps if step in assertions] != assertions:
            raise ValueError(f"assertions out of sequence in {name}")
        scenarios[name] = dict(steps=steps, assertions=assertions)

    for row in rows:
        add(row["id"], [step["id"] for step in row["steps"]], row["assertions"])
    for row in matrix:
        steps = [(f"step-{s['step']}", s["action"]) for s in row["acl"]]
        add(row["id"], [key for key, _ in steps], [key for key, op in steps if op == "expect"])
    expected = {f"scenario.{suite}.{name}" for suite, names in office["suites"].items() for name in names}
    if set(scenarios) != expected:
        raise ValueError("scenario inventory differs from office.json")
    commands = {name: info["options"] for name, info in aster_cli_contract.inventory()["commands"].items()}
    if any(options != sorted(set(options)) for options in commands.values()):
        raise ValueError("duplicate or unordered command options")
    return dict(scenarios=scenarios, commands=commands,
                extensions=office["extensions"], templates=office["templates"])


def check_reference():
    reviewed = load(ROOT)
    if generate() != reviewed:
        raise ValueError("Aster functional IDs differ from the reviewed catalog")
    return reviewed


def summary(data):
    return dict(sha256=canonical(data), scenarios=len(data["scenarios"]),
                steps=sum(len(s["steps"]) for s in data["scenarios"].values()),
                assertions=sum(len(s["assertions"]) for s in data["scenarios"].values()),
                commands=len(data["commands"]), commandOptions=sum(map(len, data["commands"].values())),
                extensions=len(data["extensions"]), templates=len(data["templates"]))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--offline", action="store_true", help="check the local reviewed digest only")
    group.add_argument("--generate", action="store_true", help="print the candidate catalog for review")
    args = parser.parse_args()
    if args.generate:
        print(json.dumps(generate(), sort_keys=True, ensure_ascii=False, indent=2))
    else:
        print(json.dumps(summary(load(ROOT) if args.offline else check_reference())))


if __name__ == "__main__":
    main()
