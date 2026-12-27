"""Read-only index of Aster's Rust CLI dispatchers, option tables and integration tests.

This is static discovery, never a behavioral pass. No Rust source or binary
is executed. Command aliases and flags retain their actual spellings. Finite
argument tables are expanded separately from unresolved expressions.
"""
import argparse
import ast
from collections import defaultdict
from hashlib import sha256
import json
from pathlib import Path
import re

from toolchain import ASTER_ROOT, ROOT

CLI = ASTER_ROOT / "crates/office/crates/cli"
SOURCES = {"root": "lib", "native": "office_native_cli", "collab": "office_collaboration_cli",
           "skills": "office_skills"}
FLAG = re.compile(r'"(--[a-z][a-z0-9-]*)"')
# These are reviewed independent examples in enterprise_cli.Probe. They do
# not cover every value, option interaction, failure, or supported file kind.
SAMPLES = {
    "get": ["--depth"], "create": [], "validate": [], "query": [],
    "find": ["--find", "--limit", "--regex"], "add": ["--type", "--text"],
    "set": ["--find", "--replace", "--occurrence", "--output"],
    "merge": ["--data", "--force"], "batch": ["--input", "--output"],
}


SHEET_TEST = "tests/test_sort_header.py"
NATIVE_TEST = "scripts/test_aster_cli_native.py"
SHEET_SAMPLES = {
    "sort": ({"--key", "--header", "--case-sensitive", "--output"}, "非 ASCII 大小写折叠、关联元数据、复杂范围和完整变更记录"),
    "import": ({"--file", "--stdin", "--format", "--header", "--start-cell", "--output"},
               "复杂公式、日期时间、复杂样式与筛选条件和完整变更记录"),
}


# Commands with additional dual-CLI probes run by gate_aster. These samples
# describe the specific arguments checked, never whole-command equivalence.
IDENTITY = {"--actor-id", "--artifact-id", "--operation-id", "--mode", "--kind"}
PAIRED_SAMPLES = {
    "scripts/test_aster_preview_contract.py": {
        "watch": ({"--port", "--poll-ms", "--timeout-ms"}, "长时监听、大文件与并发写入"),
        "view": ({"--timeout-ms"}, "双端校验超时参数和错误，成功截图仅在 KOffice 端执行"),
    },
    "scripts/test_aster_discovery.py": {
        name: (set(), "完整帮助文本、版本发布策略及别名")
        for name in ("help", "version", "native help", "collab help", "skills help")
    },
    "scripts/test_aster_skill_assets.py": {
        "skills " + verb: ({"--full"} if verb == "get" else set(), "安装损坏和平台差异")
        for verb in ("get", "list", "path", "manifest")
    },
    "scripts/test_aster_replica.py": {
        "collab read": (set(), "非 Markdown 副本"),
        "collab find": ({"--find", "--limit"}, "跨段搜索及非 Markdown 副本"),
        "collab mutate": (IDENTITY | {"--if-state-vector", "--if-state-vector-input", "--mutation",
                                      "--mutation-input"}, "非 Markdown 变更和权限切换"),
        "collab checkpoint": (IDENTITY | {"--if-state-vector", "--if-state-vector-input"}, "并发检查点"),
        "collab apply": (IDENTITY | {"--input", "--if-state-vector"}, "乱序并发历史"),
        "collab leave": (IDENTITY | {"--if-state-vector"}, "多客户端竞态"),
    },
    "scripts/test_aster_collab_watch.py": {
        "collab watch": ({"--after-sequence", "--include-updates", "--max-events", "--poll-ms",
                          "--timeout-ms"}, "长时间断线、非 Markdown 更新及其他参考构建的序列化差异"),
    },
    "scripts/test_aster_collab_options.py": {
        "collab handle-message": (IDENTITY | {"--if-state-vector", "--if-state-vector-input"}, "异常消息及重连"),
        "collab apply": (IDENTITY | {"--if-state-vector-input"}, "多文档及网络故障"),
        "collab leave": (IDENTITY | {"--if-state-vector-input"}, "多方并发退出"),
        "collab session": ({"--actor-name", "--actor-color", "--actor-avatar-url", "--poll-ms",
                            "--timeout-ms"}, "Windows 会话及长连接重连"),
    },
}
AUTOMATION = {"help", "version", "native help", "collab help"}


