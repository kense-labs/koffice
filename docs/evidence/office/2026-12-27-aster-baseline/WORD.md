# Word 窄窗、脚本预检与原生事件复验

2026-12-27 在 macOS 27.2.1 arm64 上执行。生产代码截至 `8c7dd10`，AppKit 输入驱动截至 `29f272b`。本机结果仅覆盖以下行为。

## 真实窗口

`just gate-native-e2e` 先启动生产程序，再使用单独链接了测试输入源的 KGPUI 窗口。驱动只向自己进程的可见、已获焦窗口投递鼠标按下和释放事件。每个方向独立打开同一 DOCX，从默认 90% 开始。检查实际内容区宽度、活动文档、缩放、未修改状态和磁盘文件摘要。

| 内容区宽度 | 缩小后 | 放大后 |
| --- | --- | --- |
| 320 | 80% | 100% |
| 375 | 80% | 100% |
| 420 | 80% | 100% |

桌面脚本另外验证了三种宽度下的校对入口。折叠选区点击该位置保持对话框关闭，非空选区点击打开语言对话框。原生四文件流程使用底部文件栏，核对两份 Markdown、XLSX B2 和 DOCX 的保存与重开。一次 Bombadil 回放中窗口未获焦，调整测试窗口的帧数后原轨迹 124 步完整回放。新一轮 62 种动作生成和回放各 124 步。仅在驱动未投递输入时重试启动，已投递的点击和错误均不重试。

## 生产合约

编译器为 K v0.9.2，运行时为 `2cc3ef25422c`。分别运行 `k verify <入口> --solver builtin --stats`。下表各行共享 119 条策略义务，不能直接相加。三次运行的反例、空真、弱规范、未知和失败数均为零。

| 入口 | 已验证义务 | 本次相关性质 |
| --- | ---: | --- |
| `packages/koffice_surface/office_ribbon.k` | 122 | `zoom_button_at` 在互不重叠的目标范围内只返回 0、1、2，缩小和放大分别与各自的半开区间等价 |
| `packages/koffice_surface/proofing.k` | 122 | `has_selection` 要求正段落号且光标与锚点不同，支持正向及反向选区 |
| `packages/koffice_session/desktop_script.k` | 121 | `range_area_ok` 接受且仅接受 1 到 1024 个单元格 |

行列各自通过 1 到 1024 的字段检查后才计算面积。桌面脚本将超限选择和填充拒绝在预检阶段，返回 `invalid_range`，即使前面有保存操作，原件字节也不变。`scripts/test_desktop_arguments.py` 的 13 项测试通过。事件投递、文件持久化与并发需要单独验证。`just gate-formal` 回放 119 条 Z3 义务并对 42 个 TLA+ 模型检查了 1,743,329 个不同状态。

## 构建标识与限制

| 产物 | SHA-256 |
| --- | --- |
| `k.lock` | `b09c0712b42e740b90b6d2ad5dc05fa81c3e56d7ab7b33e0fa9e5d780226a1ea` |
| `target/bin/koffice` | `78bc6b250f1b4a33458fb1508e0494fdf66d986b088f1ca1f4340ff83d791d5c` |
| `target/verification/native-e2e/appkit-driver` | `9497a7e38c75f4c6023aac0d2f40e391d470d98f124b3b2cb55d6a8b015ceb77` |

额外的 `--debug` 诊断在 `outline_raster.k:300` 报告小数到整数的有损转换。标准构建完成上述窗口验收。2026-12-28 已在修正后的冻结快照上跑完 711 条 K 单测，详见[复验记录](RECHECK.md)。
