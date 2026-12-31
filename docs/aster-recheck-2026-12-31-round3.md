# KOffice 第三轮替代验收

在 macOS arm64 上，对照 Aster Office 0.312.0，复核[上轮](aster-recheck-2026-12-31-round2.md)剩余的 44 项。当前构建通过 25 项，仍有 19 项待验。全量清单中，本机有效记录为 338/357。旧构建的记录未计入。

本轮新增的 [25 项原生窗口检查](../scripts/aster_appkit_contracts.py) 均已通过。其余 19 项包括 3 项操作流程、14 组办公能力和 2 项 SDK 要求。旧版回归清单已在当前源码上复测。

另对 28 个操作流程运行补充脚本，合计核对 130 处，未发现差异。各流程覆盖程度不同，基础控件布局没有可用的脚本断言。补充结果未计入正式通过数。五类文件的协作测试、SDK 构建及 72 项验收规则测试也已通过。

## 可直接使用的变化

- 嵌入式 PDF 视图支持 320 至 4096 像素宽度。窄屏只读视图的前后翻页各自占 36 像素。切换至非 PDF 会话前，须先将宽度恢复到 640 或以上。被拒绝的切换保留原会话和选区。详见 [SDK 使用说明](../sdk/README.md) 和 [回归测试](../scripts/test_sdk_pdf_viewer.py)。
- 空白 Markdown 可视区支持点击定位。输入中文和表情、撤销重做和切换模式后保留原始文本，不额外插入换行。
- 用 `koffice --open review.pdf --pdf-read-only --gui` 查看单个本地 PDF。保留导航和搜索，拒绝保存和编辑。该选项不改变文件权限。
- 用 `--reduce-motion` 关闭弹窗动画。普通模式会读取系统偏好。宿主可以通过 [CLI](cli.md) 状态读取弹窗焦点、动画和只读信息。

## 本轮通过的操作流程

表格列出与基线逐项比较的断言数。测试在本机 AppKit 窗口运行，结合文件重开、渲染像素、SDK 回调和文档结构核对。PDF 加载和拒写场景使用[测试宿主](../scripts/native/pdf_recovery.m)模拟后端错误。减少动画的检查使用应用启动选项，未修改操作系统设置。

Studio 测试使用 [独立 AppKit 测试宿主](../scripts/native/studio.m) 和 [两标签流程](../scripts/aster_studio.py)，检查宿主控件和保存结果。Word 接入 KOffice SDK，表格及演示文稿通过桌面命令回放草稿，再独立读取 OOXML。这些测试不覆盖原版 Studio 整个应用。窄屏 PDF 分别检查桌面搜索、保存冲突、SDK 宿主手动保存与旋转后的自动保存，使用独立渲染的标签逐像素核对。

| 操作流程 | 断言数 |
| --- | ---: |
| `scenario.controls-journeys.prompt-escape-stays-closed` | 4 |
| `scenario.controls-journeys.dialog-motion-lifetime` | 3 |
| `scenario.controls-journeys.localized-dialog-close` | 7 |
| `scenario.controls-journeys.proofing-pointer-close` | 5 |
| `scenario.controls-journeys.proofing-keyboard-without-query` | 4 |
| `scenario.controls-journeys.proofing-custom-draft-and-tab` | 5 |
| `scenario.controls-journeys.narrow-proofing-layout` | 5 |
| `scenario.controls-reduced-motion.dialog-reduced-motion-lifetime` | 5 |
| `scenario.markdown-journeys.visual-to-source-history` | 8 |
| `scenario.markdown-journeys.source-to-visual-history` | 4 |
| `scenario.markdown-journeys.shortcuts-stay-inside-editor` | 3 |
| `scenario.markdown-journeys.unicode-history-and-save` | 7 |
| `scenario.markdown-journeys.table-history-keeps-cell-selection` | 7 |
| `scenario.markdown-journeys.split-task-checkbox-history` | 4 |
| `scenario.pdf-journeys.navigation-save-reopen` | 4 |
| `scenario.pdf-journeys.source-failure-retry` | 3 |
| `scenario.pdf-journeys.read-only-pdf` | 5 |
| `scenario.pdf-journeys.rotation-save-refused-recovery` | 3 |
| `scenario.pdf-journeys.rotation-save-rejection-recovery` | 6 |
| `scenario.pdf-journeys.narrow-search-and-save-failure-feedback` | 7 |
| `scenario.spreadsheet-derived-journeys.recalculated-results-reach-the-existing-change-callback` | 4 |
| `scenario.studio-host.word-tracking-off-and-real-file-reopen` | 5 |
| `scenario.studio-host.word-hidden-tab-and-refused-save-recovery` | 10 |
| `scenario.studio-host.spreadsheet-tab-isolation-history-and-real-file-reopen` | 18 |
| `scenario.studio-host.presentation-native-notes-save-and-reopen` | 10 |

