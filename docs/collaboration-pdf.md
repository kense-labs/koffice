# PDF 协作副本

用 `koffice collab` 编辑共享表单与批注，提交和决定审核提案。输入文件是已初始化的 Yjs v1 完整更新。操作写入本地协作副本，原始 PDF 字节保持不变。

## 读取与查找

假设 `shared.bin` 属于文档 `fixture-pdf`，使用 `aster.office` 命名空间，并且字段 `Applicant.Name` 的当前值为 `Ada`。为本次加入指定独立的客户端编号。

```sh
koffice collab join local.json --input shared.bin \
  --artifact-id fixture-pdf --kind pdf --mode edit --actor-id editor \
  --actor-kind agent --client-id 185 --operation-id join-1 --json
koffice collab read local.json --projection --json
koffice collab find local.json --find Ada --limit 10 --json
```

`data.content` 给出 `pageCount`、表单字段 `formFields` 和未删除的批注 `annotations`。表单项包含完整字段名 `fieldId` 和字符串 `value`。批注项包含 `annotationId`、从 0 开始的 `pageIndex`、`annotationType`、`source` 及嵌套的 `annotation`。MCP 客户端可对 `office_collaboration_read` 传入 `projection: true`。

查找先按共享顺序扫描表单值，再扫描类型为 3 的 FreeText 批注内容。每项只返回首个匹配，区分大小写。PDF 正文、表单名称与其他类型批注不参与查找。每个 `data.result.matches` 条目的 `occurrence` 从 1 开始，`indexUtf16` 从 0 开始。分页上限 `--limit` 为 1 到 200。检查 `truncated` 确认是否省略命中，`matchCount` 最多计 4096 项。

## 写入与同步

编辑需要 `edit` 权限。用 `pdf-set-form-value` 指定完整字段名、当前值和新值。每次新操作使用独立的操作编号。

```sh
koffice collab mutate local.json --artifact-id fixture-pdf --kind pdf \
  --mode edit --actor-id editor --operation-id set-1 \
  --mutation '{"type":"pdf-set-form-value","fieldId":"Applicant.Name","expectedValue":"Ada","value":"甲🌟Ada Ada"}' --json
koffice collab find local.json --find Ada --limit 10 --json
koffice collab mutate local.json --artifact-id fixture-pdf --kind pdf \
  --mode edit --actor-id editor --operation-id set-2 \
  --mutation '{"type":"pdf-set-form-value","fieldId":"Applicant.Name","expectedValue":"甲🌟Ada Ada","search":"Ada","indexUtf16":3,"value":"乙"}' --json
koffice collab read local.json --projection --json
koffice collab diff local.json --output updated.bin --json
```

第二次更新后字段值为 `甲🌟乙 Ada`。`甲` 占一个 UTF-16 码元，`🌟` 占两个。替换局部文字时同时提供非空 `search` 与 `indexUtf16`，也要传入整个字段的 `expectedValue`。若旧值或命中位置已变化，命令返回 `office.collaboration.mutation_match_conflict` 并保留原副本，请重新读取后决定如何编辑。

- 新字段的 `expectedValue` 必须是空字符串。字段名长度为 1 到 512 个 UTF-16 码元，首尾不允许空白。将 `value` 设为空字符串会保留字段。
- `diff` 默认导出完整更新。如需增量，传入接收端读到的 `--state-vector`，接收端再用 `collab apply` 导入。增量依赖接收端已有的历史。

## 创建、修改和删除批注

这些例子接着上面的副本操作，假定第 1 页存在且 `note-A` 尚未用过。新批注的 `annotation.id` 和 `pageIndex` 要和外层一致，支持数字类型 3、9、10、12、15。