def function(text, name):
    match = re.search(r"(?ms)^[^\n]*\bfn " + re.escape(name) + r"\s*\(.*?^\}", text)
    if not match:
        raise ValueError(f"cannot locate Rust function {name}")
    return match.group()


def line(text, offset):
    return text.count("\n", 0, offset) + 1


def native_groups(text, unknown):
    # Match arms can share aliases and multiple AllowedOptions booleans.
    groups = defaultdict(set)
    arms = re.compile(r'(?m)^\s*("--[\w-]+"(?:\s*\|\s*"--[\w-]+")*)\s+if\s+'
                      r'(allowed\.\w+(?:\s*\|\|\s*allowed\.\w+)*)\s*=>')
    for arm in arms.finditer(text):
        for key in re.findall(r"allowed\.(\w+)", arm[2]):
            groups[key].update(FLAG.findall(arm[1]))
    for flag in sorted(set(FLAG.findall(text)) - {"--json"} - set().union(*groups.values())):
        unknown.append(dict(reason="unresolved-option-guard", option=flag))
    result = {}
    for name, body in re.findall(r"pub const (\w+): Self = Self \{(.*?)\};", text, re.S):
        fields = re.findall(r"(\w+): true", body)
        for field in set(fields) - groups.keys():
            unknown.append(dict(reason="unresolved-option-field", field=field, group=name))
        result[name] = {"--json"}.union(*(groups[k] for k in fields))
        base = re.search(r"\.\.Self::(\w+)", body)
        if base:
            result[name].update(result[base[1]])
    if not groups or not result:
        raise ValueError("missing native argument tables")
    return result


def switches(text):
    """Find option arms which consume only the current argv token."""
    arms = re.finditer(r'(?m)^\s*"(--[\w-]+)"(?:\s+if\s+allowed\.\w+)?\s*=>', text)
    flags = set()
    for arm in arms:
        advance = re.search(r'index \+= ([12])', text[arm.end():])
        if advance and advance[1] == "1":
            flags.add(arm[1])
    return flags


