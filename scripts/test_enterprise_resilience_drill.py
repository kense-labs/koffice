"""Single-node resilience & failover drill for koffice-server (zero acknowledged losses, failover <= 60s)."""
import json
from pathlib import Path
import tempfile
import time

import gate_collaboration as gc
from gate_ga import require
from toolchain import ROOT


def main():
    manifest = json.loads((ROOT / "verification/fixtures/manifest.json").read_text(encoding="utf-8"))
    seed_src = next(ROOT / item["path"] for item in manifest["md"] if item["valid"])

    with tempfile.TemporaryDirectory(prefix="koffice-resilience-") as tmp:
        root = Path(tmp)
        room = gc.Room(root, seed_src)

        # Phase 1: Commit 3 acknowledged revisions before simulated node outage
        with room.serving():
            for i in range(1, 4):
                st, _ = room.client("owner", [gc.submission("md", i)], f"commit-{i}")
                require(st["room"]["revision"] == i, f"expected revision {i}: {st}")
            _, before_export = room.client("owner", [gc.SYNC, {"action": "save"}], "pre-outage")
            expected_bytes = before_export.read_bytes()

        # Phase 2: Measure restart/failover recovery time and verify zero acknowledged losses
        t0 = time.monotonic()
        with room.serving():
            st_after, after_export = room.client("owner", [gc.SYNC, {"action": "save"}], "post-outage")
            failover_s = round(time.monotonic() - t0, 3)
            require(st_after["room"]["revision"] == 3, f"lost acknowledged revision after restart: {st_after}")
            require(after_export.read_bytes() == expected_bytes, "exported bytes diverged after failover")
            # New write after recovery succeeds cleanly
            st_next, _ = room.client("owner", [gc.submission("md", 4)], "post-recovery-write")
            require(st_next["room"]["revision"] == 4, f"post-recovery write failed: {st_next}")

        require(failover_s <= 60.0, f"failover exceeded 60s SLO: {failover_s}s")

        # Validate deploy manifests exist and parse cleanly
        for rel in ("deploy/private-cloud.json", "deploy/offline.json"):
            cfg = json.loads((ROOT / rel).read_text(encoding="utf-8"))
            require(cfg.get("schemaVersion") == 1 and cfg["service"]["binary"] == "bin/koffice-server",
                    f"invalid deploy manifest {rel}")

    print(json.dumps({
        "ok": True,
        "gate": "enterprise.resilience.drill",
        "acknowledged_losses": 0,
        "failover_s": failover_s,
        "revisions_recovered": 3,
        "post_recovery_revision": 4,
    }, sort_keys=True))


if __name__ == "__main__":
    main()
