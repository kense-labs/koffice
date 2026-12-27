# 协作演示文稿的查找与编辑

用 `koffice collab` 处理已初始化的 Yjs v1 演示副本。下面的 `shared.bin` 是完整协作更新，文档标识为 `fixture-presentation`。编辑普通 PPTX 文件可使用 `koffice get` 和 `koffice set`。协作副本的修改不会写回原始 PPTX。

```sh
koffice collab join deck.json --input shared.bin \
  --artifact-id fixture-presentation --kind presentation --mode edit \
  --actor-id editor --client-id 185 --operation-id join-1 --json
koffice collab read deck.json --projection --json
koffice collab find deck.json --find 测试 --limit 10 --json
```

在 `data.content.containers` 中按幻灯片、母版、版式的顺序读取场景，每个容器内的 `elements` 按共享层叠顺序排列。元素 ID 在不同容器中可能相同。定位时应一起使用 `containerKind`、`containerId` 和 `elementId`。

查找只检查活动元素的 `text`，逐项精确匹配，不重叠。每个命中的 `occurrence` 从 1 开始，`indexUtf16` 是元素内从 0 开始的 UTF-16 偏移。例如「🌟测试测试」中两次「测试」的偏移为 2 和 4。列表长度由 `--limit` 控制，范围为 1 到 200。`data.result.matchCount` 最多计 4096 次，`truncated` 表示列表未列完。实际超过 4096 次时会拒绝替换。

## 只替换查找到的那一处

以下示例假设查到 6 处「测试」，第 4 处是母版 `master-1` 的 `title` 元素中的第二次命中。使用自己的查找结果替换示例参数。

```sh
koffice collab mutate deck.json --actor-id editor --operation-id replace-1 \
  --artifact-id fixture-presentation --kind presentation --mode edit \
  --mutation '{"type":"presentation-replace-text","search":"测试","replacement":"标题✨","expectedMatches":6,"occurrence":4,"containerKind":"master","containerId":"master-1","elementId":"title","indexUtf16":4}' --json
```

`expectedMatches` 必须与总命中数一致。省略 `occurrence` 会替换全部命中。指定任何位置或身份字段时，必须提供 `occurrence` 或确认只有一次命中。总数或锚点过期时返回 `office.collaboration.mutation_match_conflict`，请重新查找。

## 按元素内的范围编辑

接续上例，母版标题现在为「🌟测试标题✨」。将偏移 2 处的两个 UTF-16 码元替换成「正文」，再读回并导出完整更新。

```sh
koffice collab mutate deck.json --actor-id editor --operation-id splice-1 \
  --artifact-id fixture-presentation --kind presentation --mode edit \
  --mutation '{"type":"presentation-splice","containerKind":"master","containerId":"master-1","elementId":"title","indexUtf16":2,"deleteUtf16":2,"expectedSlice":"测试","insert":"正文"}' --json
koffice collab read deck.json --projection --json
koffice collab diff deck.json --output updated.bin --json
```

`expectedSlice` 必须与原有片段一致，插入时传空串并设 `deleteUtf16` 为 0。边界不能拆开代理对。首次局部编辑创建共享文本，之后读取和替换都以它为准。回执的 `caret.indexUtf16` 指向插入内容之后。操作不会重建元素或改变它的位置、样式与其他属性。

## 编辑元素与调整顺序

使用 `koffice schema collab mutate --json` 查看字段。下列操作共用上例的 `collab mutate` 和 `--mutation`。除移动整页外，操作对象都以 `containerKind`、`containerId` 定位。`containerKind` 可选 `slide`、`master` 或 `layout`。

| 操作类型 | 操作对象与冲突处理 |
|---|---|
| `presentation-create-element` | 提交完整的 `element`。默认追加到末尾，传入 `afterElementId` 可插入指定元素之后。创建时为 ID 和类型记录身份信息。 |
| `presentation-update-element` | 提交 `elementId`、原始 `expectedElement` 和修改后的 `nextElement`。只改动前后不同的顶层字段。并发调整位置与填色可以合并，同一字段变成第三个值时拒绝写入。ID 和类型不可修改。 |
| `presentation-delete-element` | 提交完整的 `expectedElement`，从中读取 ID。原内容必须仍一致。删除后保留身份记录，禁止重用 ID。 |
| `presentation-move-element` | 提交 `elementId`、原前驱 `expectedAfterElementId`、目标前驱 `afterElementId`。到达目标位置后重复移动不会再改写。 |
| `presentation-move-slide` | 提交 `slideId`、原前驱 `expectedAfterSlideId`、目标前驱 `afterSlideId`。原前驱已变时拒绝写入。 |
| `presentation-set-group` | `members` 接受 1 到 64 个不同元素。每项含 `elementId`、`expectedGroupIds`、`nextGroupIds`。组路径从外到内最多 8 层，空数组表示无组。任一路径过期会取消整次修改。 |
| `presentation-set-background` | `expectedBackground` 和 `nextBackground` 表示原背景和新背景。空缺或 `null` 表示没有设置。当前投影不显示背景，请使用另行确认的旧值。 |

移动操作的前驱字段省略或设为 `null` 表示首位。更新和删除使用投影中 `elements[i].element` 的完整值，保留样式及自定义字段。以下示例向 `slide-1` 添加形状并置于 `title` 后面。

```sh
koffice collab mutate deck.json --actor-id editor --operation-id box-1 \
  --artifact-id fixture-presentation --kind presentation --mode edit \
  --mutation '{"type":"presentation-create-element","containerKind":"slide","containerId":"slide-1","afterElementId":"title","element":{"id":"box","type":"shape","text":"复核","x":10,"y":12.5,"width":30,"height":18,"fontSize":14,"bold":true,"align":"center","color":"#172033","fill":"#F8FAFC"}}' --json
koffice collab read deck.json --projection --json
```

## AI 客户端与边界

MCP 使用 `office_collaboration_read` 的 `projection: true`、`office_collaboration_find` 的 `find` 和 `limit`。把同一份修改对象传给 `office_collaboration_mutate` 的 `mutation`，可用读取所得的 `stateVectorBase64` 作为 `ifStateVectorBase64`。重试同一提交时保留操作 ID，更改内容时换用新 ID。增量同步与本地副本的写入约束见[协作说明](collaboration.md)。

本地对照的 Aster 命令行支持 `presentation-splice`，其 MCP 对同一请求返回 `-32602`。KOffice 的两个入口都支持该操作。需要两端 MCP 都能直接提交的请求时，使用 `presentation-replace-text`。

当前协作接口可以调整整页顺序，尚未提供整页的创建和删除。共享文本含不支持的嵌入节点时会拒绝操作。超出单元素大小、整体更新大小或遍历预算的场景也可能被拒绝。

执行 `python3 -B scripts/test_aster_collab_presentation.py --cli path/to/koffice-cli --aster path/to/aster-office` 可用临时生成的演示副本验证双向增量交换、拒写、重复提交和完整重开。
