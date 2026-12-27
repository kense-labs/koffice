# Word 文档协作副本

`koffice collab` 可以在独立进程间交换文档编辑、批注和修订建议。输入为已初始化的 Yjs v1 完整更新。操作写入本地副本，原始 DOCX 文件保持不变。

## 读取和定位

以下示例假设 `shared.bin` 属于 `fixture-document`，使用 `aster.office` 命名空间，首段为 `Hello 😀 world`。每个副本分配独立的客户端编号。首次加入选择所需的模式。

```sh
koffice collab join editor.json --input shared.bin --artifact-id fixture-document \
  --kind document --mode edit --actor-id editor --client-id 185 --operation-id join-editor --json
koffice collab read editor.json --projection --json
koffice collab find editor.json --find '😀' --limit 10 --json
```

读取结果的 `data.content` 包含纯文本、按文档顺序排列的段落、批注及回复、活动建议、审阅决定、页面颜色和修订开关。MCP 调用 `office_collaboration_read` 时传 `projection: true`。段落的 `containerPath` 是从外到内的容器名称。段落、标题和题注均参与投影，`replaceable` 描述整段替换能力。

`data.result.matches` 中的 `occurrence` 从 1 开始，`indexUtf16` 是当前文本节点内从 0 开始的 UTF-16 位置。查找区分大小写，在单个 XML 文本节点内可跨格式片段匹配，多个文本节点分别计数。读取 `truncated` 判断本页是否完整。例中的表情位于 6，占两个 UTF-16 单位，`world` 位于 9。

## 文本编辑

把刚读到的定位字段及预期文本传回编辑命令。若定位已过期，重新读取并判断是否继续。相同操作重试沿用原操作编号，新操作使用新编号。

```sh
koffice collab mutate editor.json --artifact-id fixture-document --kind document \
  --mode edit --actor-id editor --operation-id splice-1 \
  --mutation '{"type":"document-splice","paragraphId":"00000001","textId":"00000002","indexUtf16":6,"deleteUtf16":2,"expectedSlice":"😀","insert":"甲🌟"}' --json
koffice collab read editor.json --projection --json
koffice collab diff editor.json --output checkpoint.bin --json
```

此例的光标移动到 9，`textId` 保持原值。KOffice 的 MCP 也支持 `document-splice`，参考 Aster 版本仅在 CLI 支持此操作。`document-replace-text` 可指定 `search`、`replacement`、`expectedMatches`，并可用 `occurrence` 及查找结果中的身份和偏移锁定命中。`document-replace-paragraph` 使用 `paragraphId`、`expectedTextId`、`expectedText` 和 `replacement`。这两种替换实际改变文字后会更新相应的 Word 文本标识。

涉及列表、嵌套表格或节时，先核对[结构编辑的锚点与保护条件](collaboration-structure.md)。

## 批注和修订

在另一个副本上对原始段落提出修改。时间戳使用 UTC，保留三位毫秒。建议替换时同时指定删除和插入的独立标识。纯插入或纯删除时只提供相应的一项。

```sh
koffice collab join review.json --input shared.bin --artifact-id fixture-document \
  --kind document --mode suggest --actor-id reviewer --client-id 186 --operation-id join-review --json
koffice collab mutate review.json --artifact-id fixture-document --kind document \
  --mode suggest --actor-id reviewer --operation-id suggest-1 \
  --mutation '{"type":"document-suggestion-create","paragraphId":"00000001","expectedTextId":"00000002","startUtf16":6,"endUtf16":8,"expectedText":"😀","replacement":"地球🌟","deletionId":"old","insertionId":"new","author":"审阅者","createdAt":"2026-08-17T10:00:00.000Z"}' --json
koffice collab read review.json --projection --json
koffice collab diff review.json --output review.bin --json
```

`suggest` 模式创建建议。投影保留被建议删除的文字和新插入的文字，并分别返回建议的作者、时间和位置。将更新应用到基于同一原文的编辑副本，在 `edit` 模式使用 `document-suggestion-decide`。传入 `decision`（`accept` 或 `reject`）、`decidedBy`、`decidedAt` 与 `suggestions` 数组。每条建议沿用读回的 `id`、`kind`，将 `actorId`、`author`、`createdAt` 和 `text` 分别填入 `expectedActorId`、`expectedAuthor`、`expectedCreatedAt`、`expectedText`。任一不符会拒绝整个批次。成功后可在 `changeDecisions` 中读取审阅记录。

`comment` 和 `edit` 模式可用 `document-comment-create` 创建批注。使用与建议相同的段落、文本、范围、作者及时间字段，另传 `commentId` 和批注正文 `text`。`document-comment-reply` 以批注标识、`replyId`、作者、时间及正文追加回复。`document-comment-set-resolved` 接受 `commentId` 和布尔值 `resolved`。`document-comment-delete` 传入 `replyId` 时仅删除该回复，省略时删除整个批注。批注模式只能删除自己的记录。旧版简短的 `type`、`text` 和可选 `id` 形式继续使用本地提案接口，不能用它定位共享段落。

在已审阅的段落内普通编辑时，修改范围首字符的标记会作用于替换文本。替换带批注的文本会改变批注锚点，跨越完整批注的替换可能使其脱离正文，此时 `detached` 为真，`anchors` 为空。编辑活动建议中的文字会改变决定所需的 `expectedText`，提交审阅决定前请重新读取。

## 跨端验证

运行 `python3 -B scripts/test_aster_collab_document.py --cli target/bin/koffice-cli`。脚本从固定版本的 Aster 读取浏览器样本，校验摘要后仅在临时副本中把旧命名空间和协议前缀从 `a3s.office` 迁移到 `aster.office`。脚本在双方之间交换真实增量并检查重新打开后的投影、失效保护及 MCP 行为。测试不需要安装 Yjs。
