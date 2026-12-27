# Markdown 链接编辑与 Word 校对语言复验

2026-12-28，macOS arm64。接续[表格格式与动效复验](../2026-12-28-motion/README.md)。下图来自桌面程序离屏绘制。各宽度均以 1x 和 2x 打开弹窗，核对文件字节不变、文档未标记为已修改。保留 1x 截图。

| 画面 | 320px 中文 | 375px 英文 | 420px 中文 |
| --- | --- | --- | --- |
| 长网址末尾和插入点 | [链接](md-320.png) | [链接](md-375.png) | [链接](md-420.png) |
| 单段选区和语言列表 | [校对](docx-320.png) | [校对](docx-375.png) | [校对](docx-420.png) |

## 编辑与自动化

- `40bbc2d` 的[链接和图片草稿](../../../../packages/koffice_surface/md_prompt.k)按字素簇移动、选择、删除和替换。光标随长网址滚动。每个字段限 256 个 UTF-8 字节。通过[字符边界测试](../../../../tests/md_prompt_test.k)和 [43 项桌面事件及重开检查](../../../../scripts/test_aster_markdown_interactions.py)。输入法事件由测试注入，系统剪贴板和实际输入法仍需原生验证。
- `7f4443f` 的[脚本](link.json)按[桌面说明](../../../desktop-preview.md)实跑。取消首次草稿后重新打开，用方向键和 Shift 选中多输的字母再替换。17 个事件后保存一次，撤销深度 1，保存代次 3，UTF-16 选区为 [1, 7)。磁盘内容逐字节等于 `[合同📋审阅](docs/plan.md)`。重开后正文 32 字节，撤销深度和保存次数均为 0。
- `db93692` 的[校对语言测试](../../../../scripts/test_word_desktop_proofing.py)覆盖 320、375、420、1280px，中英文，1x 和 2x。分别在关闭草稿后停止或按 Enter 重开，共 32 种组合，另测从审阅功能区返回。90 项正反向选择的语言继承检查通过。
- `6691898` 的[链接探针](../../../../verification/aster/prompt.k)和[校对探针](../../../../verification/aster/proofing.k)分别检查文字像素、点击效果与焦点边框。取消链接后按 25 毫秒间隔取 13 个样本，随后按 Enter 检查空草稿。原浏览器中的取消结果输出仍未验证。
- `68ba559` 增加原生 Markdown 键盘操作与保存检查。桌面脚本和原生窗口分别判定，脚本回放不计入 AppKit 原生通过数。

## 形式化验证

K v0.9.2，运行时 `2cc3ef25422c`。使用 `k verify packages/koffice_surface/workspace.k --solver builtin --stats --no-cache --json` 检查 208 条求解器义务，其中 89 条由门禁逐名核对。本轮增加 `prompt_replacement` 的拒绝、长度、容量、光标位置，`prompt_scroll` 的非负、可见范围、无需滚动、右边界，以及 `word_proofing::close_hit` 的横纵坐标和可达性，共 11 条。

以相同参数复核 `apps/koffice/main.k`，共 8,163 条义务，编译器证明 7,955 条，求解器证明 208 条。无反例、空证、弱规格、未知或失败。另有 106 项外部接口假设。Z3 重放通过 119 条，TLC 检查 42 个模型、1,743,329 个不同状态。

## 本地门禁

- 纯 K 检查覆盖 427 个源文件和 4 个程序，边界检查覆盖 418 个 K 源文件。196 个测试文件共 739 项编译测试通过，耗时 1,355,559 毫秒。
- 桌面 E2E 通过 102 份样本、11 条交互路径、实时 WebSocket 同步和 GPU 检查。协作通过 38 项测试与五格式 TLS 联调。SDK 通过 60 个导出、102 份文件、K/C/macOS 宿主、房间与 MCP 检查。SDK MCP 验证 6 个工具、274 次 RPC。草稿恢复和 Aster 迁移试点通过。
- Bombadil 双会话和五格式各 10,000 步、草稿 64 步、无窗口诊断 114 步、Markdown 234 个场景通过走查和回放。
- Aster 的 44 个场景包含 664 步、213 条断言。通过脚本、绘制探针或 SDK 检查的断言从 161 增至 167，未发现不一致，剩余 46 条未验证。43 个场景部分覆盖，`base-control-layout` 未覆盖，尚缺待处理按钮尺寸、禁用状态、输入框和选择器高度、指针可达性及焦点验证。原生完整通过的场景数为 0。
- 视觉比对 0/280 帧完全一致，差异合计 10,094,561 像素。与上一轮同一基线比较，每帧差异数量均未变化。
- macOS 会话锁屏。原生 E2E 报 `No key window for file tabs`。原生 Bombadil 在 6 步后报 `No key window for bombadil-pdf`，本地轨迹位于 `target/verification/bombadil/run-gm_8x1z_/walk.bin`。仍需在解锁的桌面上复测三个宽度的 Word 缩放点击、校对和链接弹窗，以及完整原生流程。

## 发布判定

`python3 scripts/test_ga.py` 通过 31 项，Aster 门禁测试通过 11 项，场景投影测试通过 22 项。`python3 scripts/gate_ga.py --report-only` 与 Aster 诊断均已刷新。GA、Aster 和 macOS 功能报告的门禁源码摘要均为 `9c27918d936a88b917a7226e2376e1e4058e9d0b745464456e88a9bf1e5aa569`。

- 严格 GA 阻断。362 项部分验证，3 项仅映射。企业构建和签发方未经配置审查，macOS、Windows、Linux 各缺 357 份签名回执，企业部署缺 8 份，共缺 1,079 份。
- macOS 功能门禁阻断。354 项部分验证，`wps.interchange` 仅映射，`mcp.office_install_compat` 和 `sdk.formal` 完整观察，缺 355 项功能检查。
- 文件、CLI、MCP 无本地前置阻断。编辑器和协作缺原生 E2E，编辑器和 SDK 预览发布缺原生 Bombadil。

| 文件 | SHA-256 |
| --- | --- |
| k.lock | `d16cb6e851f89ca2e6a549572026f256888fdcbd4d1df414c8e8d2008bbc53d0` |
| target/bin/koffice | `cc6813779ca454102ac41517e6bd390beb6cf53c56ddc41eaeaaf9bbba91a0e8` |
| target/sdk/koffice/sdk.json | `7b72a4fa4111fbee555d40c6be07485ede39a268f0ae0700854a950caae6d593` |
| target/sdk/koffice/lib/libkoffice.dylib | `7fcef87c362c809819db44c02f388b593281b229f75ce6b49989f18e3eb3d53b` |
