"""Read the pinned Aster ACL, execute the shipped K source engine and probe desktop dispatch."""
import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
from urllib.parse import parse_qs, urlsplit

from toolchain import ASTER_ROOT, ROOT, dump_json, k_compiler, sha256_file, tool_env

LOCK = ROOT / "verification/baseline/office.json"
SDK = ROOT / "target/sdk/koffice"
APP = ROOT / "target/bin/koffice"
OUT = ROOT / "target/verification/enterprise-markdown"
SUITE = "markdown-matrix"
# The probe takes only initial text, operation and arguments. No golden output
# or reference code is provided to KOffice. All operations use SDK packages.
PROBE = r'''
import std;
import os;
import json;
import koffice_markdown;
import koffice_grapheme;

fn snapshot(s: const markdown::MarkdownSession&) {
    var data: u8[>..] = [];
    json::format_string(data,s.content[..]);
    print(data[..]);
}

fn main() {
    let argv = args();
    if argv.len != 7 { exit(2); }
    let action = argv[2];
    var session = markdown::MarkdownSession { .. };
    markdown::session_init(session,argv[1]);
    session.mode = if argv[5] == "visual" { markdown::MODE_VISUAL } else if argv[5] == "split" { markdown::MODE_SPLIT }
                   else { markdown::MODE_SOURCE };
    snapshot(session);
    let history = action == "undo" || action == "redo" || action == "save";
    let op = if history { "bold" } else { action };
    var result: u8[>..] = [];
    let _, _, changed = markdown::apply_editor_command(argv[1],0,grapheme::utf16_len(argv[1]),
        session.mode,op,argv[3],argv[6],result);
    var ok = changed;
    if changed {
        markdown::session_set_content(session,result[..]);
        snapshot(session);
        if action == "undo" || action == "redo" {
            ok = markdown::session_undo(session);
            snapshot(session);
        }
        if action == "redo" {
            ok = ok && markdown::session_redo(session);
            snapshot(session);
        }
    }
    var calls = 0;
    let before = session.dirty;
    if changed && action == "save" {
        ok = markdown::session_save(session) { payload =>
            calls++;
            var disk: u8[>..] = [];
            write_file("host.md",payload) && read_file("host.md",disk) && disk[..] == payload
        };
        snapshot(session);
    }
    var md = markdown::MdDocument { .. };
    if !markdown::parse(session.content[..],md) { exit(3); }
    var hr = 0;
    for item in md.blocks { if item.kind == markdown::BLOCK_HR { hr++; } }
    print("{\"accepted\":",ok,",\"hr\":",hr,",\"table\":",md.stats.table_count,
          ",\"callbackCount\":",calls,",\"mode\":",session.mode,",\"dirtyBefore\":",before,
          ",\"dirtyAfter\":",session.dirty,",\"saving\":",session.saving,
          ",\"undoDepth\":",session.undo_stack.len,",\"redoDepth\":",session.redo_stack.len,
          ",\"validUrl\":",markdown::validate_url(argv[3]),",\"alternateUrl\":",markdown::validate_url(argv[4]),"}");
}
'''

BUTTONS = {
    "加粗": "bold", "斜体": "italic", "删除线": "strike", "行内代码": "code",
    "项目列表": "bullet", "编号列表": "ordered", "任务列表": "task", "引用": "quote",
    "代码块": "code_block", "添加链接": "link", "编辑链接": "link-edit", "移除链接": "link-remove",
    "插入图片": "image", "分隔线": "hr", "表格": "table", "撤销": "undo", "重做": "redo",
    "正文": "paragraph", "左对齐": "align-left", "居中": "align-center",
    "右对齐": "align-right", "两端对齐": "align-justify",
    **{f"标题 {i}": f"h{i}" for i in range(1, 7)},
}
KEYS = {"B": "bold", "I": "italic", "Shift+S": "strike", "Shift+X": "strike", "E": "code",
        "Shift+8": "bullet", "Shift+7": "ordered", "Shift+9": "task", "Shift+B": "quote",
        "Alt+C": "code_block", "K": "link", "Z": "undo", "Shift+Z": "redo", "Y": "redo",
        "S": "save", "Alt+0": "paragraph", **{f"Alt+{i}": f"h{i}" for i in range(1, 7)}}