## 待验收项目

以下是尚未核对完的范围。部分已有专项测试，不能据此推断整个功能组通过或缺失。

| 项目 | 尚需完成或验证 |
| --- | --- |
| `scenario.controls-journeys.base-control-layout` | 等待中的按钮与普通按钮等宽等高、文本框和选择器等高、输入框可达性与焦点。 |
| `scenario.controls-journeys.picker-search-and-nested-escape` | 原窗口内嵌套的字体选择器、逐层 Escape 和焦点返回。 |
| `scenario.pdf-journeys.merge-file-upload-and-undo` | 脚本合并后已核对页序、旋转和撤销。还需原生选文件窗口及上传过程。 |
| `wps.writer-structure` | 跨段编辑、样式、富文本剪贴板、表格和图片的完整组合。 |
| `wps.writer-review` | 修订接受或拒绝、查找替换、评论与锚点的联动。 |
| `wps.writer-publish` | 分栏、页眉页脚、脚注、目录引用与打印分页。 |
| `wps.calc-grid` | 跨簿范围编辑、填充、结构调整与冻结。 |
| `wps.calc-analysis` | 公式重算、验证、筛选、条件格式、图表和透视表的组合。 |
| `wps.slides-author` | 对象变换、母版、主题、表图和富文本备注。 |
| `wps.slides-present` | 媒体、切换、计时、演讲者视图与导出。 |
| `wps.pdf-edit` | 复杂字体、文本选择编辑、搜索、批注和表单。 |
| `wps.pdf-tools` | 转换、压缩、OCR、签章、加密文件以及合并拆分的完整组合。 |
| `wps.markdown` | 双向选区、结构编辑、资源、打印导出与协同光标。 |
| `wps.interchange` | 至少 2,000 份不同的授权现场文件、独立重开记录及要求的格式覆盖。参阅[现场验收](onsite-corpus.md)。 |
| `wps.collaboration` | 五类文件的冲突、撤权、远端光标、提及通知与历史对比。 |
| `wps.automation` | 全部参数、错误、副作用、历史兼容与协作语义的一致性。 |
| `wps.platform` | 完整原生界面、输入法、无障碍、GPU、剪贴板与交互恢复。 |
| `sdk.native` | 每个编辑器至少十万步真实窗口 Bombadil 测试和等长回放。Linux 要分别核验 X11 和 Wayland。 |
| `sdk.distribution` | 供应链清单、正式签名、离线安装、升级、回滚和卸载。 |

## 本次解锁后新增的结果

最初 44 项中有 4 项在解锁前已通过。本次新增通过 21 项，全部 25 项在相同的源码和构建上重新验证，共核对 146 个断言。其余 19 项的完整验收仍未通过。下表按任务归纳专项检查，已通过的子项不重复计入总数。

