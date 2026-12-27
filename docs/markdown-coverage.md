# Markdown 的 234 个 Aster 场景

在 macOS arm64 的 KOffice SDK `0.1.0-preview.6` 上，234 个桌面脚本均得到预期的文件内容和最终状态。Bombadil 在独立目录随机执行并完整回放。**这些结果只覆盖脚本能观察的行为**。原生窗口另有两条定向回归，当前锁屏环境未取得原生窗口焦点。三端的逐场景签发仍未完成。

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
| 从分发的 K 源码离线编译探针 | 204 条文本与中间历史相符，6 条结构相符，18 条链接验证相符，6 条同步 K 宿主保存回调及文件读回相符 | 实际原生宿主键盘事件和异步保存回执 |
| 正式桌面进程 `--script` | 210 条编辑、3 条分隔线、3 条表格、18 条弹窗关闭符合预期。132 个快捷键均成功派发 | 系统焦点、鼠标可视选区、画面中的元素数量、弹窗错误提示的中间状态 |
| [Bombadil](../scripts/gate_bombadil_markdown.py) | 234 个 ID 各一次，独立回放顺序和语义摘要一致。模拟多一次桌面保存时首步触发 `markdownSemantics`。另一反例在首次保存时把回调计数改为 2，同样触发违规 | 脚本事件未经过真实系统键盘和鼠标 |
| [AppKit 事件](../scripts/gate_native_e2e.py) | 源码模式下全选含中文和表情的文本，工具栏加粗、撤销、重做、删除线、保存、重开。另验证链接弹窗拦截保存及 Esc 关闭 | 全部 234 项逐项原生运行，无障碍树和跨平台输入法 |

每个模式各 78 项。测试分别派发 Meta 与 Control 快捷键各 66 项，其他 102 项使用工具栏或弹窗。桌面脚本经 KGPUI 输入分发，校验实际文件字节、内容版本、模式、保存次数和未保存状态。引擎探针独立验证 Markdown 序列化和撤销、重做历史。

保存用例覆盖可视、源码、分屏三种模式，每种各有 Meta+S 和 Control+S。桌面进程负责按键派发，独立编译的 K 宿主按解析后的保存命令调用引擎。两条路径分别写入不同文件，均只保存一次，文件内容均为 `**Alpha**`。回调前有未保存修改，确认后标记清除。撤销栈仍为一条，重做栈为空。报告复核会拒绝重复回调、内容变化、历史缺失或把原生焦点缺口移除的记录。此处没有将两条独立路径计作一次真实原生宿主全链路验收。

Bombadil 将每项作为一次操作，按随机顺序启动隔离的桌面进程。每轮另在隔离目录执行 6 次纯 K 宿主保存，核对模式、调用次数、落盘原文、保存前后的历史和未保存标记。走查、回放和两个反例的轨迹及摘要见 `target/verification/bombadil-markdown/report.json`。预览打包时核对程序、测试源码、SDK 清单、场景集合和四份轨迹摘要。单个场景的真实宿主验收还需验证焦点、选区、可见状态与回调。

## 编辑接口

[K/C SDK](../sdk/README.md) 提供 `format_markdown`，接收 UTF-16 半开区间和预期原文。宿主从 UTF-8 查询结果定位时须转换坐标。受限 MCP 只能提交格式化建议。宿主需要核对版本、身份和预览，在审批后应用。桌面上的本地格式操作与协作房间共享操作仍有差异，不能将所有单机格式动作当成已支持的并发编辑。

## 嵌入纯 K 宿主

`markdown::session_save` 将独立的 UTF-8 内容快照传给同步回调。回调的布尔结果表示宿主是否已确认保存。下面的例子可在 SDK 的空白临时工作目录运行，文件名固定为 `example.md`。真实宿主应按存储类型处理原子替换、冲突与持久化，再返回成功。

```k
import std;
import os;
import koffice_markdown;

fn main() {
    var session = markdown::MarkdownSession { .. };
    markdown::session_init(session,"合同");
    markdown::session_set_content(session,"**合同** 🌟");
    let saved = markdown::session_save(session) { content =>
        var stored: u8[>..] = [];
        write_file("example.md",content) &&
            read_file("example.md",stored) && stored[..] == content
    };
    assert(saved && !session.dirty);
    assert(markdown::session_undo(session) && session.dirty);
    assert(markdown::session_redo(session) && !session.dirty);
}
```

- 输入法正在组合、模式无效、保存重入或字节无效时，返回 `false` 且不调用宿主。回调拒绝时保留上次已保存内容及当前编辑，允许重试。
- 仅在回调期间借用快照。回调中继续编辑不会改写快照。保存旧内容成功时，若当前内容不同，`dirty` 仍为真。若回调中重新初始化会话，旧回执不会绑定到新文档。
- 保存不会新增历史记录。撤销或重做回到上次保存的原文时，未保存标记清除。独立会话保留最近 64 项编辑。从撤销位置继续编辑会清除重做分支。
- 异步存储仍使用 [SDK](../sdk/README.md) 的 `storage_begin`、`storage_export`、`storage_finish`，按版本和票据确认。对 AI 建议的审批要求不变。