MODES = {"visual": "1", "source": "2", "split": "3"}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def parse_case(name, body):
    lines = re.findall(r'^        (\w+) "step-(\d+)" \{ (.*?) \}$', body, re.M)
    require([int(i) for _, i, _ in lines] == list(range(1, len(lines)+1)), name)
    query = urlsplit(json.loads(lines[0][2].removeprefix("url = "))).query
    initial = parse_qs(query, keep_blank_values=True)["markdown"][0]
    clicks = re.findall(r'click "step-\d+" \{ target = role\("\w+", "([^"]+)"\)', body)
    mode = "source" if "源码编辑" in clicks else "split" if "分屏编辑" in clicks else "visual"
    presses = re.findall(r'key = "([^"]+)"', body)
    dialog = 'aria-invalid' in body
    keys = [p for p in presses if p.startswith(("Meta+", "Control+")) and p != "Meta+A"]
    shortcut = keys[-1] if keys and not dialog else None
    operations = [BUTTONS[c] for c in clicks if c in BUTTONS]
    op = KEYS[shortcut.split("+", 1)[1]] if shortcut else operations[-1]
    fills = [json.loads(step.rsplit(" value = ", 1)[1]) for kind, _, step in lines if kind == "fill"]
    values, saved, counts = [], [], {}
    expects = [s for kind, _, s in lines if kind == "expect"]
    for step in expects:
        if 'role("textbox", "序列化 Markdown")' in step:
            values.append(json.loads(step.split(" value = ", 1)[1]))
        if 'role("textbox", "保存内容")' in step:
            saved.append(json.loads(step.split(" value = ", 1)[1]))
        match = re.fullmatch(r'target = css\("(table(?: tr| th| td)?|hr)"\) visible_count = (\d+)', step)
        if match:
            counts[match[1]] = int(match[2])
    if not dialog:
        require(values and values[0] == initial, f"{name} initial assertion")
        require(("Meta+A" in presses if mode == "visual" else
                 presses.count("ArrowLeft") == presses.count("Shift+ArrowRight") == len(initial)),
                f"{name} selection")
    return dict(id=f"scenario.{SUITE}.{name}", mode=mode, initial=initial, command=op, shortcut=shortcut,
                dialog=dialog, fills=fills, expected=dict(markdown=values, saved=saved, counts=counts),
                acl=[dict(step=int(i), action=kind, body=step) for kind, i, step in lines])


def reference(temp):
    lock = json.loads(LOCK.read_bytes())
    generator = "packages/office/tests/e2e/markdownMatrix.py"
    # Read the exact committed blob. Execute its isolated copy outside both checkouts.
    src = subprocess.check_output(["git", "--no-optional-locks", "-C", ASTER_ROOT,
                                   "show", lock["revision"] + ":" + generator], timeout=30)
    (temp / "matrix.py").write_bytes(src)
    subprocess.run([sys.executable, "-IB", "matrix.py", "suite.acl"], cwd=temp, check=True,
                   capture_output=True, timeout=30)
    path = temp / "suite.acl"
    require(sha256_file(path) == lock["markdown_matrix_sha256"], "Unreviewed ACL content")
    blocks = re.findall(r'^    scenario "([^"]+)" \{\n(.*?)^    \}', path.read_text("utf-8"), re.M | re.S)
    require([name for name, _ in blocks] == lock["suites"][SUITE] and len(blocks) == 234, "ACL inventory drift")
    return [parse_case(*b) for b in blocks], lock


def compile_engine(temp):
    manifest = json.loads((SDK / "sdk.json").read_bytes())
    for name in ("k.kcl", "k.lock"):
        shutil.copy2(SDK / name, temp / name)
    shutil.copytree(SDK / "packages", temp / "packages")
    for name, digest in manifest["files"].items():
        if name.startswith("packages/") or name in ("k.kcl", "k.lock"):
            require(sha256_file(temp / name) == digest, f"Stale SDK file {name}")
    (temp / "probe.k").write_text(PROBE, encoding="utf-8")
    env = tool_env()
    env["K_HOME"] = str(temp / "cache")
    exe = temp / "probe"
    subprocess.run([k_compiler(), "build", "--offline", "--locked", "probe.k", "-o", exe],
                   cwd=temp, env=env, check=True, timeout=300)
    return exe


