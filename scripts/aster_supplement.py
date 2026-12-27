"""Reviewable office behavior inventory outside the original 278 ACL scenarios.

Inspect pinned Git objects only. Never execute upstream tests. A catalog entry
identifies an independent expectation to bind, not an observed outcome.
"""
import argparse
from collections import Counter, defaultdict
from hashlib import sha256
from itertools import product
import json
from pathlib import Path
import re
import subprocess

from aster_catalog import canonical, unique

ROOT = Path(__file__).resolve().parents[1]
CATALOG = Path("verification/baseline/supplement.json")
DIGEST = "82375990e22e2f12518c08f5280f8d7e18f5f339ff28a1f752d4cec1ffd8e502"
WORKBENCH = "tests/e2e/workbench-office/"
TS = re.compile(r"^\s*(?:it|test)(?:\.each(?:<.+>)?)?\(")
RUST = re.compile(r"^\s*#\[(?:tokio::)?test\]\s*$")
ACL = re.compile(r'^\s*scenario "[^"]+" \{')
EXTRA_ACL = {
    WORKBENCH + "workbench-office-ui.acl",
    "tests/e2e/knowledge/markdown-native.acl",
    "tests/e2e/document-tools/review.acl",
    "tests/e2e/contract-review/no-window.acl",
}
# All parameterized declarations at this revision, including nested loops.
# Each index addresses the corresponding array element in source order.
# Office 220 combines 2 states of existing revisions with 8 tracking values.
DIMENSIONS = {
    "agent-locales.22": (8,), "document-revision-tracking.220": (2, 8),
    "document-revision-tracking.226": (2,), "office-dialog-ui.50": (3,),
    "officeCellRendering.19": (9,), "PdfFilePreview.605": (2,),
    "formula.evaluator.339": (6,), "parser.numberFormat.72": (5,),
    "parser.parseWorkbook.684": (2,), "preview.30": (2,),
    "MessageOfficeArtifact.51": (8,), "MessageOfficeArtifact.64": (8,),
    "ReviewOfficeDocument.154": (2,), "ReviewOfficeDocument.179": (3,),
    "ReviewOfficeDocument.319": (2,), "OfficeDocumentSurface.173": (2,),
    "OfficeDocumentSurface.215": (2,), "WorkspaceCodeEditor.21": (2,),
    "WorkspaceFileFrame.397": (4,), "WorkspaceFileFrame.482": (3,),
    "WorkspaceFileFrame.509": (3,), "documentPreview.69": (59,),
    "fileEditorImportGraph.28": (5,), "capability-install.251": (3,),
    "composer-options-motion.6": (2,), "home-search-motion.6": (2,),
    "markdown-syntax.34": (2,), "page-transitions.6": (3,),
    "paperloom.544": (2,), "paperloom.674": (2,), "paperloom.752": (2,),
    "paperloom.788": (2,), "paperloom.819": (2,), "paperloom.907": (2,),
    "plugin-cards.12": (2,), "popup-motion.27": (7,), "presentation-form.9": (2,),
    "settings-downloads.138": (2,), "settings-downloads.161": (2,),
    "settings-downloads.210": (2,), "sidebar-menu-motion.45": (2,),
    "sidebar-menu-motion.93": (2,), "task-rename.55": (2, 2),
    "workspace-files-picker-motion.12": (2,), "workspace-motion.69": (3,),
    "officeBatch.44": (3,),
}