def dispatchers(sources, unknown):
    groups = native_groups(sources["office_native_cli/arguments"], unknown)
    commands = {}
    prefixes = {"root": ("",), "native": ("",)}
    for family, module in SOURCES.items():
        source = sources[module]
        body = function(source, "run")
        offset = source.index(body)
        for token in re.finditer(r"(?m)^ +(?:None \| )?(?:Some\()?((?:\"[-\w]+\"(?: \| )?)+)\)? => (.*)"
                                 r'|^ +if matches!\(.*Some\("([-\w]+)"\)\) \{\s*return ([\w:]+)\(', body):
            names = re.findall(r'"([-\w]+)"', token[1]) if token[1] else [token[3]]
            target = token[2] or token[4]
            name = "version" if "version" in names else names[0]
            if family == "root" and name in ("native", "collab", "skills"):
                prefixes[name] = (*prefixes.get(name, ()), *names)
                continue
            command = (f"{family} {name}" if family in ("collab", "skills")
                       or family == "native" and name == "help" else name)
            aliases = [f"{p} {n}".strip() for p in prefixes[family] for n in names
                       if not (family == "native" and not p and name == "help")]
            if command == "skills list":
                aliases.append("skills")
            if command in ("collab help", "native help"):
                aliases.extend(p for p in prefixes[family] if p)
            parser = module
            options = {"--json"} if command != "mcp" else set()
            standalone = {"--json"}
            separator = False
            if name not in ("help", "version", "mcp"):
                handler = target.split("(")[0].split("::")
                if len(handler) > 1:
                    parser = module + "/" + handler[0]
                impl = sources[parser]
                handler_body = function(impl, handler[-1])
                group = re.search(r"AllowedOptions::(\w+)", handler_body)
                whitelist = re.search(r"reject_unknown\(&\[(.*?)\]\)", handler_body, re.S)
                if group:
                    options.update(groups[group[1]])
                    standalone.update(switches(sources["office_native_cli/arguments"]))
                    separator = True
                elif whitelist:
                    separator = True
                    options.update("--" + f for f in re.findall(r'"([a-z0-9-]+)"', whitelist[1]))
                    if command == "collab create" and "does not accept --input" in handler_body:
                        options.discard("--input")
                elif family == "skills":
                    options.update(FLAG.findall(handler_body))
                    standalone.update(options)
                elif parser != module:
                    flags = re.findall(r'(?m)^\s*"(--[\w-]+)"\s*=>', impl)
                    if not flags:
                        unknown.append(dict(command=command, reason="missing-parser"))
                    options.update(flags)
                    standalone.update(switches(impl))
                    separator = '"--" =>' in impl
                else:
                    unknown.append(dict(command=command, reason="missing-parser"))
            if command in commands:
                raise ValueError(f"duplicate command {command}")
            group_name = "help" if family != "root" and name == "help" else family
            commands[command] = dict(family=group_name, aliases=sorted(set(aliases) - {command}),
                                     dispatcher=f"src/{module}.rs:{line(source, offset + token.start())}",
                                     parser=f"src/{parser}.rs", options=sorted(options), usage=[],
                                     switches=sorted(options & standalone), acceptsEndOfOptions=separator,
                                     testFiles=[], testOptions=[])
        # Capture positional arguments and documented constraints independently
        # of parsing, including grouped commands like insert-rows|delete-rows.
        for usage in re.findall(r'"  aster-office ([^"\\]+)', source):
            if family == "root":
                continue
            parts = usage.split()
            prefix = "" if family == "native" else parts.pop(0) + " "
            for name in parts[0].split("|"):
                command = prefix + name
                if command not in commands:
                    unknown.append(dict(reason="usage-without-dispatch", command=command))
                else:
                    commands[command]["usage"].append(" ".join(parts[1:]))
    return commands


# Literal arrays passed to test helpers, Command.args, or assigned to a local.
# Skip strings, Rust raw strings and comments when finding the closing bracket,
# since document selectors often contain brackets.
ARRAY = re.compile(r'(?:&|\.args\(|\bargs\(|vec!|=\s*)\[\s*"([-\w]+)"')
TOKEN = re.compile(r'r(#+)".*?"\1|"(?:\\.|[^"\\])*"|//[^\n]*|/\*.*?\*/|[\[\]]', re.S)
FUNCTION = re.compile(r"(?m)^(?:async )?fn (\w+)")
TEST = re.compile(r"(?m)^#\[(?:tokio::)?test[^\]]*\]\s*(?:async )?fn (\w+)")


