# 桌面协作

## 在同一台 Mac 上试用

在仓库根目录运行以下命令。第二条命令会启动一个本机服务和两个原生窗口，它们分别以所有者和编辑者身份加入同一房间。启动脚本只负责准备临时目录、生成演示凭据和管理进程。协作服务和客户端都由 KOffice 二进制实现。

```sh
just build
just demo-collaboration
```

运行 `just demo-collaboration-tls` 可在本机试用 TLS 协作。两扇窗口将分别下载原件并加入。也可以传入自己的文件。演示在 `target/room-*` 下建立基准文件和两份副本。不要把此目录纳入版本控制，目录内有原文、明文成员凭据、操作历史和导出的文档。

```sh
python3 scripts/demo_collaboration.py verification/fixtures/xlsx/sheet_01.xlsx
```

1. 将两扇窗口移到并排位置。状态栏显示身份、角色、版本和最近在线的成员。客户端约每 500 毫秒拉取一次，成员最后一次请求超过 10 秒后会从在线名单中移除。
2. 对 DOCX，点击已有正文定位光标。按住 Shift 点击同一段内另一处或使用 Shift 和左右方向键选择文字，再输入替换内容。选中后用 Cmd+B、Cmd+I、Cmd+U、Cmd+Shift+X 切换粗体、斜体、下划线和删除线，或点击功能区对应图标。Cmd+C、Cmd+X、Cmd+V 操作纯文本。Cmd+F 打开查找，按回车查找下一处。用 Tab 切到第二栏，回车执行全部替换。Ctrl 或 Cmd 加 Option/Alt 和 M 打开批注输入框。回车发布，在另一窗口的“审阅”中点击线程，输入回复并解决。未定位段落时，正文输入追加段落，批注锚定第一段。
3. 对 XLSX，切换到所需工作表，点单元格输入文本、数字或公式。Shift 加方向键或 Shift 点击扩选。Cmd+C、Cmd+X、Cmd+V 使用制表符分列、换行分行。选中单列时用 Cmd+D 从首格向下填充，单行时用 Cmd+R 向右填充。退格清空选区。两个客户端可编辑不同单元格。发生冲突时先确认最新内容，再按需重新输入。对 PPTX 可新增幻灯片和文本。单击幻灯片下方的备注框，输入会追加到备注末尾，回车换行，退格按字素删除，Esc 离开。Markdown 支持追加，PDF 支持批注和页面旋转。各格式仅同步已接入工作区的命令。
4. 协作操作经服务端写入日志后才会确认。Cmd+S 将当前版本导出到各自的本地副本。两扇窗口都关闭后，演示服务退出。基准、日志、成员文件和本地副本保留在终端打印的目录中。再次运行演示会生成新的独立房间。

## 独立协作服务

`just build` 提供 `target/bin/koffice-server`，同一服务也位于 SDK 的 `bin` 目录。在下文服务端命令中可将 `target/bin/koffice` 换为 `target/bin/koffice-server`。请将成员文件权限设为 0600。服务停止后可用相同原件和日志执行只读检查。

```sh
target/bin/koffice-server --status --open "$roomdir/base.docx" \
  --serve-room "$roomdir/room.log" --members "$roomdir/members.json"
```

如需独立分发给本机集成团队，先运行 `just sdk-build`，准备本地 PostgreSQL 16 和 [MinIO 测试镜像](../deploy/s3/README.md)，再运行 `just server-package`。打包器从临时目录启动解压后的服务并验证 TLS、重启和批次审批，另行联调包内数据库客户端、迁移和 S3 对象客户端。参见[离线试用说明](../deploy/preview.md)。单机房间使用文件日志，PostgreSQL 和 S3 适配器独立运行。尚无多节点故障转移。

## 启动与重连

`--serve-room` 后跟操作日志路径。首次运行生成日志，重启时使用同一原件和日志。每次指定一个尚不存在的 `--port-file`。端口 0 由操作系统分配。下面的示例在演示目录内重开房间，先在终端中将 `roomdir` 设为演示打印的目录。

