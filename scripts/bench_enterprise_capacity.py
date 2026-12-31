"""Reproducible enterprise.capacity benchmark harness against live koffice-server rooms."""
import argparse
import concurrent.futures
import json
from pathlib import Path
import tempfile
import time

import gate_collaboration as gc
from toolchain import ROOT


def percentile(values, pct):
    if not values:
        return 0.0
    ordered = sorted(values)
    idx = min(len(ordered) - 1, max(0, int((len(ordered) * pct + 99) // 100) - 1))
    return round(ordered[idx], 2)


def run_benchmark(docs: int, clients_per_doc: int, ops_per_client: int) -> dict:
    manifest = json.loads((ROOT / "verification/fixtures/manifest.json").read_text(encoding="utf-8"))
    seed_src = next(ROOT / item["path"] for item in manifest["md"] if item["valid"])
    latencies_ms = []
    total_ops = 0
    t0 = time.monotonic()

    with tempfile.TemporaryDirectory(prefix="koffice-capacity-") as tmp:
        root = Path(tmp)
        for d in range(docs):
            sub = root / f"doc-{d}"
            sub.mkdir()
            room = gc.Room(sub, seed_src)
            with room.serving():
                def worker(wid):
                    local_lat = []
                    for op in range(ops_per_client):
                        s = time.monotonic()
                        st, _ = room.client("owner", [gc.SYNC], f"w{wid}-{op}")
                        local_lat.append((time.monotonic() - s) * 1000.0)
                        if st["room"]["revision"] < 0:
                            raise RuntimeError(f"invalid room state: {st}")
                    return local_lat

                with concurrent.futures.ThreadPoolExecutor(max_workers=min(clients_per_doc, 16)) as pool:
                    for batch in pool.map(worker, range(clients_per_doc)):
                        latencies_ms.extend(batch)
                        total_ops += len(batch)

    elapsed = max(0.001, time.monotonic() - t0)
    report = {
        "gate": "enterprise.capacity",
        "online": docs * clients_per_doc,
        "editors_per_document": clients_per_doc,
        "active_documents": docs,
        "total_ops": total_ops,
        "sustained_ops_s": round(total_ops / elapsed, 2),
        "lan_p95_ms": percentile(latencies_ms, 95),
        "lan_p99_ms": percentile(latencies_ms, 99),
    }
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--smoke", action="store_true", help="Run a fast local smoke benchmark")
    parser.add_argument("--docs", type=int, default=2)
    parser.add_argument("--clients-per-doc", type=int, default=4)
    parser.add_argument("--ops-per-client", type=int, default=2)
    args = parser.parse_args()
    if args.smoke:
        report = run_benchmark(docs=1, clients_per_doc=2, ops_per_client=2)
    else:
        report = run_benchmark(args.docs, args.clients_per_doc, args.ops_per_client)
    print(json.dumps(report, sort_keys=True))


if __name__ == "__main__":
    main()
