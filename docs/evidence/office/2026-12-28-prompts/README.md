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
