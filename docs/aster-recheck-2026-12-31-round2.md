# KOffice 本机复验记录

对照 Aster Office 0.312.0，提交 a24ecc6ea，macOS arm64。原 57 项中，本轮验证通过 13 项，仍有 44 项未通过完整验收。

本表按 2026 年 12 月 31 日前次记录中的 57 个编号核对。原先的 300 条记录绑定旧构建，未复跑的记录不能沿用。本轮不签发企业或跨平台验收凭据。

## 合成文件测试

DOCX、XLSX、PPTX、PDF 和 Markdown 各 400 份，共 2,000 份。原样保存及实际编辑各执行一次，分别独立重开核对。检查覆盖文档文字与表格、工作表数值和公式、演示文字和备注、PDF 尺寸旋转及可提取文字、Markdown 解析及源文件变更。合成样本不计入授权现场语料，不代表全部排版、宏、旧格式、签章或平台兼容性。

## 原 57 项复核

| 项目 | 结果 |
| --- | --- |
| `scenario.editors-journeys.spreadsheet-remains-editable-after-xlsx` | 本机原生窗口通过 |
| `scenario.editors-journeys.presentation-names-notes-pptx` | 本机原生窗口通过 |
| `scenario.pdf-journeys.search-navigation-and-clear` | 本机原生窗口通过 |
| `scenario.pdf-journeys.page-reorder-file-fidelity` | 本机原生窗口通过 |
| `scenario.pdf-journeys.blank-page-insertion-and-undo` | 本机原生窗口通过 |
| `scenario.pdf-journeys.page-extraction-file-fidelity` | 本机原生窗口通过 |
| `scenario.pdf-journeys.page-splitting-file-fidelity` | 本机原生窗口通过 |
| `scenario.pdf-journeys.new-text-annotation-save-reopen` | 本机原生窗口通过 |
| `scenario.pdf-keyboard-regressions.backspace-edits-text` | 本机原生窗口通过 |
| `scenario.pdf-keyboard-regressions.keyboard-save-keeps-text-editing` | 本机原生窗口通过 |
| `scenario.pdf-keyboard-regressions.text-undo-redo-preserves-annotation` | 本机原生窗口通过 |
| `scenario.pdf-keyboard-regressions.saving-does-not-add-undo-step` | 本机原生窗口通过 |
| `scenario.pdf-text-edit-regressions.text-edit-after-toolbar-focus` | 本机原生窗口通过 |
| `scenario.controls-journeys.prompt-escape-stays-closed` | 部分覆盖，缺完整验收 |
| `scenario.controls-journeys.dialog-motion-lifetime` | 部分覆盖，缺完整验收 |
| `scenario.controls-journeys.localized-dialog-close` | 部分覆盖，缺完整验收 |
| `scenario.controls-journeys.base-control-layout` | 部分覆盖，缺完整验收 |
| `scenario.controls-journeys.picker-search-and-nested-escape` | 部分覆盖，缺完整验收 |
| `scenario.controls-journeys.proofing-pointer-close` | 部分覆盖，缺完整验收 |
| `scenario.controls-journeys.proofing-keyboard-without-query` | 部分覆盖，缺完整验收 |
| `scenario.controls-journeys.proofing-custom-draft-and-tab` | 部分覆盖，缺完整验收 |
| `scenario.controls-journeys.narrow-proofing-layout` | 部分覆盖，缺完整验收 |
| `scenario.controls-reduced-motion.dialog-reduced-motion-lifetime` | 部分覆盖，缺完整验收 |
| `scenario.markdown-journeys.visual-to-source-history` | 部分覆盖，缺完整验收 |
| `scenario.markdown-journeys.source-to-visual-history` | 部分覆盖，缺完整验收 |
| `scenario.markdown-journeys.shortcuts-stay-inside-editor` | 部分覆盖，缺完整验收 |
| `scenario.markdown-journeys.unicode-history-and-save` | 部分覆盖，缺完整验收 |
| `scenario.markdown-journeys.table-history-keeps-cell-selection` | 部分覆盖，缺完整验收 |
| `scenario.markdown-journeys.split-task-checkbox-history` | 部分覆盖，缺完整验收 |
| `scenario.pdf-journeys.navigation-save-reopen` | 部分覆盖，缺完整验收 |
| `scenario.pdf-journeys.source-failure-retry` | 部分覆盖，缺完整验收 |
| `scenario.pdf-journeys.read-only-pdf` | 部分覆盖，缺完整验收 |
| `scenario.pdf-journeys.rotation-save-refused-recovery` | 部分覆盖，缺完整验收 |
| `scenario.pdf-journeys.rotation-save-rejection-recovery` | 部分覆盖，缺完整验收 |
| `scenario.pdf-journeys.merge-file-upload-and-undo` | 部分覆盖，缺完整验收 |
| `scenario.pdf-journeys.narrow-search-and-save-failure-feedback` | 部分覆盖，缺完整验收 |
| `scenario.spreadsheet-derived-journeys.recalculated-results-reach-the-existing-change-callback` | 部分覆盖，缺完整验收 |
| `scenario.studio-host.word-tracking-off-and-real-file-reopen` | 部分覆盖，缺完整验收 |
| `scenario.studio-host.word-hidden-tab-and-refused-save-recovery` | 部分覆盖，缺完整验收 |
| `scenario.studio-host.spreadsheet-tab-isolation-history-and-real-file-reopen` | 部分覆盖，缺完整验收 |
| `scenario.studio-host.presentation-native-notes-save-and-reopen` | 部分覆盖，缺完整验收 |
| `wps.writer-structure` | 部分覆盖，缺完整验收 |
| `wps.writer-review` | 部分覆盖，缺完整验收 |
| `wps.writer-publish` | 部分覆盖，缺完整验收 |
| `wps.calc-grid` | 部分覆盖，缺完整验收 |
| `wps.calc-analysis` | 部分覆盖，缺完整验收 |
| `wps.slides-author` | 部分覆盖，缺完整验收 |
| `wps.slides-present` | 部分覆盖，缺完整验收 |
| `wps.pdf-edit` | 部分覆盖，缺完整验收 |
| `wps.pdf-tools` | 部分覆盖，缺完整验收 |
| `wps.markdown` | 部分覆盖，缺完整验收 |
| `wps.interchange` | 缺授权现场文件及独立重开记录 |
| `wps.collaboration` | 部分覆盖，缺完整验收 |
| `wps.automation` | 部分覆盖，缺完整验收 |
| `wps.platform` | 部分覆盖，缺完整验收 |
| `sdk.native` | 部分覆盖，缺完整验收 |
| `sdk.distribution` | 部分覆盖，缺完整验收 |

