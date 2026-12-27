# 组合表情、文字选区与双表格保存复验

2026-12-28，macOS arm64。接续[单格编辑和 PDF 复验](../2026-12-28-cells/README.md)。本次修复单格选区内的组合表情方框，仍缺原生窗口、视觉一致性和企业验收。

## 字形与光标

| [公式栏与单元格选区](selection.png) | [中文和多种表情混排](mixed.png) |
| --- | --- |
| ![单个选区包含整个图符](selection.png) | ![混排及窄单元格内的横向滚动](mixed.png) |

截图由打包前的桌面程序按 640×900、2 倍显示、浅色主题离屏绘制。测试在旧版公式栏中测得 👩‍💻 选区宽 17px，单独的 💻 仅 7px。新版在 12px 公式栏内均占 15 个逻辑像素，在 14px 单元格内均占 18 个逻辑像素。笔画不同。用 1 倍和 2 倍显示分别核对，保存后由 Aster、KOffice 分别读回原文。2 倍显示重开后重新选择，两个区域的选区像素与保存前分别一致。

- `5f36cac` 引入 Google Fonts 的 [Noto Emoji 可变字体](https://github.com/google/fonts/tree/main/ofl/notoemoji) 原始字节（本地文件名为 `noto-emoji-regular.ttf`，使用默认字重）及 [SIL OFL 1.1](../../../../assets/fonts/noto-emoji.LICENSE.txt)。字体与许可分别校验 SHA-256，缺失和内容变化均拒绝。原版 Aster 采集器的四款字体和批准的基线包未修改。
- `ab6f45d` 在[纯 K 光栅器](../../../../packages/koffice_raster/text_raster.k)中共用测量与绘制逻辑。只对随包表情字体读取首个 GSUB 连字查找，按最长匹配取轮廓。支持该表中的单色图符，不保证所有 Unicode 序列、彩色肤色或其他字体的任意 OpenType 特性。Word 无字体点击路径中，连接符不再占位。两个 14px 图符共占 28px，验证中点前后均不会落入组合字符中间。
- `36ef5e0` 将[桌面像素与重开检查](../../../../scripts/test_sheet_emoji.py)加入 `just gate-e2e`。另有 [K 回归](../../../../tests/emoji_raster_test.k)检查截断字体、未知序列、肤色修饰、国旗、键帽及家庭连字。未匹配时曾出现负索引，现返回未命中结果。
- `1cea885` 用公式栏点击、⌘A、逐字符输入、Enter、点击标签及 ⌘S 复验[双表格隔离](../../../../scripts/aster_journeys.py)。保存 B 后，A 的磁盘字节保持不变，仍可撤销且有未保存标记。随后保存、撤销和重做 A，B 历史独立且 F4 缓存保持 2/3。成功保存次数无法证明宿主尝试写入的次数。跨编辑器走查仍有 58/213 条断言未覆盖，155 条已核对断言无不一致。

## 构建与验证范围

| 文件 | SHA-256 |
| --- | --- |
| k.lock | `ed200d4d47fb4a6096d482f7464bf59af38de6aed4382555492ff9aebfd1080d` |
| target/bin/koffice | `bdb29054910e055f6af1ea8369e2fefd0aff558dd260095e7d253bd55a48d4d9` |
| target/sdk/koffice/lib/libkoffice.dylib | `958f42562bda8ccc18293c63a16bf8d9f030fc9d56c2d330af59751dd30f69b8` |

- `just gate-formal` 用 K v0.9.2（runtime `2cc3ef25422c`）运行 `k verify packages/koffice_surface/workspace.k --solver builtin --stats --no-cache --json`。166 条证明义务全部通过，其中 47 条具名桌面契约。`raster::emoji_components_fit` 的三条契约检查长度在 2 至 9 之间、可用分量足够、严格长于先前匹配以及合法输入被接受。无反例、空证、弱规格、失败、未知或外部假设。字形内容、文件读取和绘制另用运行测试。119 条 Z3 重放通过，42 个 TLC 模型合计 1,743,329 个不同状态。
- `just gate-e2e` 通过 102 份样本、11 条桌面路径、实时 WebSocket 同步与 GPU 检查。协作 38 项及五格式 TLS 联调通过。23 个 MCP 工具、安装兼容性和性能检查通过。
- `just gate-visual-parity` 比较 280 帧，无跳过、缺失或比较错误。各帧摘要与上一构建一致，0 帧完全相同，总差异 10,118,888 像素。新增组合表情用例单独验证。
- `just gate-unit` 按修正后的光标测试冻结快照，5 个工作进程运行 190 个文件。721 项通过，无失败、过滤或跳过，用时 1,398,882 毫秒。
- SDK 首轮检测到走查脚本变化后拒绝出具结果。重新运行通过 60 个导出、102 个文件、274 次 MCP 调用和指定审批。合成迁移试点通过协同编辑、重新审批、重启和 Aster 重开。DOCX/XLSX 离线草稿、冲突副本及重启重试均通过。
- Bombadil 双会话与五格式交错测试各生成并重放 10,000 步，草稿 64 步，Markdown 234 个场景，无窗口诊断 114 步。Markdown 引擎另有 6 项保存回调未验证。
- 锁屏期间原生 E2E 无法取得文件标签窗口焦点，Word 320、375、420px 原生点击仍待验收。原生 Bombadil 在第 9 步无法取得 PPTX 窗口焦点。本机轨迹为 `target/verification/bombadil/run-l_xl7ox6/walk.bin`。

## 门禁状态

`python3 scripts/test_ga.py` 通过 30 项。GA、Aster 和 Aster 功能报告使用同一门禁源码摘要 `6ca8e89ea636b7f75a75986029f305f1c2daff9102f2c3ab2f16514e201a25f9`。macOS 功能门禁缺 355 项，其中 352 项部分验证，1 项仅映射，2 项未映射。完整观察记录为 `mcp.office_install_compat` 和 `sdk.formal`。

企业 GA 清单有 360 项部分验证、3 项仅映射、2 项未映射。严格门禁继续拒绝放行。缺经审查的企业构建和签发方，macOS、Windows 和 Linux 各缺 357 份回执，企业部署缺 8 份，共 1,079 份。

重新运行 Markdown 和协作草稿检查后，两份过期证据已更新。Aster 文件、CLI、MCP 组无本地前置阻断。编辑器与协作仍缺原生窗口结果，编辑器和 SDK 预览发布仍受原生 Bombadil 阻断。