def argument_tables(text):
    """Resolve the Rust suite's literal argv builders without interpreting Rust.

    Only associate an expansion with the exact array receiving the arguments.
    Keep repeated options and table order, including negative test cases.
    """
    expanded, resolved = {}, set()
    vector = re.compile(
        r'for args in \[\s*((?:vec!\[\s*(?:"[^"\n]*"\s*,?\s*)+\],?\s*)+)'
        r'\]\s*\{\s*let mut (\w+)\s*=\s*(vec!\[[^;]*\]);\s*'
        r'(\2\.extend\(args\));\s*\2\.push\("--json"\);\s*'
        r'(?:let \w+ = )?(?:run|execute)\([^;]*?&\2\);')
    for block in vector.finditer(text):
        rows = [re.findall(r'"([^"\n]*)"', v) for v in re.findall(r'vec!\[(.*?)\]', block[1], re.S)]
        if not rows or not all(args and args[0].startswith("--") for args in rows):
            continue
        expanded[block.start(3)] = dict(builder="vec-extend", variants=[[*args, "--json"] for args in rows])
        resolved.add(block.start(4))
    tuples = re.compile(
        r'for \(\w+,\s*option,\s*\w+\) in \[\s*'
        r'((?:\("[^"]+",\s*"--[\w-]+",\s*"[^"]+"\),?\s*)+)'
        r'\]\s*\{\s*run\(\s*&\w+,\s*(&\[\s*"set",[^;]*?,\s*option,\s*value,\s*"--json",?\s*\])')
    for block in tuples.finditer(text):
        values = re.findall(r'\("[^"]+",\s*"(--[\w-]+)",', block[1])
        expanded[block.start(2)] = dict(builder="tuple-option", variants=[[v] for v in values])
    helper = re.search(r'(?m)^fn set\([^\n]*,\s*option:\s*&str,\s*value:\s*&str\)\s*\{\s*'
                       r'run\(\s*\w+,\s*(&\[\s*"set",[^;]*?,\s*option,\s*value,\s*"--json",?\s*\])', text)
    if helper:
        calls = re.findall(r'(?m)^\s*set\(&\w+,\s*&\w+,\s*[^,\n]+,\s*"(--[\w-]+)",\s*[^;\n]+\);', text)
        if calls:
            expanded[helper.start(1)] = dict(builder="helper-option", variants=[[v] for v in calls])
    return expanded, resolved


def test_index(path, commands, aliases, unknown):
    text = path.read_text("utf-8")
    tables, resolved = argument_tables(text)
    calls = []
    seen = set()
    for start in ARRAY.finditer(text):
        head = start[1]
        if head not in aliases and head not in ("native", "collab", "collaboration", "skills"):
            if not head.startswith("--") and re.search(r"(?:run|execute|run_failure|\.args)\([^)]*$",
                                                       text[max(0, start.start()-100):start.start()+6]):
                unknown.append(dict(file=path.name, line=line(text, start.start()), reason="unknown-command", token=head))
            continue
        depth, values = 1, []
        for item in TOKEN.finditer(text, start.start(1)-1):
            if item.group() == "[":
                depth += 1
            elif item.group() == "]":
                depth -= 1
                if not depth:
                    break
            elif depth == 1 and item.group().startswith('"'):
                values.append(item.group()[1:-1])
        loc = line(text, start.start())
        prefix = head in ("native", "collab", "collaboration", "skills")
        spelling = " ".join(values[:2]) if prefix and len(values) > 1 else head
        if depth or spelling not in aliases:
            unknown.append(dict(file=path.name, line=loc, reason="unresolved-argv", token=spelling))
            continue
        command = aliases[spelling]
        expansion = tables.get(start.start())
        if expansion:
            values.extend(v for args in expansion["variants"] for v in args)
        options = sorted({s for s in values if re.fullmatch(r"--[\w-]+", s)})
        seen.update(options)
        enclosing = FUNCTION.findall(text, 0, start.start())
        calls.append(dict(command=command, line=loc, function=enclosing[-1] if enclosing else None,
                          spelling=spelling, options=options))
        if expansion:
            calls[-1]["expanded"] = expansion
        row = commands[command]
        if path.name not in row["testFiles"]:
            row["testFiles"].append(path.name)
        row["testOptions"] = sorted(set(row["testOptions"]).union(options))
    unmapped = sorted(set(FLAG.findall(text)) - seen)
    if unmapped:
        unknown.append(dict(file=path.name, reason="options-outside-literal-argv", options=unmapped))
    for m in re.finditer(r"\b\w+\.extend\(args\)", text):
        if m.start() not in resolved:
            unknown.append(dict(file=path.name, reason="dynamic-argv", line=line(text, m.start())))
    tests = TEST.findall(text)
    if not tests:
        unknown.append(dict(file=path.name, reason="no-recognized-tests"))
    tools = sorted(set(re.findall(r'"(office_[a-z0-9_]+)"', text))) if any(c["command"] == "mcp" for c in calls) else []
    return dict(sha256=sha256(path.read_bytes()).hexdigest(), tests=tests, calls=calls, mcpToolLiterals=tools)