def compare(case, history, result):
    expected = case["expected"]
    if case["dialog"]:
        matched = (not result["accepted"] and not result["validUrl"] and result["alternateUrl"]
                   and len(history) == 1 and all(s == history[0] for s in expected["markdown"]))
        return "url_match" if matched else "mismatch"
    if not result["accepted"]:
        return "unsupported"
    if case["command"] == "save":
        counters = {"callbackCount": 1, "undoDepth": 1, "redoDepth": 0, "mode": int(MODES[case["mode"]])-1}
        matched = (result["accepted"] is True and result.get("dirtyBefore") is True
                   and result.get("dirtyAfter") is False and result.get("saving") is False
                   and all(type(result.get(k)) is int and result[k] == v for k, v in counters.items())
                   and len(expected["saved"]) == 1 and result.get("saved") == expected["saved"]
                   and history == expected["markdown"] and history[-1:] == expected["saved"])
        return "save_match" if matched else "mismatch"
    counts = expected["counts"]
    if counts:
        observed = {key: result[key] for key in ("hr", "table") if key in counts}
        if "table" in counts:
            rows = [row.strip("|").split("|") for row in history[-1].splitlines() if row.startswith("|")]
            observed.update({"table tr": len(rows)-1, "table th": len(rows[0]) if rows else 0,
                             "table td": sum(map(len, rows[2:]))})
        result["structure"] = observed
        return "structure_match" if counts == observed else "mismatch"
    return "text_match" if expected["markdown"] == history else "mismatch"


# Coordinates are independent test expectations for the 1280x800 Chinese toolbar.
TOOLBAR = dict(zip(("bold", "italic", "strike", "code", "bullet", "ordered", "task", "quote",
                    "align-left", "align-center", "align-right", "align-justify", "link",
                    "link-remove", "image", "code_block", "hr", "table"),
                   (215,247,279,311,354,386,418,450,493,523,553,583,626,658,690,722,754,786)))


def key(name, mods=0):
    return dict(action="input", type="key", key=name, mods=mods)


def click(x, y=18):
    return dict(action="input", type="click", x=x, y=y)


def fill(value):
    return dict(action="input", type="text", text=value)


def inputs(case):
    # Exercise real Office event dispatch, including Ctrl and Cmd as separate modifiers.
    mode, command = case["mode"], case["command"]
    seq = [click({"visual":1136, "source":1190, "split":1242}[mode])]
    if case["initial"] and not case["dialog"]:
        if mode == "visual":
            seq += [key("a",1)]
        else:
            seq += [key("ArrowLeft") for _ in case["initial"]]
            seq += [key("ArrowRight",4) for _ in case["initial"]]
    if command in ("undo","redo","save"):
        seq.append(click(215))
        if command == "redo":
            seq.append(click(24))
    if case["shortcut"]:
        keys = case["shortcut"].split("+")
        mods = (1 if keys[0] == "Meta" else 2) + 4*("Shift" in keys) + 8*("Alt" in keys)
        seq.append(key(keys[-1].lower(), mods))
    elif command in ("undo","redo"):
        seq.append(click(24 if command == "undo" else 56))
    elif command == "paragraph" or re.fullmatch(r"h[1-6]", command):
        seq.extend([click(130), click(123,52+28*(0 if command=="paragraph" else int(command[1])))])
    else:
        seq.append(click(TOOLBAR["link" if command == "link-edit" else command]))
    if case["dialog"]:
        bad, valid = case["fills"]
        seq.extend([fill(bad), key("Enter"), key("s",1), key("a",1), fill(valid), key("s",1)])
        seq.append({"escape": key("Escape"), "close": click(824,310), "cancel":click(716,476)}
                   [case["id"].rsplit("-",1)[-1]])
    elif command in ("link","link-edit","image"):
        label, url = case["fills"]
        seq.extend([fill(url), key("Tab"), fill(label), key("Enter")])
    if not case["dialog"] and command != "save":
        seq.append(key("s",1))
    return seq


def inspect_desktop(case, state, text):
    if state["mdMode"] != int(MODES[case["mode"]])-1 or state["mdPromptOpen"]:
        return "mode_or_dialog"
    if type(state["saveCount"]) is not int or state["saveCount"] != (0 if case["dialog"] else 1):
        return "unexpected_save_count"
    if state["dirty"] or state["mdBytes"] != len(text.encode()):
        return "stale_state"
    if case["dialog"]:
        return "dismissed" if not state["contentGen"] and text == case["initial"] else "dialog_wrote"
    if case["expected"]["counts"]:
        parts = [line.strip("|").split("|") for line in text.splitlines() if line.startswith("|")]
        if case["command"] == "table":
            return "table_serialized" if len(parts)==4 and all(len(r)==3 for r in parts) and all(
                c.strip()=="---" for c in parts[1]) else "bad_table"
        return "rule_serialized" if text.strip() == "---" else "bad_rule"
    return "edited" if text == case["expected"]["markdown"][-1] and state["contentGen"] else "content_mismatch"