# Requirements and validation instructions, never a substitute for individual
# independent expected values in the signed coverage registry.
PROFILES = {
    "selection": ("wps.writer-structure", "native-selection", "按字素核对范围、替换文本、换行和继承格式，撤销后内容与原文一致"),
    "revision": ("wps.writer-review", "docx-reopen", "逐项核对修订开关、作者、原标记和批注锚点，拒绝操作不得改变原件"),
    "layout": ("wps.writer-publish", "page-geometry", "按参考版面核对分页、边距、字形可见性、表格边界和缩放后的命中"),
    "writing": ("wps.writer-publish", "template-reopen", "独立核对文种、开关、占位符、段落顺序和生成副本，取消后无副作用"),
    "grid": ("wps.calc-grid", "grid-readback", "核对行列、活动单元格、合并范围、显示值和保护状态，保存后独立读取工作表"),
    "formula": ("wps.calc-analysis", "independent-calc", "独立计算引用、数值、错误和格式，核对依赖变化及缓存，保留手动计算模式"),
    "chart": ("wps.calc-analysis", "chart-readback", "从原始表格与图表部件计算系列和引用，核对图例、轴和边界"),
    "sort": ("wps.calc-analysis", "sort-readback", "核对自定义顺序、选择项、表头、行关联和无效输入后的原数据"),
    "slides": ("wps.slides-author", "pptx-reopen", "按关系和对象标识核对页序、形状、备注、格式和未涉及部件"),
    "show": ("wps.slides-present", "native-playback", "核对只读状态、播放入口、页码边界、预览内容及输入焦点"),
    "pdf": ("wps.pdf-edit", "pdf-readback", "用独立阅读器核对页码、文本、证据区域、坐标与批注，检查失效来源拒绝"),
    "conversion": ("wps.pdf-tools", "conversion-reopen", "核对转换页序、几何参数、内容、取消和失败分支，原件保持不变"),
    "markdown": ("wps.markdown", "markdown-readback", "比对 UTF-8 原文、选区和历史，核对跨模式保存与失效范围拒绝"),
    "desktop": ("wps.desktop", "native-workspace", "核对当前文档、标签、焦点、重开内容和失败恢复，其他文件保持不变"),
    "controls": ("wps.platform", "native-input", "核对真实控件布局、可见性、键盘和指针焦点、组合输入与辅助功能事件"),
    "embed": ("sdk.embedded", "external-host", "独立宿主核对可写范围、受控内容、快捷键路由、回调顺序与文档版本"),
    "storage": ("sdk.storage", "host-writeback", "核对文件身份、读写版本和保存回执，过期或写入失败不得清除草稿"),
    "format": ("wps.preservation", "package-readback", "独立核对结构、关系、保留部件与原格式重开，危险输入和有损写回须拒绝"),
    "automation": ("wps.automation", "cli-mcp", "比对独立预期的参数、错误、结果和文件副作用，拒绝操作不得部分提交"),
    "proposal": ("sdk.ai", "review-replay", "按授权范围和基线核对建议差异与审批，冲突或不完整批次不得修改文档"),
    "sync": ("wps.collaboration", "multi-client", "核对参与者、变更范围、并发收敛、拒绝原因和重启后的原始回执"),
}
EXCLUSIONS = {
    "shell": "Studio 专属导航、设置、安装、任务或界面动画，未规定独立办公行为",
    "chat": "仅检查聊天、会话发送、消息展示或代理交互",
    "other": "通用代码、媒体或非办公文件的预览和工作区行为",
    "implementation": "仅约束原语言类型、宿主构建依赖、外部加载器或渲染库内部调用",
}

