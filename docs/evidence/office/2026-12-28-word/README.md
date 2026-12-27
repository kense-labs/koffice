# Word 校对语言与样式继承复验

2026-12-28，macOS arm64。生产代码为 `e7c1700`，测试检查点为 `5bdddaa`。接续[PDF 导航与审批复验](../2026-12-28-pdf-navigation.md)。完整替代和企业发布仍被阻断。

## 窄窗操作

在本地 DOCX 中选中文本，点击状态栏的校对语言入口。输入 `pt-BR` 后按 Tab，焦点转到“跟随样式”，输入值仍保留。此时按 Enter 会清除草稿里的直接语言，点击“应用”后才修改文档。若要保留刚才输入的 `pt-BR`，可以直接点击“应用”，或再按一次 Tab 后按 Enter。

| [320px 中文](style-320.png) | [375px 英文](style-375.png) | [420px 中文](style-420.png) |
| --- | --- | --- |
| ![320px 中文校对](style-320.png) | ![375px 英文校对](style-375.png) | ![420px 中文校对](style-420.png) |

截图来自当前桌面程序的离屏绘制，高 720 像素，比例为 1。蓝色焦点框位于“跟随样式”按钮，页码和缩放控制保留在底部。复验脚本另测了 2 倍显示比例。原生 E2E 未取得文件标签窗口焦点，原生 Bombadil 在第 10 步未取得 XLSX 窗口焦点。当前构建缺三种宽度的实窗验收。

## 文件与历史

- [桌面脚本](../../../../scripts/test_word_desktop_proofing.py)分别用 KOffice、Aster 重读文档。混合语言选区、键盘操作、替代命名空间前缀和默认命名空间均保留东亚语言、复杂文字语言及粗体。取消不写入，重复清除不增加历史，撤销与重做分别恢复原值和清除结果。
- [选区检查](../../../../scripts/test_word_proofing_ranges.py)用 9 个字符组成的段落遍历 90 个正反向非空区间。逐字符比较选区内外的语言与格式，另查同文表格、其他包部件、选区方向与重开历史。仅选中已继承样式的文字时，撤销深度保持为零。
- [校对语言脚本](../../../../scripts/test_word_proofing_action.py)通过 6 组写入与重开及 21 组拒绝检查。原有 `set_proofing_language` 仍拒绝空标记。跟随样式需明确激活界面按钮。
- [Aster 走查](../../../../verification/aster/proofing.k)比较英文标题及按钮的像素，检查键盘焦点框并触发按钮。跨编辑器 213 条原始断言中核对 146 条，无不一致，剩余 67 条。41 个场景为部分验证，3 个未覆盖。
- 280 帧视觉对照与上轮逐帧摘要相同，总差异 10,118,888 像素，完全相同为 0 帧。校对弹窗截图单独记录，不计入基线帧。

## 构建与证明

| 文件 | SHA-256 |
| --- | --- |
| k.lock | `333ff74a938e3b8ccb8c25d551e85260d9aae1203051789c5e652dc6ae4067d2` |
| target/bin/koffice | `f6132024c22cfbbd97383c7af85d2c40d6b25a5eb68aaf62b795fffd66c6619c` |
| target/sdk/koffice/lib/libkoffice.dylib | `28ae91033f73e8ae00032255e9730a790cc84379e20b14afc880c6fa3a2e44de` |

- `just gate-formal` 通过。K v0.9.2（runtime `2cc3ef25422c`）对 `packages/koffice_surface/workspace.k` 执行 `k verify --solver builtin --stats --no-cache`，通过 158 条证明义务，含 39 条具名桌面契约。新增 4 条 `docx_format::change_latin` 变更判定和 6 条 `word_proofing::next_focus` 焦点顺序契约。无反例、空证、弱规格、未知、失败或外部假设。119 条策略义务通过独立 Z3 重放，42 个 TLC 模型探索 1,743,329 个不同状态。
- 独立走查入口通过 3,840 项编译器证明、158 项求解器验证，含 71 项外部调用假设。文件系统、焦点可见性、XML 写回和时间采样另经运行检查。
- 桌面 E2E 通过 102 个样本、11 条桌面路径、实际 WebSocket 同步与 GPU 检查。独立 SDK 通过 60 个导出、102 个文件、274 次 MCP 调用及宿主审批回归。五格式 TLS 协作、DOCX/XLSX 合成迁移试点均通过。Bombadil 双会话和五格式交错各回放 10,000 步，草稿 64 步，Markdown 234 个场景，无窗口 114 步。
- `KOFFICE_UNIT_WORKERS=5 just gate-unit` 从冻结副本编译 189 个文件，通过 717 项测试，用时 1,110,370ms。无失败、跳过或筛除。`gate_ga.check_formal` 已复核正式清单、证明与锁文件。

## 发布缺口

`python3 scripts/test_ga.py` 通过 30 项。Aster 与 GA 的 `--report-only` 报告和本机功能报告均绑定源码摘要 `75a400c3ac521805809eb1167d448635cb25d75f28ac7b82dd2d2251d9193c6b`。文件、CLI 和 MCP 的本地检查无阻断。编辑器与协作仍缺原生窗口证明，SDK 预览打包被原生 Bombadil 阻断。本机功能检查仅完整观测离线安装兼容和形式化两项，剩余 355 项。

GA 的 365 项要求中，360 项部分覆盖，3 项已绑定，普通与减少动效两项尚未登记。正式检查返回 1，缺经评审的候选构建授权和签发方。macOS、Windows、Linux 各 0/357，企业 0/8，共缺 1,079 份凭据。