```sh
target/bin/koffice --open "$roomdir/base.docx" --serve-room "$roomdir/room.log" \
  --members "$roomdir/members.json" --room-port 0 --port-file "$roomdir/restart.port"
```

在第二个终端设置相同的 `roomdir`，用未改动的基准副本重新加入。以下命令读取演示目录已有的第一个成员令牌，只向客户端进程传递。其他文件类型按实际后缀替换 `.docx`。

```sh
clientdir=$(mktemp -d)
cp "$roomdir/base.docx" "$clientdir/client.docx"
KOFFICE_ROOM_TOKEN="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[0]["token"])' "$roomdir/members.json")" \
  target/bin/koffice --open "$clientdir/client.docx" --room-port "$(cat "$roomdir/restart.port")" --gui
```

每次连接只允许一个文档。客户端以文件类型和原始字节摘要核对基准，已导出的编辑版无法作为新客户端基准。客户端保存会拒绝覆盖服务端原件。默认服务仅监听 `127.0.0.1`，明文模式只能用于本机。为避免两个服务同时写同一日志，另持有一个由日志路径决定的本地 UDP 端口，进程退出时由操作系统回收。端口冲突会报告 `journal_busy`。不要将房间暴露到公网或将成员文件放进共享目录。

## 在受信任的局域网中试用 TLS 房间

在服务端使用一个新的身份目录。以下命令复用上文的演示目录。将示例 IP 改成服务器自己的局域网 IPv4 地址。服务名也可以是指向该地址的 DNS 名，监听地址仍需填写 IPv4。关掉同一份日志的旧服务后再启动。命令行中的路径均以仓库根目录为起点。

```sh
addr=192.168.1.20
host="$addr"
target/bin/koffice --init-room-tls "$roomdir/tls" --room-host "$host"
target/bin/koffice --open "$roomdir/base.docx" --serve-room "$roomdir/room.log" \
  --members "$roomdir/members.json" --room-bind "$addr" --room-port 4488 \
  --room-tls "$roomdir/tls"
```

通过可信渠道将 `tls/ca.der` 和该成员自己的令牌交给对方。保管好服务端的 `server.key`、成员文件和日志。初始化只需执行一次，身份目录权限为 0700，私钥为 0600，证书有效期约一年。轮换时在新目录为同一主机重新初始化，再分发新的 `ca.der`。

在客户端将 `host` 设为签发证书时的名字或 IP，令牌放入仅本人可读的文件。下例假定令牌文件为一行文本。请使用与原件相同的扩展名。

```sh
host=192.168.1.20
clientdir=$(mktemp -d)
KOFFICE_ROOM_TOKEN="$(cat "$HOME/.koffice/member-token")" \
  target/bin/koffice --open "$clientdir/client.docx" --room-host "$host" \
  --room-ca "$HOME/.koffice/ca.der" --room-port 4488 --room-fetch --gui
```

