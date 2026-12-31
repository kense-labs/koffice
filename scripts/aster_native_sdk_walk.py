"""Run external Bombadil clicks in persistent Cocoa SDK editors, then audit both traces."""
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile
from concurrent.futures import ThreadPoolExecutor

import aster_functional as functional
from aster_local_contracts import write
import gate_ga as ga
from gate_bombadil import executable
from sdk_build import SDK
from sdk_cases import cases
from toolchain import ROOT

TEST = "scripts/aster_native_sdk_walk.py"
SPEC = ROOT / "verification/bombadil/native-editor.ts"
HOST = ROOT / "scripts/native/editor_walk.m"
KEY = "sdk.native"
STEPS = 100000


def audit(tool, binary, kind, phase, candidate, seed_hash, target, steps):
    """Consume Bombadil's own recorded transitions, including action/settled flags."""
    negative = phase == "negative"
    raw, combined = hashlib.sha256(), hashlib.sha256()
    distinct = set()
    last = None
    index = -1
    with tempfile.TemporaryFile() as stream, target.open("xb") as output:
        subprocess.run([tool, "trace", "--json", binary], stdout=stream, check=True, timeout=600)
        stream.seek(0)
        for index, line in enumerate(stream):
            item = json.loads(line)
            meta = item["metadata"]
            state = meta["state"]
            ga.require(item["index"] == state["step"] == state["revision"] == index and
                       state["kind"] == kind and state["limit"] == steps and state["visible"] == 1 and
                       meta.get("settled", True) and not meta.get("not_applied"), f"invalid step {index}")
            if negative and index == 1:
                ga.require(state["failure"] == "negative" and
                           [v["name"] for v in meta["violations"]] == ["consistent"], "missed negative control")
                continue
            ga.require(state["failure"] is None and meta["violations"] == [], f"failed transition {index}")
            digest = state["digest"]
            ga.require((digest == seed_hash) == state["baseline"] == (index % 2 == 0), "incorrect undo content")
            if not index:
                ga.require(meta["action"] is None, "invalid initial action")
                continue
            click = meta["action"]["Click"]
            name = ("Edit", "Undo", "Redo", "Undo")[(index-1) % 4]
            ga.require(meta["action_taken"] and click["command"] == state["command"] == name and
                       0 <= click["value"] == state["value"] <= 999 and
                       click["dark"] == state["dark"] in (0, 1), "unexpected toolbar action")
            if name == "Edit":
                last = digest
                distinct.add(click["value"])
            if name == "Redo":
                ga.require(digest == last, "redo did not reconstruct the edit")
            record = dict(seq=index, format=kind, scope="macos", candidate=candidate["id"],
                          artifact=candidate["builds"]["macos"]["artifact"], action=name,
                          args=dict(value=click["value"], dark=click["dark"]), state_sha256=ga.canonical(state))
            combined.update(bytes.fromhex(ga.canonical(record)))
            payload = json.dumps(dict(record, phase=phase), separators=(",", ":")).encode()+b"\n"
            raw.update(payload)
            output.write(payload)
    ga.require(index == (1 if negative else steps) and (negative or len(distinct) >= min(16,steps//8)),
               f"incomplete {kind} {phase}: {index}")
    return raw.hexdigest(), combined.hexdigest()


def exercise(tool, host, work, kind, seed, candidate, steps, negative=False):
    before = ga.hash_file(seed)
    result = dict(steps=steps, replayed=steps, real_window=True, driver="bombadil", seed_sha256=before)
    for phase in (("negative",) if negative else ("walk","replay")):
        print(kind, phase, flush=True)
        trace = work / f"{kind}-{phase}.bin"
        args = [tool, "external", "test", "--specification", SPEC, "--output-path", trace,
                "--exit-on-violation", "--time-limit", "3600s"]
        if phase == "replay":
            args.extend(["--reproduce", work / f"{kind}-walk.bin"])
        args.extend(["--",host,SDK/"assets/fonts",kind,seed,str(steps),str(int(negative))])
        log = trace.with_suffix(".log")
        with log.open("w") as stream:
            proc = subprocess.run(args,cwd=work,stdout=stream,stderr=subprocess.STDOUT,timeout=3700)
        ga.require(proc.returncode == (2 if negative else 0), f"Bombadil failed, see {log}")
        ga.require(before == ga.hash_file(seed), "fixture changed")
        raw, digest = audit(tool,trace,kind,phase,candidate,before,trace.with_suffix(".jsonl"),steps)
        result[phase+"_sha256"] = raw
        result["digest" if phase=="walk" else "replay_digest"] = digest
        if phase == "replay":
            ga.require(result["digest"] == digest, f"non-deterministic {kind} replay")
    return result


def run():
    scope = functional.host_scope()
    ga.require(scope == "macos", "requires Cocoa")
    files = ga.sources(ROOT)
    source = ga.canonical(files)
    candidate = functional.identity(scope,source)
    row = ga.inventory(ROOT)[KEY]
    binding = row["binding"]
    base = ROOT / functional.OUT / "evidence" / scope
    tool = executable()
    work = Path(tempfile.mkdtemp(prefix="native-sdk-",dir=ROOT/"target"))
    print(work,flush=True)
    host = work / "host"
    subprocess.run(["clang","-fobjc-arc","-Wall","-Werror","-framework","Cocoa","-I",SDK/"include",
                    "-L",SDK/"lib","-lkoffice",f"-Wl,-rpath,{SDK}/lib",HOST,"-o",host],check=True,timeout=120)
    fingerprint = ga.hash_file(host)
    fixture = {kind:next(p for f,p,ok in cases() if ok and f==kind) for kind in ga.EDITORS}
    exercise(tool,host,work,"md",fixture["md"],candidate,8,True)

    def editor(kind):
        return exercise(tool,host,work,kind,fixture[kind],candidate,STEPS)

    with ThreadPoolExecutor(max_workers=2) as pool:
        results = dict(zip(ga.EDITORS,pool.map(editor,ga.EDITORS)))
    ga.require(ga.sources(ROOT)==files and candidate==functional.identity(scope,source) and
               ga.hash_file(host)==fingerprint, "native inputs changed")
    ga.check_details(KEY,results,scope)
    folder = base/"observations"/KEY
    folder.mkdir(parents=True,exist_ok=True)
    for kind in results:
        for phase in ("walk","replay"):
            path=work/f"{kind}-{phase}.jsonl"
            path.replace(folder/path.name)
    data = write(folder/"1",results)
    trace = dict(id=KEY,scope=scope,source=source,candidate=candidate["id"],
                 artifact=candidate["builds"][scope]["artifact"],status="passed",
                 test=TEST,test_sha256=files[TEST],binding_sha256=ga.canonical(binding),
                 driver_sha256=fingerprint,driver_source_sha256=ga.hash_file(HOST),
                 steps=["negative"]+[f"{k}-{phase}" for k in results for phase in ("walk","replay")],
                 assertions=[dict(name=binding["assertions"][0]["name"],observed_sha256=data)])
    digest = write(base/"traces"/(KEY+".json"),trace)
    ga.check_case(ROOT,scope,row,digest,source,candidate,files,base=base)
    print("Native SDK editor walks and replays verified",flush=True)


if __name__ == "__main__":
    run()