OFFICE = {
    "proposal": "agent-locales agent-proposal-boundary agent-review presentation-agent-edit spreadsheet-agent-edit",
    "controls": "context-menu-scroll dialog-ui office-controls-style office-dialog-ui office-select-ui popover-presence",
    "revision": "document-proofing-ui document-revision-tracking",
    "selection": "document-selection-replace",
    "format": "document-semantic-html windowed-docx-patch",
    "layout": "document-zoom",
    "markdown": "markdown-history markdown-lifecycle markdown-selection-menu",
    "slides": "presentation-history presentation-roundtrip presentation-text-patch",
    "show": "presentation-inline-preview presentation-preview",
    "sort": "sort-custom-list-ui",
    "grid": "spreadsheet-announcement spreadsheet-name-box-sync spreadsheet-numeric-import spreadsheet-protection",
}
# A mixed host case contributes only its independently reproducible document
# behavior. Chat traffic, task creation and the window chrome stay out of scope.
WORK = {
    "shell": ("capability-install composer-options-motion first-run-components-motion first-run-sequence "
              "home-draft-lifecycle home-model-picker home-search-motion lane-b navigation-performance "
              "page-transitions permission-mode plugin-cards popup-motion project-picker settings-downloads "
              "settings-navigation shell-panel-toggle sidebar-menu-motion task-rename workbench-ui "
              "workspace-project-chain workspace-terminal wiki-search-presentation"),
    "chat": "conversation live-token-stats model-recovery notifications",
    "revision": "contract-review-composer review-proof-display",
    "embed": "document-message-content message-flow-performance office-message-inline",
    "desktop": "html-workspace open-target-menu workspace-files-picker-motion workspace-motion",
    "markdown": "markdown-syntax",
    "pdf": "paperloom",
    "slides": "presentation-form",
    "writing": "writing-collab writing-matrix writing",
}
MIXED = {
    "contract-review-composer": {60: "chat", 120: "desktop"},
    "document-message-content": {116: "revision", 241: "format", 521: "chat", 600: "chat", 646: "chat"},
    "office-message-inline": {195: "layout", 236: "layout", 538: "other", 628: "desktop"},
    "paperloom": {385: "shell", 661: "chat", 674: "chat", 706: "chat", 724: "chat", 752: "chat",
                  946: "conversion", 1040: "storage", 1063: "storage", 1084: "storage", 1159: "storage",
                  1171: "storage", 1407: "conversion", 1446: "conversion"},
    "writing": {36: "shell", 321: "shell", 350: "selection"},
    "workbench-office-ui": {177: "shell", 215: "revision"},
    "document-tools": {345: "layout"},
    "officeDelivery": {39: "chat", 48: "chat"},
}
STUDIO = {
    "implementation": "pdfjsResourceFactories chart.echartsChartRenderer fileEditorImportGraph",
    "shell": ("OfficeAppletFields.day OfficeAppletFields.menu PersonalLibraryPage PersonalLibraryTaskDialog "
              "personalLibrary"),
    "other": "WorkspaceCodeEditor",
    "controls": "officeShortcutLocale",
    "format": "officeZipPreflight OfficeImportCompatibility documentPreview blankOfficeFile officeFormatBadge",
    "markdown": "MarkdownFilePreview.links MarkdownFilePreview",
    "pdf": "PdfFilePreview PdfFileRangeTransport.integration PdfFileRangeTransport pdfSelectionAnchor PaperloomPdf",
    "show": "PowerPointFilePreview",
    "slides": "pptxSelectionAnchor",
    "chart": "chart.buildChartOption chart.chartXmlParser.edgeCases chart.chartXmlParser parser.chartRangeGuard",
    "grid": ("officeCellRendering SpreadsheetFilePreview grid.layout grid.render parser.axisOffset "
             "parser.floatingObjectCap parser.numberFormat parser.parseWorkbook parser.themeResolver useXlsxWorkbook"),
    "formula": "formula.evaluator parser.formulaDate",
    "layout": "WordFilePreview",
    "selection": "docxSelectionAnchor",
    "writing": "officialWriting officialWritingPreviewSync officialWritingTyping officialWritingWorkspaceFile",
    "revision": "ReviewOfficeDocument",
    "proposal": "officialWritingTurns OfficeAgentContext officeBatch officeProposalMessage officeContext",
    "embed": "MessageOfficeArtifact OfficeDocumentSurface WorkspaceFileFrame",
    "storage": ("artifactWriter DocumentOpenView FileEditorWindow PersonalLibraryEditing fileOpenBudget "
                "localDocumentErrors officeDelivery"),
    "desktop": ("DocumentsPage DriveListActions documentLibrary officeCreateName sourceSelection KnowledgeOfficeReveal"),
    "conversion": ("pdfToolHandoff pdfToolsJob pdfToolsOfficeHost pdfToolsOfficeWriters pdfToolsPdfium pdfToolsRun "
                   "OutputActions application filterEditor geometryEditor imageAssembly officeExport officeProcess "
                   "officeSvg pdfExport preview rasterFilter rasterGeometry sourceFiles task toolEngine"),
}
MIXED.update({
    "documentPreview": {80: "other", 95: "other"},
    "DocumentOpenView": {473: "other", 626: "markdown"},
    "WorkspaceFileFrame": {358: "storage", 368: "storage", 379: "markdown", 455: "storage", 473: "storage",
                           482: "other", 499: "other"},
    "PersonalLibraryPage": {472: "desktop", 515: "controls"},
})


def classify(table, name):
    matches = [k for k, names in table.items() if name in names.split()]
    if len(matches) != 1:
        raise ValueError(f"need a reviewed classification for {name}")
    return matches[0]


