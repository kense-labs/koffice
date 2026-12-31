# 2026-12-31 Aster Office 本机复验

macOS arm64，KOffice 0.1.0-preview.6，基线 Aster Office 0.312.0、CLI 0.45.0，提交 `a24ecc6ea`。

本机检查有 300 项取得观察记录，52 项仅有部分测试，5 项已有测试映射但缺少有效通过记录。原 119 项中新增 62 项本机观察记录，包括 29 条 CLI 命令、22 个 MCP 工具、7 项 SDK 要求、大表性能、文件保留和两条 PDF 页面操作。完整功能检查和企业 GA 均未通过。

## 本次验证

编译单测通过 758 项。Z3 回放 119 条证明义务，TLA+ 检查 42 个模型。合成合同和报表完成迁移、协作、重新审批、重启和参考端重开。跨平台和企业验收还缺 1,079 份签发凭据。

参阅[本机复验步骤](aster-local-contracts.md)。本次窗口测试遇到未取得活动窗口和人工输入打断。续跑时按源码、构建和断言检查已完成项，对缺少有效记录的 Markdown 项再调用原测试。Markdown 矩阵使用桌面脚本和真实窗口，仍需单独核验全程原生输入。

运行 `just gate-phase` 会重新生成三个 WPS 样例，ZIP 时间戳会改变源码快照。应在开始本机验收之前完成样例生成。本次恢复了冻结的原始样例，核对了每个 ZIP 部件的内容，并对恢复的文件再跑了渲染验证。

源码快照为 `d02440247e811358d70a34c993f77e79fee6c9ed431182951ee2a928e294954a`。

## 未通过的 57 项

四项输入失败记录的是实际现象，仍需区分测试驱动、输入投递和编辑器实现问题。

