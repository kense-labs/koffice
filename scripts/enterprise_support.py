"""Check local pilot daily counts. This diagnostic never issues a GA receipt."""
import argparse
from datetime import date
import json
from pathlib import Path
import re

from gate_ga import check_details, parse, require


def summarize(data, today):
    require(set(data) == {"open_p0", "open_p1", "daily"} and type(data["daily"]) is list,
            "expected priorities and daily counts")
    hosts = {}
    for row in data["daily"]:
        require(type(row) is dict and set(row) == {"host_sha256", "day", "sessions", "crashes"},
                "unexpected daily fields")
        host, day = row["host_sha256"], row["day"]
        require(type(host) is str and re.fullmatch("[0-9a-f]{64}", host), "invalid host digest")
        require(type(day) is str and re.fullmatch("[0-9]{4}-[0-9]{2}-[0-9]{2}", day), "invalid day")
        try:
            observed = date.fromisoformat(day)
        except ValueError:
            raise ValueError("invalid calendar day") from None
        require(observed <= today, "future pilot day")
        sessions, crashes = row["sessions"], row["crashes"]
        require(type(sessions) is int and type(crashes) is int and 0 <= crashes <= sessions,
                "invalid daily counts")
        counts = hosts.setdefault(host, {})
        require(observed not in counts, "duplicate host day")
        counts[observed] = (sessions, crashes)

    pilots = []
    for host, counts in sorted(hosts.items()):
        days = (max(counts) - min(counts)).days + 1
        require(len(counts) == days, "missing daily record")
        pilots.append(dict(host_sha256=host, consecutive_days=days,
                           sessions=sum(n for n, _ in counts.values()),
                           crashes=sum(n for _, n in counts.values())))
    result = dict(open_p0=data["open_p0"], open_p1=data["open_p1"], pilots=pilots)
    check_details("enterprise.support", result)
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("counts", type=Path)
    args = parser.parse_args()
    try:
        details = summarize(parse(args.counts.read_bytes()), date.today())
    except (OSError, ValueError, RecursionError):
        parser.exit(1, "Invalid or insufficient pilot data. Check daily counts and GA thresholds.\n")
    print(json.dumps(dict(diagnostic_only=True, details=details), sort_keys=True))
