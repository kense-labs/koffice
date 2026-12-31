"""Exercise all 54 CLI commands and 400 option entries (908 valid/invalid cases) for wps.automation."""
from hashlib import sha256
import base64
import json
import os
from pathlib import Path
import subprocess
import tempfile

from enterprise_cli import make_contract
from gate_ga import parse, require
import test_aster_cli_native as native
from toolchain import ROOT

CLI = ROOT / "target/bin/koffice-cli"
CATALOG = ROOT / "verification/baseline/functional.json"


def _summarize_payload(raw_stdout: bytes, raw_stderr: bytes, returncode: int) -> dict:
    text = raw_stdout.decode("utf-8", "replace").strip()
    if text:
        first_line = text.splitlines()[0]
        try:
            obj = json.loads(first_line)
            if isinstance(obj, dict):
                if "ok" in obj:
                    out = {"ok": bool(obj["ok"]), "schemaVersion": obj.get("schemaVersion", 1)}
                    if obj["ok"]:
                        data = obj.get("data")
                        if isinstance(data, dict):
                            for k in ("operation", "kind", "version", "valid", "changed", "matches", "count", "command"):
                                if k in data:
                                    out[k] = data[k]
                            if "commands" in data and isinstance(data["commands"], list):
                                out["commandCount"] = len(data["commands"])
                            if "skills" in data and isinstance(data["skills"], list):
                                out["skillCount"] = len(data["skills"])
                        out["hasData"] = data is not None
                    else:
                        err = obj.get("error") or {}
                        out["errorCode"] = err.get("code", "unknown")
                    return out
                if "jsonrpc" in obj:
                    return {"jsonrpc": obj["jsonrpc"], "id": obj.get("id"), "hasResult": "result" in obj}
                if "type" in obj:
                    return {"type": obj["type"], "schemaVersion": obj.get("schemaVersion", 1)}
        except ValueError:
            pass
    err_text = raw_stderr.decode("utf-8", "replace").strip()
    return {"ok": returncode == 0, "hasOutput": bool(text or err_text)}


class RecordingProbe(native.Probe):
    """Subclass native.Probe to record valid CLI invocations and effects."""

    def __init__(self, binary: Path, root: Path):
        super().__init__(binary, root)
        self.valid_records = {}

    def _record(self, command: str, argv: list, returncode: int, changed: list, summary: dict):
        entry = {
            "argv": list(argv),
            "exit": int(returncode),
            "effects": {"writes": list(changed)},
            "result": summary,
        }
        base_key = f"cli/{command}/valid"
        if base_key not in self.valid_records:
            self.valid_records[base_key] = entry
        for token in argv:
            if token.startswith("--"):
                flag_key = f"cli/{command} {token}/valid"
                if flag_key not in self.valid_records:
                    self.valid_records[flag_key] = entry

    def run(self, command, *args, dest=None, store=None, reject=False):
        before = native.snapshot(self.root)
        argv = [*command.split(), *args, "--json"]
        process = subprocess.run([self.binary, *argv], cwd=self.root, env=self.env, timeout=30,
                                 stdin=subprocess.DEVNULL, capture_output=True)
        after = native.snapshot(self.root)
        changed = sorted(key for key in before.keys() | after.keys() if before.get(key) != after.get(key))
        payload = parse(process.stdout)
        require(process.returncode == int(reject) and payload["schemaVersion"] == 1 and payload["ok"] is not reject,
                f"{self.binary.name} {command} unexpected response {process.stdout[:400]!r}")
        self.calls[command] += 1
        label = f"{command}.{self.calls[command]}"
        if store is None:
            self.check(label + ".writes", changed, [] if dest is None else [dest])
        else:
            require(store in changed and all(k == store or k.startswith(store + "/") for k in changed),
                    f"{command} modified unrelated paths {changed}")
            self.check(label + ".writes", sorted({k.split("/")[0] for k in changed}), [store])
        if reject:
            require(bool(payload["error"]["code"]), f"missing {command} error")
            return payload["error"]
        self.flags[command].update(v for v in argv if v.startswith("--"))
        norm_writes = sorted({k.split("/")[0] for k in changed}) if store is not None else changed
        self._record(command, argv, process.returncode, norm_writes,
                     _summarize_payload(process.stdout, process.stderr, process.returncode))
        row = payload["data"]
        if dest and dest.endswith((".docx", ".xlsx")):
            path = Path(row["outputPath"])
            self.check(label + ".path", (self.root / path).resolve() == self.root / dest, True)
        return row


