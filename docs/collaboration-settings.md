# 协作文档的页面颜色和修订设置

在已初始化的 Word 协作副本上，`pageColor` 表示页面颜色，`trackChanges` 表示修订开关。两项都可以单独清除。修改仅写入 Yjs 的 `document.options`，保留原有段落和其他选项。原始 DOCX 文件保持不变。

## 查看和修改

示例使用文档标识为 `fixture-document` 的完整 Yjs v1 更新 `shared.bin`。请使用实际文档标识和独立的客户端编号。

```sh
koffice collab join word.json --artifact-id fixture-document --kind document \
  --actor-id editor --operation-id join-1 --mode edit --client-id 301 --input shared.bin --json
koffice collab read word.json --projection --json
koffice collab mutate word.json --artifact-id fixture-document --kind document \
  --actor-id editor --operation-id shade-1 --mode edit \
  --mutation '{"type":"document-set-page-color","pageColor":"#101828"}' --json
koffice collab mutate word.json --artifact-id fixture-document --kind document \
  --actor-id editor --operation-id track-1 --mode edit \
  --mutation '{"type":"document-set-track-changes","trackChanges":false}' --json
koffice collab read word.json --projection --json
```

最后一次读取的 `data.content.pageColor` 应为 `"#101828"`，`data.content.trackChanges` 应为 `false`。设置修订开关不会接受或拒绝已有修订。

| 修改对象 | 必填值 | 清除后的读取结果 |
|---|---|---|
| `document-set-page-color` | `pageColor` 字符串，原样保存，空串也有效 | `null` |
| `document-set-track-changes` | `trackChanges` 布尔值，显式开启或关闭 | `null` |

## 清除和同步

清除时只传操作类型，不传颜色或布尔值。清除后副本不再指定该选项。

```sh
koffice collab mutate word.json --artifact-id fixture-document --kind document \
  --actor-id editor --operation-id reset-shade --mode edit \
  --mutation '{"type":"document-clear-page-color"}' --json
koffice collab mutate word.json --artifact-id fixture-document --kind document \
  --actor-id editor --operation-id reset-track --mode edit \
  --mutation '{"type":"document-clear-track-changes"}' --json
koffice collab read word.json --projection --json
koffice collab diff word.json --output updated.bin --json
```

重复设置相同的值或清除已缺失的选项会得到 `stateChanged: false`。清除已有值会产生删除记录，状态向量仍可能保持不变。同步时仍要将 `diff` 输出交给接收方 `apply`，再检查接收方的投影。每个新操作使用新的 `operationId`，重试同一请求时复用原编号。

MCP 客户端通过 `office_collaboration_read` 的 `projection: true` 读取这两项，通过 `office_collaboration_mutate` 的 `mutation` 提交表中设置或清除请求。可使用 `ifStateVectorBase64` 检查写入前的状态向量。设置操作不改变插入点，回执不含 `caret`。每个副本的并发写入限制见[协作说明](collaboration.md)。

可执行 `python3 -B scripts/test_aster_collab_settings.py --cli path/to/koffice-cli --aster path/to/aster-office`，验证双端并发修改、增量交换、拒写及完整重开。
