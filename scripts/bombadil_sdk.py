"""Run generated operations through a relocated native SDK, including approval."""
import json
from pathlib import Path
import shutil

from gate_sdk import build_consumer
from sdk_build import SDK, current
from sdk_cases import KINDS, MANIFEST, exercise
from toolchain import ROOT


class Sdk:
    def __init__(self, work: Path):
        current()
        self.root = work / "sdk"
        shutil.copytree(SDK, self.root)
        self.consumer = build_consumer(self.root)
        fixtures = json.loads(MANIFEST.read_bytes())
        self.files = {kind: [ROOT / f["path"] for f in fixtures[kind] if f["valid"]] for kind in KINDS}

    def actions(self):
        return [f"{mode}.{kind}" for mode in ("sdk", "ai") for kind in KINDS]

    def step(self, name, value):
        group, kind = name.split(".")
        mode = "embed" if group == "sdk" else "ai"
        return exercise(self.consumer, self.root / "assets/fonts", kind, self.files[kind][value],
                        value, mode, self.root)