## 版本核对

源码快照 `37a97f49a49c7ef8ce8226c51e8bda3dcd8aaa4cdb943d83674cbfc3be7417f1`

本机候选构建 `03fe19ef63c910ea1722f9d6a0959b518a962221ff7a6fdbe6c76cff1c570000`

## 本轮范围

当前构建共计 77 项有本机观察记录，43 项只有部分覆盖，237 项缺少当前构建的完整记录。237 项中，1 项为现场文件验收，另外 236 项为此前构建的 234 项 Markdown 矩阵、1 项 DOCX 原生流程与 1 项形式化和单测联合检查。原 57 项里剩余的 44 项包括 28 个交互场景、13 组办公功能、2 组 SDK 要求及 1 项现场文件验收。

本机已通过 15 项 AppKit 窗口测试，包括表格再次编辑、演示备注、PDF 批注、搜索和页面操作。旋转和删除两项原本已通过，未计入新增的 13 项。SDK 文件数随两个新增 PDF 用例从 102 增至 104，均经过 SDK 测试。临时测试驱动在多字符按键事件中保留完整 UTF-16 负载，仅向自己的 AppKit 队列投递。

以下命令为合成样本另建目录，保留原件，使用 KOffice 原样保存副本并独立重开。另行执行的编辑测试和逐份记录随本轮样本压缩包交付。此过程不生成现场验收凭据。

```sh
uv run scripts/synthetic_roundtrip.py target/roundtrip-new --generate --verify
```