`--room-fetch` 在认证后下载原件，校验文件类型和内容摘要，再同步版本。下载上限为 64 MiB，目标路径必须尚不存在。若已持有未改动的原件副本，省略此参数并指向该副本。传输使用 K 标准库的 [TLS 1.3](https://www.rfc-editor.org/rfc/rfc8446.html)，客户端依据提供的 CA 和[服务身份](https://www.rfc-editor.org/rfc/rfc9525.html)校验证书，失败即停止。现有实测覆盖同一台 Mac 上走回环接口的独立进程，跨设备、防火墙、不同网络条件和生产安全审计仍待验证。

## 权限与版本

成员配置为 UTF-8 JSON 数组，每项有 `actor`、`role`、`token`。成员名和令牌必须唯一，最多 64 人，恰好一名所有者。使用独立的高熵随机令牌，长度 16 到 128 字节，文件仅限当前账户读取。服务端依据令牌确定作者，忽略请求中自报的作者。服务端在每个请求开始时重读成员配置，操作重演后、写入前再次核实令牌和权限。在线名称列表最多显示 1,024 字节。成员配置上限不代表并发能力。变更角色、删除成员或轮换令牌会在下次请求生效。建议在同一私有目录准备校验过的新文件，再用原子重命名替换原配置。读取失败或配置不合法时拒绝访问，修正后可重试。撤销无法收回已下载的副本。

| 角色 | 允许的操作 |
| --- | --- |
| `view` | 同步、读取历史、保存个人副本 |
| `comment` | 以上权限，另加 DOCX 批注与回复、PDF 文本批注 |
| `edit` | 以上权限，另加内容编辑、解决和重新打开批注 |
| `owner` | 以上权限，另加恢复任一已有版本 |

可将操作数组传给客户端的 `--script`，用 `--output-state` 查看 `room.revision`、`room.versions`、成员和文档状态。下例要求基准第一段至少有一个字素。段落从 1 开始，选区按从 0 开始的字素计数，右端不包含在内。

```json
[
  {"action":"select_text","paragraph":1,"start":0,"end":1},
  {"action":"format_text","style":"bold","enabled":true,"operationId":"bold-1"},
  {"action":"type_text","text":"共","operationId":"edit-1"},
  {"action":"replace_all","find":"草稿","replace":"初稿","operationId":"edit-2"},
  {"action":"add_comment","paragraph":1,"text":"请核对这一段","operationId":"note-1"},
  {"action":"sync"},
  {"action":"save"}
]
```

- `format_text` 支持 `bold`、`italic`、`underline`、`strike`。省略 `enabled` 时切换整段选区的状态。文字按字素选区，格式保存在 OOXML 的直接字符属性中。
- 批注按照实际 DOCX 编号操作。可发送 `{"action":"reply_comment","id":1,"text":"已核对"}` 或 `{"action":"resolve_comment","id":1,"resolved":false}`。原有批注可能从 0 编号。
- 表格可发送 `{"action":"switch_sheet","name":"预算"}` 或 `{"action":"set_cell","sheetIndex":1,"row":2,"col":0,"number":"15"}`。工作表、行、列下标均从 0 开始。
- `{"action":"paste_range","row":0,"col":0,"text":"1\t2\n3\t4"}` 写入 A1:B2。`{"action":"fill_range","row":0,"col":2,"rows":2,"cols":1,"text":"=A1+$B$1"}` 写入 C1:C2。绝对引用保持原样，相对引用随填充位置平移。空字符串填充可清空区域。一次区域操作最多 1024 格、16 KiB 输入，在本地只占一个撤销步骤，在房间只生成一个版本。同一工作表上的过期写入与新改动有任何单元格相交都会被拒绝。
- 演示可发送 `{"action":"select_slide","index":0}` 和 `{"action":"set_notes","index":0,"text":"发言要点"}`。页号从 0 开始，`set_notes` 替换指定页的全部备注正文。已有备注超过 512 字节时，当前界面留空且拒绝覆盖，保留原始文件部件。
- 每次独立写入应使用新的操作编号。重试同一次写入时沿用相同成员、编号及内容，重复包不会再次写入。编号相同但内容不同的请求会被拒绝。传输失败时桌面端使用相同编号自动重试一次。若仍未收到响应，先检查同步结果。
- 在房间中禁用单机撤销与重做。点击状态栏的版本历史或按 Cmd+Shift+H，使用方向键、滚轮或单击选择历史版本。所有者点击恢复并再次确认，也可以按两次回车。Esc 取消确认或关闭。确认前若新版本到达，需要重新确认。所有者也可发送 `{"action":"restore_version","version":0}`，版本 0 代表原件。恢复会生成新版本，保留恢复前的分支。过期的同单元格、同段落、同页备注、全局替换、解决状态和恢复操作存在冲突时会拒绝提交。

## 边界

房间采用单机顺序提交，日志包含明文编辑记录。当前上限为 2048 个事件、4 MiB 日志，每个事件的文本最多 16 KiB，批注正文和部分编辑器字段上限为 256 字节。演讲者备注上限为 512 字节。每次写入会从原件重放并验证可导出性，大文件和长历史的交互延迟需要另外测量。真实跨设备互通、组织身份、离线冲突合并、远端选区和云备份仍待实现。桌面协议与 CLI/MCP 的 Yjs 通道分开。

使用 `just gate-collaboration` 复验。测试在临时目录启动独立服务与客户端，独立解析输出，验证证书及令牌拒绝、受控下载、实时权限变更、格式与区域编辑、幂等、版本恢复、源文件保护和断开后重启。使用 `just gate-native-e2e` 检查 AppKit 触发的四种文字格式、公式填充、历史恢复、批注落盘、正式应用重开，以及演讲者备注在两个窗口之间的自动同步。

## CLI 与 MCP 的 Yjs 副本

桌面房间和 Yjs 副本各自管理版本、身份与存储。首次 `collab create`、`collab join` 或 MCP `office_collaboration_create` 选择新路径。若创建或加入时丢失回执，用原操作编号和相同参数重试。已有副本的参与者、文档、类型、模式、命名空间及第一条操作须匹配；加入时还须提供相同的更新字节。通过后会继续使用已有副本，不重置内容。每个副本文件同时只应有一个写进程。

- 副本模式包括 `view`、`comment`、`suggest`、`edit`，创建时默认 `edit`。四种模式均可用本副本的身份接收更新、建立检查点和离开。创建批注和提出建议是两项独立权限。修改正文、审定和双向 WebSocket 同步要求编辑权限。
- 同一副本内的操作编号唯一。主体和操作编号各为 1 至 64 个 UTF-8 字节。重试时保留原主体、操作编号、载荷和前置向量。新回执会核对载荷与原前置向量，向量中的客户端顺序可以变化。已提交操作可以在后续更新或检查点之后重放。旧版二进制同步回执的摘要只记录动作和载荷，无法核实当时的前置向量。旧回执若缺少请求摘要，只能用于读取历史。
- 重放结构化操作时，顶层字段顺序和 JSON 空白可以变化。例如 `spreadsheet-set-cell` 中省略 `expectedCell` 等同于传入 `null`。保留 `nextCell` 内自由 JSON 的字段顺序及数字类型。相同编号对应不同请求时返回 `office.collaboration.operation_conflict`，部分旧接口返回 `office.collaboration.operation_id_conflict`。重复回执中的 `updateSha256` 对应原始增量，状态向量反映当前副本。
- 本地写入失败时 CLI 与 MCP 返回错误，不确认新版本。两端均为当前 KOffice 时，WebSocket 服务端在成功发布副本后才发送正常关闭帧。未得到确认时客户端返回 `office.collaboration.ws_unconfirmed`，本地写入失败时返回 `office.collaboration.save_failed`。在这两种情况下，远端都可能已提交，应重新读取双方版本后再同步。第三方 WebSocket 服务端的正常关闭不保证其已持久化。
- 本地副本仍依赖文件访问权限，调用者提供的主体标识无法证明组织身份。Yjs 的 `ws://` 连接为明文，限可信测试环境。需要证书校验与成员撤销时请使用上文的 TLS 桌面房间。

### 创建副本与交换增量

在空目录中执行以下命令。两个副本使用相同的文档标识、类型和命名空间，各自拥有独立的客户端编号。示例中的 `AA==` 是表示空状态向量的单个零字节的 Base64 编码。

```sh
koffice collab create alice.json --artifact-id notes --kind markdown --namespace team.demo \
  --actor-id alice --actor-kind human --client-id 7 --operation-id init --json
printf '\000' > empty.sv
koffice collab mutate alice.json --actor-id alice --operation-id edit-1 \
  --if-state-vector-input empty.sv \
  --mutation '{"type":"markdown-replace","expectedMarkdown":"","markdown":"共享笔记"}' --json
koffice collab diff alice.json --state-vector AA== --output initial.bin --json
koffice collab join bob.json --artifact-id notes --kind markdown --namespace team.demo \
  --actor-id bob --actor-kind agent --client-id 8 --operation-id join-1 --input initial.bin --json
koffice collab read bob.json --json
```

- 建议省略 `--client-id`，让每个新副本独立生成编号。重试时省略该选项会复用已保存的编号。若自行分配，使用 1 至 9007199254740991 范围内的不重复整数。相同文档的其他副本应从已有副本的更新加入，避免重复初始化。
- `--actor-kind` 支持 `human`、`agent`、`system`，默认及旧副本缺省值为 `agent`。它描述参与者类型，权限仍由模式决定。命名空间默认 `aster.office`，允许 ASCII 字母、数字、点、下划线和连字符，首尾不能是点。K 的 Yjs 根名最多 64 字节，预留 `.bootstrap.initializers` 后，命名空间上限为 41 字节。
- 读取对端的 `stateVectorBase64` 后，用 `collab diff --state-vector` 生成相对该向量的 Yjs v1 增量。也可用 `--state-vector-input` 指定原始二进制文件。两种形式互斥。省略向量返回完整更新。指定 `--output` 时应使用新路径，响应包含路径、字节数和 SHA-256，`updateBase64` 为 `null`。MCP 的 `office_collaboration_diff` 接受 `stateVectorBase64`。
- `apply`、写入型 `handle-message`、`checkpoint` 和 `leave` 使用 `--actor-id` 和 `--operation-id`。请同时指定 `--artifact-id`、`--kind` 和 `--mode`，取值与 `collab inspect` 的 `manifest` 一致。旧版 CLI 可在编辑模式下同时省略这三个选项。仅向可编辑的 Markdown 副本执行 CLI `apply` 时兼容使用对端的主体标识。MCP 要求与本地副本主体一致。
- `sync-step1` 生成请求，`encode-update` 封装增量。处理 SyncStep1 的 `handle-message` 只读取副本，不传写入身份或前置向量。上述命令的 `--output` 应指向新文件，写入成功后相应的 `messageBase64` 或 `responseBase64` 为 `null`。接收 SyncStep2 或 Update 时不能指定 `--output`。在写入前遇到已有目标会拒绝覆盖。
- `apply`、`mutate`、`checkpoint`、`leave` 和写入型 `handle-message` 接受 `--if-state-vector` 或 `--if-state-vector-input`。新操作的向量不匹配时返回 `office.collaboration.state_vector_drift`，副本保持不变。向量只记录每个客户端的时钟，纯删除也可能保持时钟不变。仍需交换删除集，不能用向量相等判断内容相同。
- 输入向量上限为 1 MiB，最多 4096 项。文件输入需要常规文件，不跟随符号链接。持久化时按实际向量长度保存 Base64，支持多客户端积累。重复客户端、截断数据以及要求在 UTF-16 代理对中间切分文本的增量请求会被拒绝。

### 读取结构化副本

先用 `koffice collab inspect STORE --json` 核对 `manifest` 的文档、参与者和模式。`metadataComplete`、`bootstrapInitializerCount` 与 `bootstrapValid` 用于检查共享文档是否完成初始化。`rootNames` 包括协议预留的空根。`documentStateSha256` 描述协作内容及状态向量，`stateVectorSha256` 只覆盖状态向量。即使向量不变，删除仍可能改变文档摘要。

`koffice collab read STORE --projection --json` 返回 `aster.office.collaboration.projection` 版本 4。用 `data.content` 读取结构化内容，`data.stateVector` 作为下一次编辑的前置向量。在 MCP 中调用 `office_collaboration_read` 并传 `projection: true`，从结果读取 `stateVectorBase64`。省略投影选项时，旧接口的 `content` 仍为字符串。

`collab create` 建立本地存储。Markdown 首次编辑可以在空副本内初始化共享内容。其他格式需要用 `collab join` 导入已初始化的 Yjs v1 完整更新，再读取结构。文档原件与共享副本分开保存。向副本写入结构化编辑不会直接改写原件。

| `kind` | `koffice schema collab mutate --json` 中的类型数 | 定位和编辑 |
| --- | ---: | --- |
| `markdown` | 3 | [全文、片段和匹配替换](#安全修改-markdown-副本) |
| `document` | 21 | [段落、批注与修订](collaboration-document.md)、[列表、节与表格行](collaboration-structure.md)、[页面与修订设置](collaboration-settings.md) |
| `spreadsheet` | 12 | [单元格、批量修改、表格、行列与排序](collaboration-sheet.md) |
| `presentation` | 9 | [幻灯片、元素、组合与文本](collaboration-presentation.md) |
| `pdf` | 9 | [表单、批注、脱敏和页面审核](collaboration-pdf.md) |

`inputSchema.oneOf` 的每个分支用 `properties.type.const` 标识操作。CLI 和 MCP 使用相同的 54 个类型。参考版 Aster 的 MCP 不提供 `document-splice` 和 `presentation-splice`，这两项跨端调用请选 CLI。

写入后核对 `operationId`、`duplicate`、`stateChanged` 和 `updateSha256`。成功但没有改变文档时，`sequence` 为 `null`，保留操作回执，不新增编辑事件。重放时序号和增量摘要对应最初写入，返回的向量对应当前副本。旧记录可能没有增量摘要。KOffice 每次写回完整快照，`currentSequence` 与 `checkpointSequence` 使用本地事件序号。不要比较两台机器的本地序号来判断内容是否同步。

### 查找副本文本

`koffice collab find alice.json --find 笔记 --limit 10 --json` 和 MCP 的 `office_collaboration_find` 都支持 1 至 200 条结果。按原文精确匹配。用 `result.matches` 中的地址和 `indexUtf16` 定位，`occurrence` 从 1 开始，`indexUtf16` 从 0 开始。`result.matchCount` 统计至 4096 条，`result.truncated` 表示返回的列表未涵盖所有已统计命中。

Markdown 的偏移基于全文。Word 的位置与段落及文本标识一起使用。表格、演示和 PDF 分别按单元格、元素或表单及批注定位，范围和计数规则见上表。显式传入 `limit` 时，顶层 `matches` 是命中数。Markdown 省略 `limit` 时默认列出 50 条，另保留旧调用使用的顶层 `matchCount` 和 CLI 的 `matches` 数组。

### 安全修改 Markdown 副本

用 `koffice schema collab mutate --json` 读取 `inputSchema`。内联 `--mutation` 和文件 `--mutation-input` 只选其一。以下示例接续上面的 `bob.json`。先核对查找结果，再给出预期片段及位置。这里要将「共享笔记」改成「共享记录」。

```sh
koffice collab find bob.json --find '笔记' --limit 10 --json
koffice collab mutate bob.json --actor-id bob --operation-id edit-2 \
  --mutation '{"type":"markdown-splice","indexUtf16":2,"deleteUtf16":2,"expectedSlice":"笔记","insert":"记录"}' --json
koffice collab read bob.json --json
```

| 操作 | 核对条件 |
| --- | --- |
| `markdown-splice` | 从 `indexUtf16` 开始的 `deleteUtf16` 个 UTF-16 单元应等于 `expectedSlice`，再插入 `insert`。成功后读取 `caret.indexUtf16`。 |
| `markdown-replace-text` | `search` 应恰好命中 `expectedMatches` 次，取值 1 至 4096。省略 `occurrence` 时全部替换为 `replacement`，指定时只替换从 1 起算的该次。提供 `indexUtf16` 时要求唯一命中或同时指定序号。 |
| `markdown-replace` | 当前全文须等于 `expectedMarkdown`，再更新为 `markdown`。双方共同的前缀和后缀保留原有的协作定位。 |

`indexUtf16` 从 0 开始，`😀` 占两个 UTF-16 单元。切分代理对会返回 `office.collaboration.mutation_range_invalid`。内容、次数或位置不符时返回 `office.collaboration.mutation_match_conflict`。先重新读取，再决定新的操作，不能通过删掉前置条件来消除冲突。

### 监听本地快照

用 `koffice schema collab watch --json` 读取 `data.commands[0].streamOptions` 中的流式选项。单次查询用 `data.commands[0].summarySchema` 校验摘要，流式查询用 `data.commands[0].eventSchema` 逐行校验事件。

`koffice collab watch alice.json --after-sequence 0 --json` 单次返回事件摘要。加入 `--poll-ms`、`--timeout-ms`、`--max-events` 或 `--include-updates` 中的任一项可持续监听。使用 `--json` 时，每行是一个独立 JSON 对象。

```sh
koffice collab watch alice.json --after-sequence 0 --poll-ms 100 --timeout-ms 3000 \
  --max-events 1 --include-updates --json
```

省略 `--after-sequence` 时，单次查询从序号 0 开始，持续监听从当前序号开始。显式游标只接受非负十进制整数，允许前导加号。带负号的值（含 `-0`）返回 `office.collaboration.usage`。空值和非整数在命令解析时返回 `use.cli.invalid_usage`。游标领先于副本时，两种模式均返回 `office.collaboration.sequence_ahead`。轮询间隔为 50 至 10000 毫秒，默认 250 毫秒。超时为 1 至 86400000 毫秒，事件数上限可设为 1 至 100000。未指定停止条件时持续等待。
监听时逐行解析 JSON，并且只记录已经处理的游标。

| 事件 | 客户端操作 |
| --- | --- |
| `ready` | 检查副本身份、`startingSequence` 和 `currentSequence`。`checkpointSequence` 是当前还能续读增量的最早游标。 |
| `update` | 核对操作标识、前后状态向量摘要和 `updateSha256`。`mutate` 传递原始编辑增量，`synchronize` 传递实际收到的更新。纯删除可能不改变状态向量，仍需应用。 |
| `reset` | 游标早于可用历史时，以最新完整快照恢复。`reason` 为 `history-compacted`，一次重置可能覆盖多次修改。 |
| `complete` | 从 `cursorSequence` 继续。达到 `--max-events` 时，`currentSequence` 可能已经更大。`eventCount` 只计算更新和重置。结束原因可为 `max-events`、`timeout` 或 `signal`。 |

`--include-updates` 会在 `update` 和 `reset` 上附加 `updateBase64`。接收端解码为二进制后，先检查字节数与 SHA-256，再应用到相同身份的副本。未请求字节时可用 `diff` 另行同步。`payloadSha256` 标识本次请求，包括操作标识、前置条件和可能的来源。重复提交同一操作不会产生第二条更新。

KOffice 仍以完整快照保存副本。`inspect` 中的 `checkpointSequence` 表示落盘快照的位置。监听另保留一段连续的原始更新，最多 256 条、合计 8 MiB。达到容量后在下一次写入时清空旧段并保留能容纳的新更新。首次建立正文、旧版存储、显式检查点、离开、单条更新过大或无法确认操作者时，可从快照继续。KOffice 创建或加入副本后序号为 1，检查点也占本地序号。Aster 的新副本可从 0 起算。跨副本传递 Yjs 更新时应为每个存储分别保存游标。

`checkpoint` 与 `leave` 的 CLI 和 MCP 回执都保留原操作的 `sequence`。重放时 `duplicate` 和 `replayed` 为真，`stateVector`、`stateVectorBase64` 与 `stateVectorSha256` 反映当前副本。

### POSIX 双向会话

`koffice collab session alice.json --json` 保留单次读取行为。添加 `--poll-ms`、`--timeout-ms`、`--actor-name`、`--actor-color` 或 `--actor-avatar-url` 任一选项时会启动双向会话并要求 `--json`。轮询和超时范围同上，会话默认每 100 毫秒轮询。下面的示例通过标准输入请求重连，再正常结束。

```sh
printf '%s\n' '{"type":"reconnect"}' '{"type":"close"}' | \
  koffice collab session alice.json --poll-ms 100 --timeout-ms 3000 --actor-name Alice --json
```

宿主负责转发消息、鉴别对端身份和协调单写者。该命令只使用本地文件、标准输入和标准输出。每条 JSONL 记录的 `type` 指定动作。先读取 `ready` 和初始 `outbound`，再将一端的 `message` 对象原样放进对端的 `receive` 记录。处理输入时仍会轮询外部写入，单条未完成的输入会保留到下一次读取。

| 输入 | 结果 |
| --- | --- |
| `receive` | `sync-step-1` 返回 `received` 和带 `sync-step-2` 的 `outbound`。写入型 `sync-step-2`、`update` 需要稳定的顶层 `operationId`，可提供 `ifStateVectorBase64`。写入成功后才确认，已接收的更新不会立即回送。 |
| `set-presence`、`receive-awareness`、`peer-left` | 使用 `--actor-name` 启用临时在线状态。转发 `outbound-awareness.message` 时用 `receive-awareness`。选区或位置应匹配文档类型。颜色和头像地址要求同时提供名称。 |
| `reconnect`、`close` | 重连会重新握手并清除远端在线状态。关闭、输入结束、超时或终止信号会结束会话。启用了在线状态时，宿主应先转发断开通知，再处理 `complete`。 |

- 会话可能写入副本。只需观察和响应握手时，使用 `--mode view`。临时在线状态使用独立客户端编号，不写入副本。运行中遇到无效输入会输出一条 `error` 并以状态码 1 退出，先前已确认的操作仍然有效。
- 两次轮询之间的连续更新按序输出 `durable-update`。如输入更新带有 `origin`，转发保留来源，外层操作者仍是本地副本的身份。缺省来源使用本地身份，`human` 映射到 `editor`。同一操作标识变更来源会触发 `office.collaboration.operation_conflict`。新操作同步已有内容时，`stateChanged` 为假，`sequence` 为 `null`，不会再次广播。
- 旧版存储或首次建立正文后，单次本地修改仍可通过回执和原向量确认。存在历史缺口时，会话通过 `history-compacted` 发送完整更新和新的握手。
- 会话输入的 Yjs 更新上限为 64 MiB，在线状态消息上限为 256 KiB。支持 K 能保存的 Yjs v1 字符串、删除项和部分标量类型。缺少前缀、无法保存的嵌套类型、过长的根名或键、无效 UTF-8 等会被拒绝。请勿把该会话当作任意 Yjs 文档的无损转换器。
- 流式会话依赖 POSIX 标准输入轮询，Windows 和 WASI 暂不支持。当前运行时把读取失败和输入结束都报告为负值，会话均按 `stdin-eof` 结束。此功能没有引入跨进程写锁，宿主须避免两个写操作同时修改同一副本。

### 本地复验

构建后运行 `python3 -B -m unittest discover -s tests -p 'test_collab_*.py' -v`。测试覆盖副本持久化、回环 WebSocket、状态向量、事件监听和会话。磁盘写入失败测试与流式会话测试依赖 POSIX。K 层回归包括 `tests/collab_safety_test.k` 和 `tests/yjs_crdt_convergence_test.k`。

有独立 Aster Office 程序时，在仓库根目录运行 `python3 -B scripts/test_aster_session.py --cli target/bin/koffice --aster /path/to/aster-office`。脚本在临时目录创建两个 Markdown 副本，双向转发握手、在线状态及文字更新，重读双方内容并检查退出。它只验证该本地会话路径，不涵盖桌面房间、远程服务或多写者冲突。

## SDK 离线草稿

DOCX 唯一正文替换和 XLSX 单元格操作支持[宿主保存与重连](../sdk/README.md#在宿主中暂存人工修改)。`just gate-room-drafts` 在回环 TLS 上验证断网保存、非重叠修改合并、用户确认所需的两份副本、撤权和重启去重。普通草稿重试返回最新同步版本，原始写入的日志位置保持不变。操作编号在同一房间、同一账号内唯一。

[有界模型](../verification/tla/SdkRoomDrafts.tla)覆盖一份人工草稿、至多两次远端改动以及权限、基线和重试的状态转换。模型将“互不影响”当作输入，具体文本和单元格判断另由 K 单测和 SDK 重连测试检查。模型不能证明普通操作来自真人，宿主须隔离模型和人工编辑入口。

同一条命令还验证 `.markdown` 房间成员。50 个账号依次提交 50 条记录，重启后 64 名成员逐一拉取并导出相同内容。超限名单、改名、降权与撤销均需保留原日志。此测试按账号顺序执行，并发容量另行测试。
