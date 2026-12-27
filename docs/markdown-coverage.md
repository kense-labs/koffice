# Markdown 的 234 个 Aster 场景

在 macOS arm64 的 KOffice SDK `0.1.0-preview.4` 上，234 个桌面脚本均得到预期的文件内容和最终状态。Bombadil 在独立目录随机执行并完整回放。**这些结果只覆盖脚本能观察的行为**。原生窗口另有两条定向回归。三端的逐场景签发仍未完成。

## 复验

```sh
just build sdk-build
just enterprise-markdown
just gate-bombadil-markdown
just gate-native-e2e
```

[诊断脚本](../scripts/enterprise_markdown.py)从冻结的 Aster 提交读取生成器，在临时目录执行副本，核对 ACL 文件的 SHA-256、场景数量和 ID 顺序。报告保存在 `target/verification/enterprise-markdown/report.json`，包含原始步骤、独立预期、引擎历史、桌面输入、落盘内容及缺口。命令成功只表示诊断完成。报告始终标记 `diagnostic_only=true` 和 `ok=false`。

## 各层分别验证了什么

| 检查 | 本轮结果 | 未覆盖的行为 |
| --- | --- | --- |
| 从分发的 K 源码离线编译探针 | 204 条文本与中间历史相符，6 条结构相符，18 条链接验证相符。其余 6 条只验证了保存前的编辑 | 宿主接收保存回调 |
| 正式桌面进程 `--script` | 210 条编辑、3 条分隔线、3 条表格、18 条弹窗关闭符合预期。132 个快捷键均成功派发 | 系统焦点、鼠标可视选区、画面中的元素数量、弹窗错误提示的中间状态 |
| [Bombadil](../scripts/gate_bombadil_markdown.py) | 234 个 ID 各一次，独立回放顺序和语义摘要一致。额外记录一次保存时，第一步触发 `markdownSemantics` | 脚本事件未经过真实系统键盘和鼠标 |
| [AppKit 事件](../scripts/gate_native_e2e.py) | 源码模式下全选含中文和表情的文本，工具栏加粗、撤销、重做、删除线、保存、重开。另验证链接弹窗拦截保存及 Esc 关闭 | 全部 234 项逐项原生运行，无障碍树和跨平台输入法 |

每个模式各 78 项。测试分别派发 Meta 与 Control 快捷键各 66 项，其他 102 项使用工具栏或弹窗。桌面脚本经 KGPUI 输入分发，校验实际文件字节、内容版本、模式、保存次数和未保存状态。引擎探针独立验证 Markdown 序列化和撤销、重做历史。

Bombadil 将每项作为一次操作，按随机顺序启动隔离的桌面进程。每轮共 2,763 个输入事件。走查、回放和反例的轨迹及摘要见 `target/verification/bombadil-markdown/report.json`。预览打包时核对程序、测试源码、场景集合和三份轨迹摘要。单个场景的真实宿主验收还需验证焦点、选区、可见状态与回调。

## 编辑接口

[K/C SDK](../sdk/README.md) 提供 `format_markdown`，接收 UTF-16 半开区间和预期原文。宿主从 UTF-8 查询结果定位时须转换坐标。受限 MCP 只能提交格式化建议。宿主需要核对版本、身份和预览，在审批后应用。桌面上的本地格式操作与协作房间共享操作仍有差异，不能将所有单机格式动作当成已支持的并发编辑。