def registered(coverage, key, test):
    binding = coverage["bindings"].get(key, {})
    if binding.get("test") == test and binding.get("assertions"):
        return "binding"
    for pattern in coverage["partial_tests"].get(test, []):
        if pattern == key or (pattern.endswith("*") and key.startswith(pattern[:-1])):
            return "partial"
    return None


def literal_assignment(file, name):
    tree = ast.parse((ROOT / file).read_text("utf-8"))
    return next(ast.literal_eval(a.value) for a in tree.body if isinstance(a, ast.Assign)
                and isinstance(a.targets[0], ast.Name) and a.targets[0].id == name)


def attach_samples(commands, coverage):
    """Index independently checked examples even after promotion to a binding.

    A registered test can supply only its reviewed command/flag pairs. Mapping
    a command to a new test never automatically covers all of its options.
    """
    sample_file = "scripts/enterprise_cli.py"
    gaps = literal_assignment(sample_file, "GAPS")
    native = literal_assignment(NATIVE_TEST, "SAMPLE_OPTIONS")
    values_file = "tests/test_aster_cli_values.py"
    values = literal_assignment(values_file, "SAMPLE_OPTIONS")
    catalogs = [
        (values_file, {cmd: (flags, "复杂工作表关系、命名范围和完整错误契约") for cmd, flags in values.items()}),
        (sample_file, {cmd: (flags, gaps["cli." + cmd]) for cmd, flags in SAMPLES.items()}),
        (SHEET_TEST, SHEET_SAMPLES),
        (NATIVE_TEST, {cmd: (flags, "空副本以外的同步、权限、重试及完整响应字段" if cmd.startswith("collab ")
                            else "复杂文档、失败分支及完整响应字段") for cmd, flags in native.items()}),
    ]
    # The add command must reject this update-only flag without any writes.
    catalogs.append((NATIVE_TEST, {"add": ({"--clear-filters"}, "仅覆盖 add 拒绝清空筛选的分支")}))
    catalogs.extend(PAIRED_SAMPLES.items())
    for file, catalog in catalogs:
        source = (ROOT / file).read_text("utf-8")
        literals = set(FLAG.findall(source))
        if file == "scripts/test_aster_replica.py" and "from test_aster_cell_styles import invoke" in source:
            # The common JSON launcher supplies only the envelope flag here.
            helper = (ROOT / "scripts/test_aster_cell_styles.py").read_text("utf-8")
            literals.update({"--json"} & set(FLAG.findall(helper)))
        for name, (flags, remaining) in catalog.items():
            key = "wps.collaboration" if name.startswith("collab ") else "cli." + name
            if name in AUTOMATION or name.startswith("skills "):
                key = "wps.automation"
            assignment = registered(coverage, key, file)
            if not assignment:
                continue
            row = commands[name]
            reviewed = {"--json", *flags}
            if not reviewed <= set(row["options"]) or not reviewed <= literals:
                raise ValueError(f"missing reviewed option in {file} for {name}")
            row.setdefault("sampleFile", file)
            row.setdefault("sampleSources", []).append(dict(file=file, assignment=assignment, key=key,
                                                           options=sorted(reviewed), remaining=remaining))
            row["remainingScenarios"] = "、".join(s["remaining"] for s in row["sampleSources"])


