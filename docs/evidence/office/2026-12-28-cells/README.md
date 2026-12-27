# 表格公式栏编辑和 PDF 行为复验

2026-12-28，macOS arm64。生产代码为 `25bf10e`，测试检查点为 `d82745c`。接续[Word 校对语言复验](../2026-12-28-word/README.md)。完整替代和企业 GA 仍被阻断。

## 从公式栏编辑单格

原走查直接执行 `set_cell`，无法检查编辑框里的文字。现在用桌面程序点击公式栏、按 ⌘A 和 Backspace，检查选区高亮及清空后留下的单列光标。逐字符输入 `Aster 表格 中文🌟`，按 Enter 提交、保存并重开，再重复操作并写入 `After reopen 中文🌟`。两次均核对实际 XML、工作表名称和历史，提交前不写入磁盘。操作回放见[跨编辑器走查](../../../../scripts/aster_journeys.py)。

| [全选](cell-selection.png) | [退格清空](cell-empty.png) | [组合字符选区](cell-partial.png) |
| --- | --- | --- |
| ![中文全选](cell-selection.png) | ![空白公式栏和光标](cell-empty.png) | ![组合字符的选区](cell-partial.png) |

截图为桌面程序 640×900 离屏绘制。组合表情 👩‍💻 可以整体选中、删除和替换，当前随包字体仍将它显示为方框。脚本事件使用无字体画布计算点击位置，原生窗口用实际画布的字体度量。离屏点击不能证明原生窗口中每个字形的命中位置或系统剪贴板行为。

- [桌面输入回归](../../../../scripts/test_sheet_cell_input.py)覆盖 ⌘A 和 Ctrl+A、Delete 和 Backspace、Shift 扩选、方向键折叠、取消、公式撤销重做及两种读取器重开。脚本在编辑时尝试使用系统剪贴板会被拒绝。
- 清空后直接按 Enter 曾报 `invalid_edit`。单格清除原先传入零面积，现按 1×1 提交。重开核对清空结果、单元格样式和相邻公式。已停止使用修复前的单测快照。
- [K 单测](../../../../tests/workspace_cell_test.k)另查组合字符边界、输入法提交、错误范围和 256 字节容量。一次完整编辑提交一个撤销记录。

## PDF 与 Aster

- [PDF 走查](../../../../scripts/aster_pdf_journeys.py)使用参考仓库锁定的原始样本。清空查询后直接输入新查询，验证焦点、重新查找及“下一条”箭头变灰且不再跳页。拒绝保存后，撤销逐字节核对原文件，重做逐字节核对原草稿，再重试保存。
- 导航重开、插入空白页、提取和来源重试均核对缩略图页码区域、预览边框与末页点击后的选中框。来源重试使用同一恢复会话。缺少页码、错误页数、错误选中框和缺失预览线均会被拒绝。原版宿主加载回调和重试按钮仍未验证。
- 跨编辑器 213 条断言检查了 155 条，未发现不一致，58 条未映射。41 项部分验证，基础控件布局、普通和减少动效仍未执行。Markdown 的 234 个场景中仍有 6 项引擎保存回调未验证。

## 验证范围

| 文件 | SHA-256 |
| --- | --- |
| k.lock | `029c1193f16d8efaf66e99fec1b525148281c6e099f677956e69fc95cf437ce8` |
| target/bin/koffice | `55cf8fa56b7f675926834f32db07d8047699573aab465cba731d373bde39f719` |
| target/sdk/koffice/lib/libkoffice.dylib | `06f17de6ecee235fc2324026e11808ba9bfdbbfcd70218ef648e145abeb81c7e` |

- `just gate-formal` 使用 K v0.9.2（runtime `2cc3ef25422c`）对 `packages/koffice_surface/workspace.k` 运行 `k verify --solver builtin --stats --no-cache --json`。163 条证明义务通过，含 44 条具名桌面契约。`cell_replace_fits` 新增 5 条约束，覆盖选区顺序、长度、替换容量、光标边界和合法输入接受条件。无反例、空证、弱规格、未知、失败或外部假设。实际字形、按键与持久化另用运行测试。119 条策略义务通过 Z3 重放，42 个 TLC 模型共探索 1,743,329 个不同状态。
- 桌面 E2E 通过 102 个样本、11 条桌面路径、实时 WebSocket 同步及 GPU 检查。协作通过 38 项测试和五格式 TLS 联调。SDK 在仓库外验证 60 个导出、102 个文件、274 次 MCP 调用和指定审批。合成迁移试点通过。
- 双会话和五格式交错走查各生成并重放 10,000 步，草稿 64 步，Markdown 234 个场景，无窗口诊断 114 步。锁屏期间原生 E2E 未取得文件标签窗口焦点，原生 Bombadil 第 8 步未取得 DOCX 窗口焦点。本机轨迹为 `target/verification/bombadil/run-8b4k4hyj/walk.bin`。
- 280 帧视觉对照无跳过、无基线缺失或比较错误。实际帧摘要与上轮一致，总差异 10,118,888 像素，完全相同为 0 帧。新增的公式栏截图另列。

## 门禁复核

- `just gate-unit` 用 5 个工作进程完成 189 个文件，719 项通过，失败、跳过和过滤均为 0，用时 1,541,618 毫秒。`python3 scripts/test_ga.py` 通过 30 项。GA、Aster 和 Aster 功能报告的源码摘要均与当前门禁输入一致，为 `0cb98eb29595a36f5f8cafbe7c646232a9cfe096adc24a43b532fcd96760354f`。
- `just gate-aster-functional` 在 macOS 记录到 `mcp.office_install_compat` 和 `sdk.formal` 两项完整观察。其余 355 项中 352 项部分验证，1 项仅映射，2 项未映射。文件、CLI 和 MCP 组没有本地前置阻断。编辑器和协作仍缺原生窗口结果，编辑器和 SDK 预览发布仍受原生 Bombadil 阻断。
- `python3 scripts/gate_ga.py --report-only` 统计 360 项部分验证、3 项仅映射、2 项未映射。严格检查拒绝放行。尚无经审查的企业构建与签发方，macOS、Windows、Linux 各缺 357 份回执，企业部署缺 8 份，共缺 1,079 份。
