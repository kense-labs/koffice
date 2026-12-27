# 表格格式对话框与减少动效复验

2026-12-28，macOS arm64。接续 [Word 功能区复验](../2026-12-28-tabs/README.md)。本轮已在桌面事件分发和离屏绘制中验证两个对话框场景的部分行为，原生焦点和系统偏好仍缺实测。企业 GA 阻断。

## 格式操作

- [320px 中文](format-320.png)、[375px 英文](format-375.png)、[420px 中文](format-420.png)为正式桌面程序打开 `sheet_01.xlsx` 的 1x 离屏捕获。三个宽度的 1x 与 2x 均测试 ⌘1 打开，以及 Ctrl+1 打开后点击关闭。原件字节不变。
- `e9cbbb6` 增加表格“对齐”入口和六个快捷对齐操作。此处仅覆盖本地 XLSX 对齐。[桌面测试](../../../../scripts/test_sheet_alignment.py)逐项比较鼠标和键盘路径与既有工具栏按钮的结果。在 A1 到 C2 范围应用六种对齐方式，撤销、重做、保存和重新打开，比较 ZIP 部件及各格样式。另测对话框内屏蔽保存、关闭后按 Enter 返回、Shift+Tab 反向焦点循环。
- `c6be814` 的[自动化示例](../../../desktop-preview.md)使用[五步脚本](center.json)操作工作簿副本。实跑收到 5 个事件，保存一次，撤销深度为 1，退出时无对话框和未保存修改。重开成功，六个单元格均为水平居中。

## 对话框动效与验收范围

- `10f6805` 在 K 中实现按时间插值的过渡。[KGPUI 原生桥](../../../../packages/kgpui/c_src/kgpui_macos.m)在现有轮询元数据中传回 macOS 减少动效偏好，空闲轮询也检查变化。没有偏好值时默认减少动效。未增加 FFI 符号。切换文件、窗口尺寸变化和时钟回退均停止原过渡。
- [逐像素测试](../../../../tests/dialog_motion_test.k)核对初始、半程、最后一毫秒、结束时的颜色和中途反向。入场第 159 毫秒曾出现一次重复取整的色阶偏差，已改为按经过时间和总时长只取整一次。[表格实测](../../../../tests/sheet_format_dialog_test.k)使用实际工作簿、字体和事件分发，比较交给 KGPUI 的缓冲区，检查关闭后按 Enter 重新打开。
- `8253a7a` 的[独立探针](../../../../verification/aster/sheet_motion.k)采样对话框矩形的每一行，检查打开后画面变化、关闭后恢复以及焦点返回。常规入场 160 毫秒，退场 200 毫秒。注入减少动效时两者均为 0，无中间帧。配置偏好由测试传入，因此保留 `normal-motion` 和 `platform-preference` 两条断言未验证。44 个 Aster 场景共 213 条断言，覆盖从 155 增至 161 条，无不一致，52 条未覆盖。`base-control-layout` 仍缺独立功能探针。
- `d7ddcce` 增加 AppKit 打开、关闭、按回车返回三个窗口场景，检查系统偏好回执和工作簿字节。锁屏期间原生 E2E 未取得文件标签窗口焦点，未运行到这三个检查。原生 Bombadil 第 1 步未取得 DOCX 窗口焦点，轨迹保存在本机 `target/verification/bombadil/run-6ediofnu/walk.bin`。

## 构建与验证

- K v0.9.2（runtime `2cc3ef25422c`）通过 `k verify packages/koffice_surface/workspace.k --solver builtin --stats --no-cache --json` 检查 197 条义务，含 78 条具名契约。本轮新增 `dialog_motion::duration` 的 5 条模式和隔离契约、`dialog_motion::elapsed` 的 4 条时间边界契约、`sheet_format::columns` 的 3 条宽度契约。应用入口 `apps/koffice/main.k` 独立复核的 8,137 条义务包含 7,940 条编译器证明和同样的 197 条求解器证明，无反例、空证、弱规格、未知或失败，另有 106 项外部接口假设。Z3 重放通过 119 条，TLC 共 42 个模型、1,743,329 个不同状态。
- 纯 K 门禁检查 426 个源文件和 4 个程序。195 个文件共 735 项编译测试全部通过，用时 1,420,987 毫秒。桌面 E2E 通过 102 份样本、11 条交互路径、实时 WebSocket 同步和 GPU 检查。协作通过 38 项测试与五格式 TLS 联调。SDK 通过 60 个导出、102 份文件、指定审批和宿主验证。草稿重启恢复和迁移试点通过。
- Bombadil 双会话及五格式各 10,000 步、草稿 64 步、无窗口诊断 114 步和 Markdown 234 个场景均通过走查及回放。
- 视觉门禁仍为 0/280 帧完全一致。1280px 表格新增对齐入口箭头，16 帧中每帧 1x 增加 7 个、2x 增加 26 个差异像素。其他 264 帧差异数量不变。总差异从 10,094,297 增至 10,094,561 像素。基线未修改。

| 文件 | SHA-256 |
| --- | --- |
| k.lock | `6ad266c82a4b4084804166010a306083cd6d96d380fb0ecef30f7ba69282d73e` |
| target/bin/koffice | `b39bfd9f6cd772ad037fa6ed07674243c847a45df34506ad1283cfdf96bcff68` |
| target/sdk/koffice/sdk.json | `bac6f4c8578789ff19478cc939cd145f8d5f8521b72a3b0721f260a9339aff5b` |
| target/sdk/koffice/lib/libkoffice.dylib | `f8e12b7d048011354ad47a8e1d8f9e6a85452fa990fca208f61307059cc5d65d` |

## 门禁判定

GA 脚本通过 31 项测试，Aster 门禁通过 10 项检查，场景投影脚本通过 22 项测试。GA、Aster 和 macOS 功能报告的门禁源码摘要均为 `f46e7f812b616f1d6cb6aa189930d7ba0a45f66df89e48e64a1fcde5faa05697`。

- GA 清单有 362 项部分验证、3 项仅映射，未映射项从 2 降为 0。严格门禁仍拒绝放行。经审查的企业构建和签发方尚未配置。macOS、Windows、Linux 各缺 357 份回执，企业部署缺 8 份，共 1,079 份。
- macOS 功能报告有 354 项部分验证，`wps.interchange` 仅映射。完整观察仍为 `mcp.office_install_compat` 和 `sdk.formal`，缺 355 项功能检查。
- 文件、CLI 和 MCP 组无本地前置阻断。编辑器与协作缺原生窗口结果，编辑器与 SDK 预览发布缺原生 Bombadil 结果。