def rust_profile(path):
    if "collaboration" in path:
        return "sync"
    if "/cli/" in path:
        return "automation"
    if "pdf" in path:
        return "pdf"
    if "layout" in path or "render" in path:
        return "layout"
    if "formula" in path or "conditional_formatting" in path or "data_validation" in path or "named_range" in path:
        return "formula"
    if "spreadsheet_sort" in path:
        return "sort"
    if "spreadsheet" in path or "cell_" in path:
        return "grid"
    if "presentation" in path:
        return "slides"
    if "comment" in path:
        return "revision"
    if "template_merge" in path:
        return "writing"
    if "text_replace" in path:
        return "selection"
    return "format"


def select(repo, path):
    if repo == "." and path.startswith("crates/office/crates/") and path.endswith(".rs"):
        return "rust", rust_profile(path)
    if path in EXTRA_ACL and repo == "apps/studio":
        key = path.split("/")[2]
        return "acl", {"document-tools": "conversion", "contract-review": "shell",
                       "knowledge": "markdown", "workbench-office": "writing"}[key]
    if not re.search(r"\.(test|spec)\.[tj]sx?$", path) or path.startswith("artifacts/"):
        return None
    name = path.rsplit("/", 1)[-1].rsplit(".", 2)[0]
    if repo == ".":
        if path.startswith("packages/office/tests/"):
            return "office", classify(OFFICE, name)
        return None
    if repo == "apps/studio" and path.startswith(WORKBENCH):
        return "workbench", classify(WORK, name)
    if re.search(r"office|docx|pdf|xlsx|pptx|word-|spreadsheet|writing|FilePreview/plugins/(word|powerpoint|markdown)"
                 r"|/pages/documents/|documentTools/", path, re.I):
        return repo.split("/")[1], classify(STUDIO, name)
    return None


def declarations(suite, path, profile, text):
    name = path.rsplit("/", 1)[-1].rsplit(".", 2)[0]
    if suite == "acl" and name == "review":
        name = "document-tools"
    pattern = {"rust": RUST, "acl": ACL}.get(suite, TS)
    lines = text.splitlines()
    for line, raw in enumerate(lines, 1):
        if not pattern.match(raw):
            continue
        if pattern == RUST:
            fn = re.match(r"\s*(?:async )?fn (\w+)\(", lines[line])
            if not fn:
                raise ValueError(f"unreviewed Rust test {path}:{line}")
            if fn[1].endswith("send_and_sync") or fn[1].startswith((
                "provider_uses_native_officecli", "pdfium_segment_ranges_", "pdfium_load_failures_"
            )):
                yield line, (), "implementation"
                continue
        dims = DIMENSIONS.get(f"{name}.{line}", ())
        if pattern == TS and (".each" in raw or "`" in raw) and not dims:
            raise ValueError(f"unreviewed dynamic case {path}:{line}")
        for variant in product(*(range(1, count + 1) for count in dims)):
            decision = MIXED.get(name, {}).get(line, profile)
            if name == "documentPreview" and line == 69 and variant[0] > 17 and variant[0] not in (30, 32, 33):
                decision = "other"
            yield line, variant, decision


def git(repo, *args, stdin=None):
    return subprocess.check_output(["git", "--no-optional-locks", "-C", str(repo), *args], input=stdin, timeout=60)


def sources(root, repo, revision):
    base = root / repo
    if git(base, "rev-parse", "HEAD").strip().decode() != revision:
        raise ValueError(f"wrong reference revision in {repo}")
    selected = {}
    for entry in git(base, "ls-tree", "-zr", revision).split(b"\0"):
        if not entry:
            continue
        header, name = entry.split(b"\t", 1)
        path = name.decode()
        group = select(repo, path)
        if group:
            mode, kind, oid = header.split()
            if kind != b"blob" or mode == b"120000":
                raise ValueError(f"invalid source {path}")
            selected[path] = (*group, oid)
    # One process per repository, no checkout and no execution of Aster code.
    stream = git(base, "cat-file", "--batch", stdin=b"".join(x[2] + b"\n" for x in selected.values()))
    cursor = 0
    for name, (suite, profile, oid) in selected.items():
        end = stream.index(b"\n", cursor)
        actual, kind, size = stream[cursor:end].split()
        cursor = end + int(size) + 2
        if actual != oid or kind != b"blob" or cursor > len(stream):
            raise ValueError(f"incomplete source {name}")
        yield suite, (Path(repo) / name).as_posix(), profile, stream[end + 1:cursor - 1]
    if cursor != len(stream):
        raise ValueError("unexpected trailing reference data")