| 范围 | 本机构建已验证的行为 | 查验入口 |
| --- | --- | --- |
| 字体与排版 | 按关键字搜索字体、输入法、键盘和鼠标选择、撤销重做与文件重开。样式往返 25 次，另有 3 个拒绝样本。 | [字体](../scripts/test_word_fonts.py) · [样式](../scripts/test_word_desktop_styles.py) |
| PDF | 24 个提取和拆分用例、19 个合并用例、8 个插页用例。系统文件选择窗口未能自动选中合成文件，因此合并上传仍待验。 | [提取](../scripts/test_pdf_extract.py) · [合并](../scripts/test_pdf_merge.py) · [插页](../scripts/test_pdf_insert.py) |
| 表格 | 名称依赖、手动计算缓存、标签和历史记录、受保护工作表及包结构检查。 | [重算](../scripts/test_sheet_derived.py) · [对齐](../scripts/test_sheet_alignment.py) |
| 演示 | 普通及带样式的备注、双标签隔离、撤销重做和两种阅读器重开，另有 4 个修改拒绝用例。 | [备注](../scripts/test_notes_desktop.py) |
| Markdown | 234 个场景通过脚本回放，并检查了重复保存回调等负例。真实窗口的记录由全量验收单独统计。 | [脚本回放](../scripts/gate_bombadil_markdown.py) |
| 协作和自动化 | 五类文件的 TLS 和权限检查。草稿执行 64 步并等长回放。CLI 和 MCP 对照覆盖 23 个工具。 | [协作](../scripts/gate_collaboration.py) · [草稿](../scripts/gate_bombadil_drafts.py) · [接口对照](../scripts/gate_ab_cli_mcp.py) |
| SDK | 双会话和五格式交替操作各 10,000 步并等长回放。另通过 114 步无窗口测试。均未计入每个编辑器 100,000 步的原生要求。 | [双会话](../scripts/gate_bombadil_sdk.py) · [五格式](../scripts/gate_bombadil_formats.py) |
| 分发 | 对集成包的 467 个文件执行校验，仓库外解压后通过动态库检查、K 和 C 宿主测试、服务器和迁移工具检查。此项仅覆盖本地集成。 | [交付检查](../scripts/sdk_package.py) |

PDF 搜索箭头原先在 2 倍渲染下只检查左上角一个物理像素。更新后的[回归测试](../tests/pdf_search_toolbar_test.k)要求每个指定位置保留实色笔画，并在 2 倍渲染时同时出现过渡像素，继续核对前后跳转、首尾循环和文档未被修改。窄屏 SDK 另测了 319 像素拒绝、320、375、480、481、639 像素下的翻页及 640 像素恢复后跨格式切换。

## 全量复核

本机构建通过 338/357 项，仍缺 19 项有效记录。其中 19 项属于本次清单。上一轮已验收的项目均已在当前源码上通过复验。Markdown 弹窗曾出现预期 7 个事件、收到 132 个，以及预期 8 个、收到 460 个的情况。本次只计入重新运行后与基线一致的结果。

形式化验证通过 119 条 Z3 验证条件和 42 个 TLA+ 模型，共探索 1,743,329 个不同状态。完整执行 209 个 K 测试文件，766 个测试均通过，无跳过。SDK 验收通过 60 个导出接口、K、C 和 macOS 宿主，另完成架构为 arm64 的 macOS 集成包验证。归档内有 467 个文件，SHA-256 为 `aacb05150b8a3dc253af37ff9fc2ab6304e99aff701c19ae355de01abed25b2c`。此包供本地集成，正式发布签发、跨平台升级和回滚仍待验证。

## 证据边界

五类合成文件各 400 份。原样保存并独立重开首次通过 1999/2,000，实际编辑并独立重开首次通过 2000/2,000。此处不计入真实业务样本。本轮 `0073.xlsx` 首次并行保存返回 `file_save_busy`，拒写后核对副本哈希与原件相同，单独复测通过。保留了首次失败记录和独立的复测文件。

此前的 Linux 检查在 Docker 和 Xvfb 中运行，Win32 检查在 Zig 和 Wine 环境中运行。两项均覆盖窗口后端基础行为，完整系统和设备测试仍待执行。正式发布还需 macOS、Windows、Linux 和企业环境各自的签发方。

- 当前源码快照 `9e28cfb8134034ae7035bb877bd26fe0a20f1fd272d85644984392e6b1d3c741`
- 本机构建 `4dbc8030cc1e8a9fdae43502a8d2522a3b923b62127d56649b66a8cf3eb19b86`
- 桌面程序 SHA-256 `cfcbbc883ae0883d90551edc6f6c8ad8d2ac598b231e504cdb2214ff28e3893e`

用 `just gate-aster-functional` 重新核对本机构建。核对器会重新读取绑定的原始记录，缺少记录时返回非零状态。可在 `target/verification/aster/functional.json` 中查看逐项结果。
