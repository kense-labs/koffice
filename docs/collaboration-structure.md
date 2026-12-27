# 在协作副本中编辑 Word 结构

先用 `koffice collab read STORE --projection --json` 读取 `content.paragraphs`，核对 `paragraphId`、`textId`、`text` 和 `containerPath`。段落顺序会随其他人的编辑变化。写入时使用共享标识，并把读到的 `stateVector` 作为 `--if-state-vector`。表格行和节还有各自的标识，需要从共享文档取得。不要从段落序号推算。

以下示例使用 Aster 的嵌套表格测试数据。`complex.bin` 是文档 `fixture-complex-document` 已初始化的 Yjs v1 更新。示例中的标识只对这个样本有效。会话身份为 `writer`，模式为 `edit`。对接宿主时，用 `koffice schema collab mutate --json` 检查所选操作的字段。

```sh
koffice collab join draft.store --input complex.bin --artifact-id fixture-complex-document \
  --kind document --mode edit --actor-id writer --operation-id join --json
koffice collab read draft.store --projection --json
koffice collab find draft.store --find Nested --limit 5 --json
```

样本中两段含有 `Nested`。第一段为 `Nested target`，位于内层表格的单元格，段落标识为 `00000311`。在它的同一容器内插入新段落，再核对新身份与原文后删除。

```sh
koffice collab mutate draft.store --kind document --artifact-id fixture-complex-document \
  --mode edit --actor-id writer --operation-id insert \
  --mutation '{"type":"document-insert-paragraph","anchorParagraphId":"00000311","position":"after","paragraphId":"00000340","textId":"00000341","text":"追加 🌏"}' --json
koffice collab read draft.store --projection --json
koffice collab mutate draft.store --kind document --artifact-id fixture-complex-document \
  --mode edit --actor-id writer --operation-id remove \
  --mutation '{"type":"document-delete-paragraph","paragraphId":"00000340","expectedTextId":"00000341","expectedText":"追加 🌏"}' --json
koffice collab read draft.store --projection --json
```

## 结构操作的前置条件

所有插入都指定 `position` 为 `before` 或 `after`，并提供新段落的 `paragraphId`、`textId` 和 `text`。新段落可以为空。删除时提供目标的 `paragraphId`、`expectedTextId` 和完整的 `expectedText`。

| 容器 | 插入操作与额外字段 | 删除操作与额外字段 |
| --- | --- | --- |
| 段落 | `document-insert-paragraph` 用 `anchorParagraphId` 定位相邻段落 | `document-delete-paragraph` |
| 列表项 | `document-insert-list-item` 用 `anchorParagraphId` 和 `expectedTextId` 核对锚点项的首段 | `document-delete-list-item` |
| 表格行 | `document-insert-table-row` 核对 `anchorRowId` 和 `expectedRowTextId`，传入新行 `rowId`、`rowTextId` | `document-delete-table-row` 还需 `rowId` 和 `expectedRowTextId` |
| 节 | `document-insert-section` 用 `anchorSectionId`、`expectedParagraphId` 和 `expectedTextId` 核对锚点节内的段落，传入新 `sectionId` | `document-delete-section` 还需 `sectionId` |

- 段落和表格行的身份与文本标识都是 8 位大写十六进制数，范围为 `00000001` 至 `7FFFFFFF`。节标识由 1 至 128 个 ASCII 字母、数字、连字符或下划线组成，首位须为字母或数字。
- 表格行插入创建一个单元格和一个段落。删除行时，行内只能有一个单元格，且其中只有一个普通段落。删除列表项或节时也要确认仅含目标段落。内联对象、审阅标记、容器所需的最后一个子项都可能阻止删除。
- 插入、删除或替换文本后，祖先表格行的文本标识可能改变。同一次替换改动了几段嵌套文字时，每层受影响的表格行只更新一次。操作前重读身份和前置条件。
- `mutation_identity_conflict` 表示标识冲突，`mutation_match_conflict` 表示原文或修订标识过期，`mutation_target_missing` 表示锚点不存在，`mutation_structure_conflict` 表示结构不允许该编辑。错误码均带 `office.collaboration.` 前缀。被拒绝后不要删除原有校验条件直接重试。

## 双端验证

`python3 -B scripts/test_aster_collab_structure.py` 使用 Aster 的复杂文档样本，在两端依次插入、删除和替换，并交换增量。测试核对投影、状态向量、过期标识拒绝、错误后的原始副本和再次打开的内容。[批注与修订](collaboration-document.md)及[页面设置](collaboration-settings.md)使用同一个副本。