def inventory(cli_root=CLI):
    """Read source only. Use an alternate Rust crate directory in regression tests."""
    root = Path(cli_root)
    paths = sorted((root / "src").rglob("*.rs"))
    sources = {p.relative_to(root / "src").with_suffix("").as_posix(): p.read_text("utf-8") for p in paths}
    unknown = []
    commands = dispatchers(sources, unknown)
    aliases = {}
    for name, row in commands.items():
        for key in [name, *row["aliases"]]:
            if key in aliases:
                raise ValueError(f"ambiguous command spelling {key}")
            aliases[key] = name
    files = {path.name: test_index(path, commands, aliases, unknown)
             for path in sorted((root / "tests").glob("*.rs"))}
    if not files:
        raise ValueError("no Rust CLI integration suites found")
    coverage = json.loads((ROOT / "verification/ga/coverage.json").read_text("utf-8"))
    attach_samples(commands, coverage)
    catalog = (ROOT / "packages/koffice_cli/catalog.k").read_text("utf-8")
    declarations = re.findall(r'option\(app,(\w+),"(--[\w-]+)","[^"]*"([^)]*)\)', catalog)
    if len(declarations) != catalog.count("option(app,"):
        raise ValueError("unrecognized kcli option declaration")
    # Inventory the shared spelling table. Scope arity when a spelling has multiple kinds.
    owners = dict(re.findall(r'let (\w+) = command\(app,effects,"([\w-]+)"', catalog))
    kinds = {}
    for owner, spelling, args in declarations:
        kinds.setdefault(spelling, {})[owner] = "kcli::KIND_SWITCH" in args
    for spelling, alias in re.findall(r'if name == "(--[\w-]+)" \{ f.alias.append\("([\w-]+)"\);', catalog):
        kinds["--" + alias] = kinds[spelling]
    k_flags = set(kinds)
    for name, row in commands.items():
        scoped_switches = {flag for flag, scopes in kinds.items()
                           if all(scopes.values()) or any(switch and owners.get(owner) == name
                                                         for owner, switch in scopes.items())}
        options = set(row["options"])
        samples = {opt for src in row.get("sampleSources", []) for opt in src["options"]}
        row.update(status="partial" if samples else "unverified", independentSamples=sorted(samples),
                   optionsWithoutIndependentOracle=sorted(options - samples),
                   optionsAbsentFromKArgumentTable=sorted(options - k_flags),
                   optionArityConflicts=sorted((scoped_switches ^ set(row["switches"])) & k_flags & options),
                   optionsWithoutLiteralRustTest=sorted(options - set(row["testOptions"])),
                   testOptionsOutsideParser=sorted(set(row["testOptions"]) - options))
    rows = commands.values()
    summary = dict(commands=len(commands), nativeCommands=sum(r["family"] == "native" for r in rows),
                   collaborationCommands=sum(r["family"] == "collab" for r in rows),
                   skillsCommands=sum(r["family"] == "skills" for r in rows),
                   commandOptions=sum(len(r["options"]) for r in rows),
                   optionsWithoutIndependentOracle=sum(len(r["optionsWithoutIndependentOracle"]) for r in rows),
                   commandsWithoutIndependentOracle=sum(not r["independentSamples"] for r in rows),
                   optionsAbsentFromKArgumentTable=sum(len(r["optionsAbsentFromKArgumentTable"]) for r in rows),
                   optionArityConflicts=sum(len(r["optionArityConflicts"]) for r in rows),
                   testFiles=len(files), rustTests=sum(len(f["tests"]) for f in files.values()),
                   expandedTables=sum("expanded" in c for f in files.values() for c in f["calls"]),
                   literalCalls=sum(len(f["calls"]) for f in files.values()), unknown=len(unknown))
    return dict(schemaVersion=1, mode="static-inventory", summary=summary, commands=commands, testFiles=files,
                sourceSha256={f"src/{k}.rs": sha256(v.encode()).hexdigest() for k, v in sources.items()},
                unknown=unknown)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--summary", action="store_true", help="print counts only")
    args = parser.parse_args()
    report = inventory()
    print(json.dumps(report["summary"] if args.summary else report, ensure_ascii=False, sort_keys=True, indent=2))
