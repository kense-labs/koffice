---
name: koffice-collab
description: 用 KOffice 读取和编辑 Word、表格、演示、PDF 与 Markdown 的 Yjs 协作副本，核对身份、冲突、状态向量和增量回执。
---

# KOffice 协作副本

先用 `koffice schema collab inspect --json` 和 `koffice collab inspect STORE --json` 确认副本身份。区分存储路径、文档标识、客户端编号和操作标识。不要用新建或加入命令覆盖现有副本。

使用新路径验证本地同步输入。

```sh
koffice collab create sample.store --artifact-id local-notes --kind markdown --actor-id editor --operation-id create-notes --mode edit --json
koffice collab inspect sample.store --json
koffice schema collab mutate --json
koffice collab mutate sample.store --actor-id editor --operation-id add-note --mutation '{"type":"markdown-splice","indexUtf16":0,"deleteUtf16":0,"expectedSlice":"","insert":"进度 😀"}' --json
koffice collab read sample.store --projection --json
koffice collab find sample.store --find 进度 --limit 10 --json
koffice collab sync-step1 sample.store --output step1.bin --json
```

`step1.bin` 是二进制同步消息。保留原始字节，JSON 回执另行解析。写入前核对目标和访问模式，按当前命令的 schema 传入所需的状态向量。若副本已变化，重新读取并核对冲突。仅在用户要求同步且已确定目标时连接远端。

## 按游标续读

`collab watch STORE --json` 默认单次列出摘要。要按行接收变更，指定 `--after-sequence N --include-updates --timeout-ms 3000 --max-events 100 --json`。先检查 `ready` 的副本身份。`update` 携带本次变更，`reset` 是当前完整快照。对 `updateBase64` 解码后核对 `updateBytes` 和 `updateSha256`，完成处理后再保存 `cursorSequence`。删除可能不改变状态向量。每个副本独立保存游标，达到事件上限时不能跳到 `currentSequence`。

## 选择编辑操作

`collab create` 建立本地存储。Markdown 可在第一次写入时初始化。其他格式先用 `collab join` 导入宿主的完整 Yjs v1 更新。不要传入 OOXML 或 PDF 原文件。检查 `inspect` 中的 `manifest`、`metadataComplete` 和 `bootstrapValid`。

从 `schema collab mutate` 的 `inputSchema.oneOf` 按 `properties.type.const` 找到目标类型，核对 `required` 和字段约束。用 `read --projection` 获取 `content`，并保留 `stateVector` 作为 `--if-state-vector`。同一个请求只选 `--mutation` 或 `--mutation-input`。MCP 使用 `office_collaboration_read` 的 `projection: true` 和 `office_collaboration_mutate` 的 `ifStateVectorBase64`。

| 内容 | 写前核对 |
| --- | --- |
| Word | `paragraphId`、`textId`、原文和容器。变更段落、列表、表格行或节后重读标识。批注和修订建议按副本权限分别处理。 |
| 表格 | `sheetId`、从 0 起算的行列号和完整原单元格。批量提交时保留每个位置的原值。 |
| 演示 | 幻灯片和元素标识、原有顺序或属性。 |
| PDF | 表单或批注标识、原值和审批状态。审核提案只修改共享记录。 |
| Markdown | 原文、匹配数、位置和预期片段。 |

让新副本自动分配 `clientId`。重试时保留原 `operationId`、身份与请求内容。`markdown-splice` 的位置和长度按 UTF-16 单元计算，`😀` 占两个。按文本替换时先执行 `collab find`，核对 `expectedMatches`，指定 `occurrence` 可只改一处。若冲突，重新读取副本。

核对 `duplicate`、`stateChanged`、`sequence` 和 `updateSha256`。没有内容变化时序号可能是 `null`。重试必须复用原前置向量。向量相等仍可能存在删除操作，必要时用 `inspect` 的 `documentStateSha256` 与对端核对。对已修改的对象再次读取，确认实际结果。