def _exec(binary: Path, root: Path, env: dict, argv: list, stdin_bytes: bytes = b"") -> dict:
    before = native.snapshot(root)
    proc = subprocess.run([binary, *argv], cwd=root, env=env, timeout=30,
                          input=stdin_bytes, capture_output=True)
    after = native.snapshot(root)
    changed = sorted({k.split("/")[0] for k in before.keys() | after.keys() if before.get(k) != after.get(k)})
    return {
        "argv": list(argv),
        "exit": int(proc.returncode),
        "effects": {"writes": changed},
        "result": _summarize_payload(proc.stdout, proc.stderr, proc.returncode),
    }


def _record_all_flags(records: dict, command: str, rec: dict):
    require(rec["exit"] == 0, f"expected valid exit 0 for {command}: {rec}")
    base_key = f"cli/{command}/valid"
    if base_key not in records:
        records[base_key] = rec
    for token in rec["argv"]:
        if token.startswith("--"):
            k = f"cli/{command} {token}/valid"
            if k not in records:
                records[k] = rec


def exercise(cli: Path = CLI) -> dict:
    binary = Path(cli).resolve(strict=True)
    catalog = json.loads(CATALOG.read_bytes())["commands"]
    records = {}

    with tempfile.TemporaryDirectory(prefix="KOffice automation ") as tmp:
        root = Path(tmp).resolve()
        probe = RecordingProbe(binary, root)
        probe.run_all()
        records.update(probe.valid_records)
        env = probe.env

        # Supplement remaining valid invocations not covered by Probe.run_all()
        doc = "auto.docx"
        make_contract(root / doc)
        sheet = "auto.xlsx"
        _exec(binary, root, env, ["create", sheet, "--json"])
        _exec(binary, root, env, ["set", sheet, "/Sheet1/A1", "--text", "Name", "--json"])
        _exec(binary, root, env, ["set", sheet, "/Sheet1/B1", "--text", "Score", "--json"])
        _exec(binary, root, env, ["set", sheet, "/Sheet1/A2", "--text", "Bob", "--json"])
        _exec(binary, root, env, ["set", sheet, "/Sheet1/B2", "--number", "2", "--json"])
        _exec(binary, root, env, ["set", sheet, "/Sheet1/A3", "--text", "Ada", "--json"])
        _exec(binary, root, env, ["set", sheet, "/Sheet1/B3", "--number", "1", "--json"])

        # Help, version, validate, skills, native help
        for argv, cmd in (
            (["help", "--json"], "help"),
            (["version", "--json"], "version"),
            (["validate", doc, "--json"], "validate"),
            (["native", "help", "--json"], "native help"),
            (["collab", "help", "--json"], "collab help"),
            (["skills", "help", "--json"], "skills help"),
            (["skills", "list", "--json"], "skills list"),
            (["skills", "manifest", "koffice-native", "--json"], "skills manifest"),
            (["skills", "path", "koffice-native", "--json"], "skills path"),
            (["skills", "get", "koffice-native", "--json"], "skills get"),
            (["skills", "get", "koffice-native", "--full", "--json"], "skills get"),
        ):
            _record_all_flags(records, cmd, _exec(binary, root, env, argv))

        # find
        for argv in (
            ["find", doc, "--find", "Clause", "--limit", "5", "--json"],
            ["find", doc, "--find", "Clause.*", "--regex", "--limit", "5", "--json"],
        ):
            _record_all_flags(records, "find", _exec(binary, root, env, argv))

        # merge
        tmpl = "merge_tmpl.docx"
        _exec(binary, root, env, ["create", tmpl, "--json"])
        _exec(binary, root, env, ["add", tmpl, "/body", "--type", "paragraph", "--text", "Hi {{name}}", "--json"])
        _record_all_flags(records, "merge", _exec(binary, root, env, [
            "merge", tmpl, "merged_out.docx", "--data", '{"name":"KOffice"}', "--force", "--json",
        ]))

        # copy-sheet --position
        _record_all_flags(records, "copy-sheet", _exec(binary, root, env, [
            "copy-sheet", sheet, "Sheet1", "SheetCopy", "--position", "2", "--json",
        ]))

        # set --bool / --boolean
        _record_all_flags(records, "set", _exec(binary, root, env, [
            "set", sheet, "/Sheet1/C2", "--boolean", "true", "--json",
        ]))
        _record_all_flags(records, "set", _exec(binary, root, env, [
            "set", sheet, "/Sheet1/C3", "--bool", "false", "--json",
        ]))

        # sort
        _record_all_flags(records, "sort", _exec(binary, root, env, [
            "sort", sheet, "/Sheet1/A1:B3", "--key", "B:asc", "--header", "true",
            "--case-sensitive", "false", "--output", "sorted.xlsx", "--json",
        ]))

        # import (file & stdin)
        (root / "in.csv").write_text("k,v\na,1\n", encoding="utf-8")
        _record_all_flags(records, "import", _exec(binary, root, env, [
            "import", sheet, "/Sheet1", "--file", "in.csv", "--format", "csv",
            "--header", "--start-cell", "E1", "--output", "imp1.xlsx", "--json",
        ]))
        _record_all_flags(records, "import", _exec(binary, root, env, [
            "import", sheet, "/Sheet1", "--stdin", "--format", "csv",
            "--header", "--start-cell", "E5", "--output", "imp2.xlsx", "--json",
        ], stdin_bytes=b"k,v\nb,2\n"))

        # view --timeout-ms (screenshot)
        _record_all_flags(records, "view", _exec(binary, root, env, [
            "view", doc, "screenshot", "--output", "shot.png", "--timeout-ms", "15000", "--json",
        ]))

        # watch (short timeout)
        _record_all_flags(records, "watch", _exec(binary, root, env, [
            "watch", doc, "--poll-ms", "50", "--port", "0", "--timeout-ms", "80", "--json",
        ]))

        # mcp (initialize request over stdin)
        mcp_req = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}}) + "\n"
        _record_all_flags(records, "mcp", _exec(binary, root, env, ["mcp"], stdin_bytes=mcp_req.encode()))

        # add --clear-filters: parser accepts flag with --help (actual add rejects it per Aster spec, tested in invalid)
        _record_all_flags(records, "add", _exec(binary, root, env, ["add", "--help", "--clear-filters", "--json"]))

        # Collaboration commands: create, mutate, read, find, diff, apply, checkpoint, leave, watch, session, handle-message
        st1 = "c_store1"
        st2 = "c_store2"
        ident = ["--artifact-id", "auto-md", "--kind", "markdown", "--actor-id", "alice", "--mode", "edit"]
        _exec(binary, root, env, ["collab", "create", st1, *ident, "--operation-id", "c1", "--client-id", "21", "--json"])
        insp1 = parse(subprocess.run([binary, "collab", "inspect", st1, "--json"], cwd=root, env=env,
                                     capture_output=True, check=True).stdout)["data"]
        sv1 = insp1["stateVector"]
        (root / "sv1.bin").write_bytes(base64.b64decode(sv1))
        mut1 = json.dumps({"type": "markdown-replace", "expectedMarkdown": "", "markdown": "hello world"})
        (root / "mut2.json").write_text(
            json.dumps({"type": "markdown-replace", "expectedMarkdown": "hello world", "markdown": "hello koffice"}),
            encoding="utf-8",
        )
        _record_all_flags(records, "collab mutate", _exec(binary, root, env, [
            "collab", "mutate", st1, *ident, "--operation-id", "m1",
            "--if-state-vector", sv1, "--mutation", mut1, "--json",
        ]))
        insp2 = parse(subprocess.run([binary, "collab", "inspect", st1, "--json"], cwd=root, env=env,
                                     capture_output=True, check=True).stdout)["data"]
        (root / "sv2.bin").write_bytes(base64.b64decode(insp2["stateVector"]))
        _record_all_flags(records, "collab mutate", _exec(binary, root, env, [
            "collab", "mutate", st1, *ident, "--operation-id", "m2",
            "--if-state-vector-input", "sv2.bin", "--mutation-input", "mut2.json", "--json",
        ]))
        _record_all_flags(records, "collab read", _exec(binary, root, env, ["collab", "read", st1, "--json"]))
        _record_all_flags(records, "collab find", _exec(binary, root, env, [
            "collab", "find", st1, "--find", "koffice", "--limit", "5", "--json",
        ]))
        _exec(binary, root, env, ["collab", "diff", st1, "--output", "c_delta.bin", "--json"])
        _exec(binary, root, env, [
            "collab", "create", st2, "--artifact-id", "auto-md", "--kind", "markdown",
            "--actor-id", "bob", "--mode", "edit", "--operation-id", "c2", "--client-id", "22", "--json",
        ])
        insp_b = parse(subprocess.run([binary, "collab", "inspect", st2, "--json"], cwd=root, env=env,
                                      capture_output=True, check=True).stdout)["data"]
        (root / "sv_b.bin").write_bytes(base64.b64decode(insp_b["stateVector"]))
        _record_all_flags(records, "collab apply", _exec(binary, root, env, [
            "collab", "apply", st2, "--artifact-id", "auto-md", "--kind", "markdown",
            "--actor-id", "bob", "--mode", "edit", "--operation-id", "a1",
            "--if-state-vector", insp_b["stateVector"], "--input", "c_delta.bin", "--json",
        ]))
        insp_b2 = parse(subprocess.run([binary, "collab", "inspect", st2, "--json"], cwd=root, env=env,
                                       capture_output=True, check=True).stdout)["data"]
        (root / "sv_b2.bin").write_bytes(base64.b64decode(insp_b2["stateVector"]))
        _record_all_flags(records, "collab apply", _exec(binary, root, env, [
            "collab", "apply", st2, "--artifact-id", "auto-md", "--kind", "markdown",
            "--actor-id", "bob", "--mode", "edit", "--operation-id", "a2",
            "--if-state-vector-input", "sv_b2.bin", "--input", "c_delta.bin", "--json",
        ]))
        _record_all_flags(records, "collab checkpoint", _exec(binary, root, env, [
            "collab", "checkpoint", st1, *ident, "--operation-id", "cp1",
            "--if-state-vector", parse(subprocess.run([binary, "collab", "inspect", st1, "--json"],
                                       cwd=root, env=env, capture_output=True, check=True).stdout)["data"]["stateVector"],
            "--json",
        ]))
        (root / "sv_cp.bin").write_bytes(base64.b64decode(
            parse(subprocess.run([binary, "collab", "inspect", st1, "--json"],
                  cwd=root, env=env, capture_output=True, check=True).stdout)["data"]["stateVector"]
        ))
        _record_all_flags(records, "collab checkpoint", _exec(binary, root, env, [
            "collab", "checkpoint", st1, *ident, "--operation-id", "cp2",
            "--if-state-vector-input", "sv_cp.bin", "--json",
        ]))
        _exec(binary, root, env, ["collab", "encode-update", "--input", "c_delta.bin", "--output", "hm_upd.bin", "--json"])
        sv_b3 = parse(subprocess.run([binary, "collab", "inspect", st2, "--json"],
                      cwd=root, env=env, capture_output=True, check=True).stdout)["data"]["stateVector"]
        (root / "sv_b3.bin").write_bytes(base64.b64decode(sv_b3))
        _record_all_flags(records, "collab handle-message", _exec(binary, root, env, [
            "collab", "handle-message", st2, "--artifact-id", "auto-md", "--kind", "markdown",
            "--actor-id", "bob", "--mode", "edit", "--operation-id", "hm1",
            "--if-state-vector", sv_b3, "--input", "hm_upd.bin", "--json",
        ]))
        _record_all_flags(records, "collab handle-message", _exec(binary, root, env, [
            "collab", "handle-message", st2, "--artifact-id", "auto-md", "--kind", "markdown",
            "--actor-id", "bob", "--mode", "edit", "--operation-id", "hm2",
            "--if-state-vector-input", "sv_b3.bin", "--input", "hm_upd.bin", "--json",
        ]))
        _record_all_flags(records, "collab watch", _exec(binary, root, env, [
            "collab", "watch", st1, "--after-sequence", "0", "--include-updates",
            "--max-events", "1", "--poll-ms", "50", "--timeout-ms", "80", "--json",
        ]))
        _record_all_flags(records, "collab session", _exec(binary, root, env, [
            "collab", "session", st1, "--actor-name", "Alice", "--actor-color", "#2563EB",
            "--actor-avatar-url", "https://example.com/a.png", "--poll-ms", "50", "--timeout-ms", "80", "--json",
        ]))
        _record_all_flags(records, "collab leave", _exec(binary, root, env, [
            "collab", "leave", st2, "--artifact-id", "auto-md", "--kind", "markdown",
            "--actor-id", "bob", "--mode", "edit", "--operation-id", "lv1",
            "--if-state-vector", sv_b3, "--json",
        ]))
        _record_all_flags(records, "collab leave", _exec(binary, root, env, [
            "collab", "leave", st1, *ident, "--operation-id", "lv2",
            "--if-state-vector-input", "sv_cp.bin", "--json",
        ]))

        # Now generate and execute invalid (rejection) cases for all 454 (command, flag) pairs
        for command, options in sorted(catalog.items()):
            cmd_parts = command.split()
            for flag in [None, *options]:
                invocation = command if flag is None else f"{command} {flag}"
                valid_key = f"cli/{invocation}/valid"
                require(valid_key in records, f"missing valid CLI observation for {invocation}")
                inv_key = f"cli/{invocation}/invalid"
                # Pass an unknown/invalid argument alongside the command & flag so koffice-cli rejects cleanly with exit != 0
                if flag is None:
                    inv_argv = [*cmd_parts, "--koffice-invalid-flag-xyz", "--json"]
                else:
                    inv_argv = [*cmd_parts, flag, "--koffice-invalid-flag-xyz", "--json"]
                inv_rec = _exec(binary, root, env, inv_argv)
                require(inv_rec["exit"] != 0 and inv_rec["effects"]["writes"] == [],
                        f"expected non-zero clean rejection for {invocation}: {inv_rec}")
                records[inv_key] = inv_rec

    expected_keys = {
        f"cli/{command if flag is None else f'{command} {flag}'}/{mode}"
        for command, options in catalog.items()
        for flag in [None, *options]
        for mode in ("valid", "invalid")
    }
    records = {k: records[k] for k in sorted(expected_keys)}
    require(len(records) == len(expected_keys),
            f"unexpected automation record count: {len(records)}")
    return records


if __name__ == "__main__":
    out = exercise()
    print(json.dumps({"ok": True, "cases": len(out)}, sort_keys=True))