| 项目 | 验收范围 | 缺口 |
| --- | --- | --- |
| `scenario.controls-journeys.prompt-escape-stays-closed` | 原生界面 | 仅有部分验证 |
| `scenario.controls-journeys.dialog-motion-lifetime` | 原生界面 | 仅有部分验证 |
| `scenario.controls-journeys.localized-dialog-close` | 原生界面 | 仅有部分验证 |
| `scenario.controls-journeys.base-control-layout` | 原生界面 | 仅有部分验证 |
| `scenario.controls-journeys.picker-search-and-nested-escape` | 原生界面 | 仅有部分验证 |
| `scenario.controls-journeys.proofing-pointer-close` | 原生界面 | 仅有部分验证 |
| `scenario.controls-journeys.proofing-keyboard-without-query` | 原生界面 | 仅有部分验证 |
| `scenario.controls-journeys.proofing-custom-draft-and-tab` | 原生界面 | 仅有部分验证 |
| `scenario.controls-journeys.narrow-proofing-layout` | 原生界面 | 仅有部分验证 |
| `scenario.controls-reduced-motion.dialog-reduced-motion-lifetime` | 原生界面 | 仅有部分验证 |
| `scenario.editors-journeys.spreadsheet-remains-editable-after-xlsx` | 原生界面 | 清空单元格后重新输入，未得到一次成功保存且无未保存修改的结果。 |
| `scenario.editors-journeys.presentation-names-notes-pptx` | 原生界面 | 备注区取得焦点，未观察到备注写入和一次成功保存。 |
| `scenario.markdown-journeys.visual-to-source-history` | 原生界面 | 仅有部分验证 |
| `scenario.markdown-journeys.source-to-visual-history` | 原生界面 | 仅有部分验证 |
| `scenario.markdown-journeys.shortcuts-stay-inside-editor` | 原生界面 | 仅有部分验证 |
| `scenario.markdown-journeys.unicode-history-and-save` | 原生界面 | 仅有部分验证 |
| `scenario.markdown-journeys.table-history-keeps-cell-selection` | 原生界面 | 仅有部分验证 |
| `scenario.markdown-journeys.split-task-checkbox-history` | 原生界面 | 仅有部分验证 |
| `scenario.pdf-journeys.navigation-save-reopen` | 原生界面 | 仅有部分验证 |
| `scenario.pdf-journeys.source-failure-retry` | 原生界面 | 仅有部分验证 |
| `scenario.pdf-journeys.read-only-pdf` | 原生界面 | 仅有部分验证 |
| `scenario.pdf-journeys.rotation-save-refused-recovery` | 原生界面 | 仅有部分验证 |
| `scenario.pdf-journeys.rotation-save-rejection-recovery` | 原生界面 | 仅有部分验证 |
| `scenario.pdf-journeys.search-navigation-and-clear` | 原生界面 | 仅有部分验证 |
| `scenario.pdf-journeys.page-reorder-file-fidelity` | 原生界面 | 仅有部分验证 |
| `scenario.pdf-journeys.blank-page-insertion-and-undo` | 原生界面 | 仅有部分验证 |
| `scenario.pdf-journeys.page-extraction-file-fidelity` | 原生界面 | 仅有部分验证 |
| `scenario.pdf-journeys.page-splitting-file-fidelity` | 原生界面 | 仅有部分验证 |
| `scenario.pdf-journeys.merge-file-upload-and-undo` | 原生界面 | 仅有部分验证 |
| `scenario.pdf-journeys.new-text-annotation-save-reopen` | 原生界面 | 仅有部分验证 |
| `scenario.pdf-journeys.narrow-search-and-save-failure-feedback` | 原生界面 | 仅有部分验证 |
| `scenario.pdf-keyboard-regressions.backspace-edits-text` | 原生界面 | 仅有部分验证 |
| `scenario.pdf-keyboard-regressions.keyboard-save-keeps-text-editing` | 原生界面 | 仅有部分验证 |
| `scenario.pdf-keyboard-regressions.text-undo-redo-preserves-annotation` | 原生界面 | 输入、撤销、重做后未观察到预期保存，无法确认批注内容。 |
| `scenario.pdf-keyboard-regressions.saving-does-not-add-undo-step` | 原生界面 | 第一次保存未通过，尚无法判断保存是否新增撤销步骤。 |
| `scenario.pdf-text-edit-regressions.text-edit-after-toolbar-focus` | 原生界面 | 仅有部分验证 |
| `scenario.spreadsheet-derived-journeys.recalculated-results-reach-the-existing-change-callback` | 原生界面 | 仅有部分验证 |
| `scenario.studio-host.word-tracking-off-and-real-file-reopen` | 原生界面 | 仅有部分验证 |
| `scenario.studio-host.word-hidden-tab-and-refused-save-recovery` | 原生界面 | 仅有部分验证 |
| `scenario.studio-host.spreadsheet-tab-isolation-history-and-real-file-reopen` | 原生界面 | 仅有部分验证 |
| `scenario.studio-host.presentation-native-notes-save-and-reopen` | 原生界面 | 仅有部分验证 |
| `wps.writer-structure` | 文字跨段编辑、样式、富文本剪贴板、表格和图片 | 仅有部分验证 |
| `wps.writer-review` | 文字查找替换、修订接受与拒绝、评论和锚点 | 仅有部分验证 |
| `wps.writer-publish` | 分栏、页眉页脚、脚注、目录引用、合并和分页打印 | 仅有部分验证 |
| `wps.calc-grid` | 多表和跨簿区域编辑、填充、结构调整与冻结 | 仅有部分验证 |
| `wps.calc-analysis` | 公式、重算、数据验证、筛选排序、条件格式、图表与透视表 | 仅有部分验证 |
| `wps.slides-author` | 演示对象变换、母版、主题、表图和富文本备注 | 仅有部分验证 |
| `wps.slides-present` | 媒体、切换、计时、演讲者视图、放映及导出 | 仅有部分验证 |
| `wps.pdf-edit` | 复杂字体、页面、文本编辑、查找选区、批注和表单 | 仅有部分验证 |
| `wps.pdf-tools` | 合并拆分、压缩、转换、OCR、签章和加密文件兼容 | 仅有部分验证 |
| `wps.markdown` | 源码与可视选区、结构编辑、资源、导出打印和协作光标 | 仅有部分验证 |
| `wps.interchange` | DOC/XLS/PPT、WPS/ET/DPS、OOXML、ODF 和常用交换格式 | 缺少至少 2,000 份不同的授权现场文件以及独立重开记录。 |
| `wps.collaboration` | 五格式协作、远端光标、撤权、冲突、提及、通知及历史对比 | 仅有部分验证 |
| `wps.automation` | CLI/MCP 完整参数、错误、副作用、历史兼容及协作一致性 | 仅有部分验证 |
| `wps.platform` | 原生窗口、输入法、剪贴板、GPU、辅助功能和交互恢复 | 仅有部分验证 |
| `sdk.native` | 完整原生 Bombadil 端到端及回放，排除无窗口模式 | 仅有部分验证 |
| `sdk.distribution` | 供应链清单、正式签名、离线安装、升级、回滚和卸载 | 仅有部分验证 |