def desktop(folder, case):
    source = folder / "input.md"
    source.write_bytes(case["initial"].encode())
    actions = inputs(case)
    steps = folder / "actions.json"
    steps.write_text(json.dumps(actions), encoding="utf-8")
    run = subprocess.run([APP, "--open", source, "--script", steps, "--width", "1280", "--height", "800",
                          "--locale","zh-CN"], cwd=folder, capture_output=True, timeout=30)
    rc = run.returncode
    require(rc == 0 or (rc == 1 and b"scripted UI journey execution failed" in run.stderr),
            f'{case["id"]} desktop process failed: {run.stderr[:200]}')
    state = json.loads(run.stdout) if not rc else {}
    if not rc:
        require(state["surface"] == "markdown" and state["eventsProcessed"] == len(actions), case["id"])
    text = source.read_bytes().decode()
    trigger = "rejected" if rc else inspect_desktop(case, state, text)
    return dict(actions=actions, exit=rc, error=run.stderr.decode().strip(), trigger=trigger,
                state={k: state[k] for k in ("mdBytes", "mdMode", "mdAnchor", "mdHead", "mdPromptOpen",
                       "saveCount", "contentGen", "dirty") if k in state}, file=text)


def observe_engine(case, probe, folder):
    fills = case["fills"]
    args = fills if case["dialog"] else [fills[-1] if fills else "", ""]
    raw = subprocess.check_output([probe, case["initial"], case["command"], *args, case["mode"],
                                   fills[0] if len(fills)==2 and not case["dialog"] else ""],
                                  cwd=folder, timeout=15)
    *history, result = [json.loads(v) for v in raw.splitlines()]
    require(history[0] == case["initial"], "SDK did not open the requested input")
    stored = folder / "host.md"
    result["saved"] = [stored.read_bytes().decode("utf-8")] if stored.is_file() else []
    require(case["command"] == "save" or (result["callbackCount"] == 0 and not result["saved"]),
            "Unexpected engine save")
    return dict(**result, history=history, comparison=compare(case, history, result))


def evaluate(case, probe):
    with tempfile.TemporaryDirectory(dir=probe.parent) as work:
        folder = Path(work)
        engine = observe_engine(case, probe, folder)
        observed = desktop(folder, case)
    gaps = remaining_gaps(case, observed["trigger"], engine["comparison"])
    return dict(**case, engine=engine,
                desktop=observed, gaps=gaps, scenario_passed=not gaps)


def remaining_gaps(case, trigger, comparison):
    gaps = ["native_selection_and_focus"]
    if case["dialog"]:
        gaps += ["dialog_validation_and_dismissal", "modal_save_suppression"]
    if trigger not in ("edited","dismissed","table_serialized","rule_serialized"):
        gaps.append(trigger)
    if case["mode"] == "visual":
        gaps.append("visual_editor")
    if case["expected"]["counts"]:
        gaps.append("visible_element_counts")
    if case["expected"]["saved"] and comparison != "save_match":
        gaps.append("save_callback")
    if comparison in ("mismatch", "unsupported"):
        gaps.append(comparison)
    return gaps


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--report-only", action="store_true")
    args = parser.parse_args()
    hashes = {str(p.relative_to(ROOT)): sha256_file(p) for p in (APP, SDK / "sdk.json", LOCK, Path(__file__).resolve())}
    with tempfile.TemporaryDirectory(prefix="koffice-md-") as tmp:
        cases, lock = reference(Path(tmp))
        probe = compile_engine(Path(tmp))
        with ThreadPoolExecutor(max_workers=4) as pool:
            rows = list(pool.map(lambda case: evaluate(case, probe), cases))
    require(all(sha256_file(ROOT / p) == h for p, h in hashes.items()), "Inputs changed during the run")
    summary = dict(engine=dict(Counter(r["engine"]["comparison"] for r in rows)),
                   desktop=dict(Counter(r["desktop"]["trigger"] for r in rows)),
                   shortcut_probes=sum(bool(r["shortcut"]) for r in rows),
                   shortcut_rejections=sum(bool(r["shortcut"]) and r["desktop"]["exit"] != 0 for r in rows),
                   scenarios=len(rows), complete=sum(r["scenario_passed"] for r in rows))
    report = dict(gate="enterprise-markdown", diagnostic_only=True, ok=False, summary=summary, inputs=hashes,
                  assumptions=["scripted desktop event dispatch, no native device events",
                               "source selections in all modes, synchronous K host callbacks only, no native host focus"],
                  revision=lock["revision"], matrix_sha256=lock["markdown_matrix_sha256"], rows=rows)
    OUT.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        file = Path(tmp) / "report.json"
        dump_json(file, report)
        file.replace(OUT / "report.json")
    print(json.dumps(summary))
    return 0 if args.report_only else 1


if __name__ == "__main__":
    sys.exit(main())