```sh
koffice collab mutate local.json --artifact-id fixture-pdf --kind pdf \
  --mode edit --actor-id editor --operation-id add-note \
  --mutation '{"type":"pdf-create-annotation","annotationId":"note-A","pageIndex":0,"annotation":{"id":"note-A","type":3,"pageIndex":0,"contents":"🌟待审"}}' --json
koffice collab mutate local.json --artifact-id fixture-pdf --kind pdf \
  --mode edit --actor-id editor --operation-id edit-note \
  --mutation '{"type":"pdf-update-annotation","annotationId":"note-A","expectedAnnotation":{"id":"note-A","type":3,"pageIndex":0,"contents":"🌟待审"},"nextAnnotation":{"id":"note-A","type":3,"pageIndex":0,"contents":"已审"},"search":"待审","indexUtf16":2}' --json
koffice collab mutate local.json --artifact-id fixture-pdf --kind pdf \
  --mode edit --actor-id editor --operation-id delete-note \
  --mutation '{"type":"pdf-delete-annotation","annotationId":"note-A","expectedSource":"created","expectedPageIndex":0,"expectedType":3}' --json
```

- 更新时从最近读到的 `annotation` 复制出 `expectedAnnotation` 和 `nextAnnotation`，仅修改后者的目标属性。对象逐层合并，不同属性的并发编辑可以共存。数组整体替换。省略旧属性表示删除它。若同一属性的当前值与旧值和新值均不同，更新因冲突失败。
- 仅 FreeText 支持局部文字替换。上例中 `nextAnnotation.contents` 为替换片段，结果是 `🌟已审`。同时省略 `search` 和 `indexUtf16` 则提交完整内容。
- 删除时按读取结果指定来源 `base` 或 `created`、页码和类型。删除标记会同步到其他副本，重复创建相同记录不会恢复已删除的批注。

## 申请涂黑和页面调整

以下变更仅写入审核记录。批准后源 PDF 的页面、可读文字和原始字节仍保留，不能据此对外发布含敏感信息的 PDF。共享投影展示表单和批注，不列出提案与决定。此处未实现签名和成品 PDF 导出。

```sh
koffice collab mutate local.json --artifact-id fixture-pdf --kind pdf \
  --mode edit --actor-id editor --operation-id redact \
  --mutation '{"type":"pdf-propose-redaction","proposalId":"A","pageIndex":0,"rects":[{"left":20,"top":10,"right":80,"bottom":32}],"reason":"姓名","proposedAt":"2026-04-01T00:00:00.000Z"}' --json
koffice collab mutate local.json --artifact-id fixture-pdf --kind pdf \
  --mode edit --actor-id editor --operation-id decide \
  --mutation '{"type":"pdf-decide-review","decisionId":"D","targetKind":"redaction","targetId":"A","decision":"approve","createdAt":"2026-04-01T00:02:00.000Z"}' --json
```

涂黑提案可附 `reason` 和 `text`，矩形数量为 1 到 10000，宽高必须为正。其他提案改用 `pageOperationId`、`proposedAt` 和下表的参数。所有页码均从 0 开始，以不可变的源文件为准。

| 操作 | 页码与限制 |
| --- | --- |
| `pdf-propose-page-rotation` | `pageIndices` 不为空且无重复，`degrees` 为顺时针 90、180 或 270 |
| `pdf-propose-page-deletion` | `pageIndices` 不为空且无重复，至少保留一页 |
| `pdf-propose-page-reorder` | `pageOrder` 必须恰好列出所有页一次 |

决定中的 `targetKind` 指定 `redaction` 或 `page-operation`，`targetId` 指向对应提案。每个提案只能决定一次，`decision` 为 `approve` 或 `reject`。时间戳使用带三位毫秒的 UTC 时间。提交者由副本身份确定。同类记录以相同编号和内容重复提交不会新增记录，不同内容则报告冲突。

## 双端核验

运行 `python3 -B scripts/test_aster_collab_pdf.py --cli path/to/koffice-cli --aster path/to/aster-office`。脚本从锁定的 Aster 提交读取 `crates/office/crates/core/src/collaboration/tests/pdf.rs` 内的浏览器更新，校验样本摘要后，只在临时副本中把旧的 `a3s.office` 根名和协议名更新为 `aster.office`。脚本无需外部 Yjs 环境，验证 CLI 和 MCP 跨端增量、批注读回、提案及决定去重、错误时磁盘内容不变及完整副本重开。
