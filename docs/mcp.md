# 通过 MCP 操作本地文档

运行 `koffice mcp`，通过标准输入输出收发 JSON-RPC。每行一条 UTF-8 消息。一次会话中的请求使用同一个服务进程，每次请求都应等待对应 `id` 的结果。服务退出时，尚未保存的编辑会丢失。应用内受限 SDK 的工具范围和权限由宿主决定。

## 查看工具并保存副本

在空目录中运行。前两条消息完成握手，第三条列出 23 个工具。示例随后创建文档、在内存中加入段落、查找文字、保存副本并关闭会话。

```jsonl
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"local-editor","version":"1"}}}
{"jsonrpc":"2.0","method":"notifications/initialized"}
{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}
{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"office_create","arguments":{"session":"draft","file":"blank.docx"}}}
{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"office_apply_batch","arguments":{"session":"draft","mutations":[{"operation":"add-paragraph","parent":"/body","text":"本季预算"}]}}}
{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"office_find","arguments":{"session":"draft","find":"预算","mode":"literal","limit":1}}}
{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"office_save","arguments":{"session":"draft","output":"report.docx"}}}
{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"office_close","arguments":{"session":"draft"}}}
```

读取 `result.structuredContent`，旧客户端也能解析 `result.content[0].text` 中的同一份 JSON。第 4 次请求返回 `atomic: true`、`persisted: false` 和 `result.applied: 1`。第 5 次请求的 `result.matchCount` 应为 1。第 6 次请求的 `document.revision.sha256` 对应 `report.docx` 的文件字节。`blank.docx` 仍为空白文档。

### 校验文件和会话

同一进程最多打开 64 个文档会话。会话 ID 使用 1 至 128 个 ASCII 字母、数字、短横线或下划线。使用相同 ID、同一文件和相同只读选项重复打开时，返回已有会话，包括尚未保存的修改。文件路径可使用相对或绝对形式。请按 `session` 查找列表中的文档。

用 `revision.sha256` 核对写入磁盘的文件，用会话对象的 `contentSha256` 核对当前内存中的包内容。为兼容已有 KOffice 脚本，`office_validate` 的 `contentSha256` 仍是整个文件的哈希。它的 `packageSha256` 才对应 OOXML 会话的内容哈希。

## 生成调用参数

- 从 `tools/list` 的 `inputSchema` 读取必填字段、参数类型、枚举和嵌套定义。布尔值使用 JSON 的 `true`、`false`。省略不用的可选参数。
- `office_get` 的 `depth` 允许 0 至 64。`office_query` 的 `limit` 允许 1 至 1000。`office_find` 必须指定 `literal` 或 `regex`，最多返回 200 个匹配。
- `office_view` 支持 `text`、`outline`、`stats`、`annotated`、`issues`、`html`、`svg` 和 `screenshot`。仅 `annotated` 和 `issues` 接受 `limit`，范围为 1 至 1000。仅 `issues` 接受 `issueType`。截图使用本地字体和渲染器，需要指定新的 PNG 文件路径，可设置 1 至 120000 毫秒的超时，其他视图不接受 `output` 和 `timeoutMs`。
- `office_apply_batch` 接受 1 至 4096 条操作。每条操作都使用 `operation`，同一批出现错误时整个批次回滚。使用 `inputSchema.definitions.OfficeMutation.oneOf` 选择参数结构。文件类型及目标路径仍会限制具体操作。MCP 的 `add-image.image` 用 `dataBase64` 传图片。命令行文件输入以 `koffice schema batch --json` 为准。
- `office_open` 的 `readOnly: true` 禁止编辑和保存。`office_save` 省略 `output` 时原地保存，发现外部修改时会返回 `use.office.revision_mismatch`，已编辑的内容仍保留在会话中。即使设定 `overwrite: true`，指定原文件路径也不能绕过版本检查。若需要保留双方的修改，请另存到新文件。另存成功后会话指向新文件。覆盖另一个已有目标需要显式 `overwrite: true`。`office_close` 在有未保存修改时需要先保存，或明确传 `discard: true`。
- `office_collaboration_inspect` 可核对身份、初始化信息和文档状态摘要。调用 `office_collaboration_read` 时传 `projection: true` 取得[五种格式的结构化内容](collaboration.md#读取结构化副本)，包括 `stateVectorBase64`。默认读取保持 `content` 为字符串。
- `office_collaboration_mutate` 使用 `tools/list` 中 `inputSchema.properties.mutation.oneOf` 声明的变更类型。传入副本身份、模式和唯一的 `operationId`，用 `ifStateVectorBase64` 检查前置状态。重试保留相同的前置向量和原请求。`stateChanged: false` 表示没有新编辑事件。写入后再读取投影，按新标识核对目标对象和结果。
- `office_collaboration_events` 的 `afterSequence` 默认是当前序号。`limit` 允许 1 至 256。历史已压缩的副本只有一个最新快照，落后时返回一条 `reset` 和空的 `updates`。传入 `includeUpdates: true` 可获得 `reset.updateBase64`。只有处理成功后才保存 `cursorSequence`。

会话错误中的 `causeCode` 用于标识对应的 Aster 错误。KOffice 保留 `use.office.session_immutable`、`use.office.session_not_found` 和 `use.office.revision_mismatch` 作为兼容错误码。

参数无效时检查 JSON-RPC 的 `error`。工具执行失败时检查 `result.isError` 和结构化结果的 `code`。批量错误可从 `details.index` 获取从 0 开始的失败位置，类型错误的明细位于 `error.data.details`。遇到过期状态应重新读取内容并核对修改，再决定是否重试。
