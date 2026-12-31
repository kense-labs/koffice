# 2026-12-31 第六轮 Aster Office 替代复验

macOS arm64 本机验收从 345 项增加至 **346/357 项**。全部 278 个操作场景通过。上轮遗留的 12 项中新增 1 项通过，剩下 11 项。总验收仍失败，正式发行未获授权。

## 本轮新增的演示创作验收

`wps.slides-author` 的[组合测试](../scripts/aster_office_workflows.py)通过操作桌面程序和 CLI，在同一个两页 PPTX 中验证了以下行为。

- 通过版式关系定位母版，改为浅蓝背景。修改关联主题的第一个强调色，保留另一页自定义背景。
- 插入圆角矩形并移动 38,100 EMU。独立阅读器确认其类型为形状。备注中的两段文字更改后分别保留粗体和斜体。
- CLI 写入表格内容，用原始部件接口导入图表标题。保存、撤销重做和重开后检查图表标题、缓存数值与未改动的工作簿。检查放映画面两根柱子的像素面积比例是否与 14 和 23 相符。
- 验证非法颜色、越界页面和未知切换会被拒绝，原件保持不变。

本次检查覆盖基础母版背景和强调色，以及带本地缓存的单系列柱状图。复杂母版排版、多系列图表和图表数据编辑界面仍有限制。详见[演示操作说明](slide-design-and-playback.md)。

## 其他进展和限制

- 放映支持单屏演讲者视图、下一页预览、演讲者备注、淡入、向左推进和自动换页。用可控时间检查切换进度、减弱动态效果和末页退出。尚未完整验收音视频、放映导出和双屏演示。
- 7 个新增按钮在两种主题及两种缩放下测量 28 次，文字外接框中心偏差均不超过 0.5 个物理像素。
- 通过 771 个编译测试、104 份端到端文件、11 条桌面流程。119 项 Z3 证明义务及 42 个 TLA+ 模型通过。五类编辑器的 SDK 原生操作和回放共 100 万步。Markdown 可视模式图片对话框（`scenario.markdown-matrix.visual-image-close`）首次出现 `eventsProcessed` 状态不匹配，按原严格断言连续复跑 4/4 通过，未稳定复现；排查原因为 `--gui` 120 帧事件循环期间 `dispatch_canvas_event` 对宿主机偶发原生 AppKit 事件递增了 `events_processed`。
- 2,000 份合成样本分别通过原样保存与编辑保存后的独立重开。两轮使用相同样本，未增加[授权现场文件](onsite-corpus.md)计数。
- PostgreSQL 16.16 的 72 项账本检查、DOCX 和 XLSX 适配器检查通过。Linux X11 的 Docker/Xvfb 测试及 Win32 的 Zig/Wine 测试通过。仍需目标平台真机和 Wayland 验收。
- [打包清单](../scripts/office_sbom.py)复核桌面包 36 个文件、SDK 包 467 个文件以及各归档的 SHA-256，输出 CycloneDX 文件级清单。该清单未覆盖所有传递依赖与许可证。两个 preview.6 构建之间完成离线安装、升级、回滚、卸载和用户文档保留检查。正式签名与发布身份仍缺失。

## 自动化兼容差异

同一版 Aster 0.45.0 的两种构建对协作监听请求的序列化顺序不同。采用[仓库记载的配套构建方式](evidence/office/2026-12-27-aster-baseline/OUTCOME.md)后，288 项监听检查和 8 条跨端增量回放通过，400 组选项样本登记完整。CLI 组有 90 份跨平台签发回执未取得。独立构建在首条 Markdown 修改的 `payloadSha256` 上不一致。测试保留了严格相等断言。

- 独立 Aster CLI `fd6c0deaae9ac462c2d8fad8fd998171c458a98d668edc0a6f8a99103e8ee775`
- 配套 Aster CLI `c0fbba0e27edb213e11a32b6df485de35e76d59455b97e113ae68e0b25c9d62c`

## 仍需验收的 11 项

| 项目 | 完整验收范围 |
| --- | --- |
| `wps.writer-structure` | 跨段编辑、样式、富文本剪贴板、表格和图片的完整组合。 |
| `wps.writer-publish` | 分栏、页眉页脚、脚注、目录引用与打印分页。 |
| `wps.slides-present` | 媒体、切换、计时、演讲者视图与导出。 |
| `wps.pdf-edit` | 复杂字体、文本选择编辑、搜索、批注和表单。 |
| `wps.pdf-tools` | 转换、压缩、OCR、签章、加密文件以及合并拆分的完整组合。 |
| `wps.markdown` | 双向选区、结构编辑、资源、打印导出与协同光标。 |
| `wps.interchange` | 至少 2,000 份不同的授权现场文件、独立重开记录及要求的格式覆盖。参阅[现场验收](onsite-corpus.md)。 |
| `wps.collaboration` | 五类文件的冲突、撤权、远端光标、提及通知与历史对比。 |
| `wps.automation` | 全部参数、错误、副作用、历史兼容与协作语义的一致性。 |
| `wps.platform` | 完整原生界面、输入法、无障碍、GPU、剪贴板与交互恢复。 |
| `sdk.distribution` | 供应链清单、正式签名、离线安装、升级、回滚和卸载。 |

## 复核依据

`just gate-aster-functional` 生成 `target/verification/aster/functional.json`。本轮附加记录位于 `target/close12`，独立构建的 CLI 结果单独保存在 `standalone-cli.json`。

- 代码摘要 `6f1f7d660aeef3ea9e560e3f7354e968113efdfbe2017998881dfd2266779687`
- 桌面程序 SHA-256 `5847dfe4488d6df520409355206d4d66d9d15e505e1632e46748516b6ce4af2d`
- [上一轮复验](aster-recheck-2026-12-31-round5.md)