def generate():
    from toolchain import ASTER_ROOT
    office = json.loads((ROOT / "verification/baseline/office.json").read_bytes(), object_pairs_hook=unique)
    revisions = {".": office["revision"], **{p: office["trees"][p] for p in ("apps/studio", "apps/desktop", "apps/work")}}
    profiles = {name: dict(requirement=req, method=method, oracle=oracle)
                for name, (req, method, oracle) in PROFILES.items()}
    files, cases, excluded, duplicate = {}, {}, {}, {}
    for repo, revision in revisions.items():
        for suite, path, profile, raw in sources(ASTER_ROOT, repo, revision):
            found = list(declarations(suite, path, profile, raw.decode()))
            if not found:
                if suite == "rust":
                    continue
                raise ValueError(f"no tests in {path}")
            digest = sha256(raw).hexdigest()
            info = dict(suite=suite, sha256=digest)
            files[path] = info
            if suite in ("desktop", "work"):
                # Keep both provenance records for byte-identical submodule copies.
                if digest in duplicate:
                    info["same_as"] = duplicate[digest]
                    continue
                duplicate[digest] = path
            stem = Path(path).name.rsplit(".", 2)[0]
            if suite == "rust":
                stem = path.removeprefix("crates/office/crates/").removesuffix(".rs").replace("/", ".")
            for line, variant, decision in found:
                key = ".".join(map(str, (suite, stem, line, *variant)))
                if key in cases or key in excluded:
                    raise ValueError(f"duplicate ID {key}")
                row = dict(source=path, line=line)
                if variant:
                    row["variant"] = list(variant)
                if decision in EXCLUSIONS:
                    excluded[key] = dict(row, reason=decision)
                else:
                    cases[key] = dict(row, profile=decision, requirement=profiles[decision]["requirement"])
    data = dict(revisions=revisions, files=files, profiles=profiles, reasons=EXCLUSIONS, cases=cases, excluded=excluded)
    return data


def required(data):
    result = defaultdict(list)
    for case_id, row in sorted(data["cases"].items()):
        result[row["requirement"]].append(case_id)
    return dict(result)


def summary(data):
    return dict(sha256=canonical(data), files=len(data["files"]),
                aliases=sum("same_as" in row for row in data["files"].values()),
                cases=len(data["cases"]), excluded=len(data["excluded"]),
                parents=len(required(data)), by_suite=dict(Counter(
                    item.split(".", 1)[0] for item in data["cases"])))


def load(root):
    """Verify without a reference checkout, toolchain, or network."""
    path = Path(root).resolve() / CATALOG
    if not path.is_file() or path.resolve() != path:
        raise ValueError(f"missing or linked catalog {CATALOG}")
    data = json.loads(path.read_bytes(), object_pairs_hook=unique)
    if canonical(data) != DIGEST:
        raise ValueError("unreviewed Aster supplement")
    return data


def check_reference():
    reviewed = load(ROOT)
    if reviewed != generate():
        raise ValueError("unreviewed source, case, classification or parameter table")
    return reviewed


def render(data):
    # One line per ID keeps diffs small while keeping the full source path.
    groups = []
    for key, entries in sorted(data.items()):
        lines = [f"    {json.dumps(k)}: " + json.dumps(v, sort_keys=True, ensure_ascii=False)
                 for k, v in sorted(entries.items())]
        groups.append(f'  "{key}": {{\n' + ",\n".join(lines) + "\n  }")
    return "{\n" + ",\n".join(groups) + "\n}\n"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--offline", action="store_true")
    group.add_argument("--generate", action="store_true", help="print candidate IDs for independent review")
    args = parser.parse_args()
    if args.generate:
        print(render(generate()), end="")
    else:
        print(json.dumps(summary(load(ROOT) if args.offline else check_reference()), sort_keys=True))
