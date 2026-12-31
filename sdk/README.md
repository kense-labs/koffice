# KOffice SDK 0.1.0-preview.6

本包面向 macOS 原生宿主。KOffice 用 K 和 KGPUI 在内存中编辑和绘制文档。宿主管理应用、事件循环、用户身份、存储、AI 模型和审批界面。当前版本用于集成试验，API 和 ABI 仍可能变化。请在副本上试用。

## 快速运行

在解包目录运行。K 示例需要 K 0.9.2，C 和 AppKit 示例需要 macOS 命令行编译工具。

```sh
k build --offline --locked examples/host.k -o host-k
./host-k
cc -std=c11 -Iinclude examples/host.c -Llib -lkoffice -Wl,-rpath,@loader_path/lib -o host-c
./host-c
clang -fobjc-arc -Iinclude examples/macos.m -framework Cocoa -Llib -lkoffice -Wl,-rpath,@loader_path/lib -o host-mac
./host-mac assets/fonts
```

完整接口列表见 [API 索引](API.md)，机器可读定义见 [contract.json](contract.json)。K 示例展示内存编辑。C 示例打印提案后等待键盘确认。AppKit 可用 ⌘O 打开 DOCX 与 XLSX 副本，也可运行两份示例模板。支持按唯一正文匹配条款、按首张工作表的 A1 地址输入数值、文字或公式，支持在 DOCX 和 XLSX 间切换、预览建议、指定人员批准或拒绝，以及保存到新副本。输入法由宿主管理，任意布局的选区映射仍在开发。关闭后丢弃未保存草稿。宿主可把模型提供的命令数组送入相同的提案接口。

## 接入契约

K 入口为 `import koffice_sdk;`，命名空间为 `office`。参考 `examples/host.k` 和 `packages/koffice_sdk`。C 入口、错误码和每个参数见 [koffice.h](include/koffice.h)。

1. 在同一线程按顺序调用 `k_init`、`ko_v1_runtime_create` 和 SDK 接口。每次库加载只有一个运行时。禁止跨线程调用和重入，宿主负责在进入 K 前切换到所属线程。调用 `k_exit` 后丢弃全部旧句柄。
2. 使用 `ko_v1_session_open` 传入格式、字节和只读标志，或用 `ko_v1_session_create` 新建。成功返回正句柄。已有文件从版本 0 开始，新建文档需要保存。可用 `session_snapshot` 获取版本及脏标志，用 `session_inspect` 和 `session_query` 查询结构、文本命中及位置。以下函数名略去 `ko_v1_`。
3. 直接编辑使用 `session_execute` 或 `session_apply_batch`。传入当前版本，成功返回新的版本号。一个批次只产生一条历史，失败不修改当前文档。撤销和重做均递增版本，撤销后再写将删除当前会话的重做分支。
4. 在指定版本调用 `session_export`。由宿主检查外部文件版本并持久化成功后调用 `session_acknowledge_save`。过期确认会失败。导出本身不会清除脏标志，既有磁盘内容不会被自动覆盖。只读模式仍允许导出，下载权限由宿主控制。
5. 使用 `runtime_fonts` 指定字体目录。创建编辑器或查看器后 `editor_attach`，传入逻辑尺寸，当前为 1 倍缩放，PDF 宽 320 至 4096，其他格式宽 640 至 4096，高 400 至 4096。从窄屏 PDF 切换至其他格式前，请先用 `editor_resize` 将宽度调至至少 640，否则 `editor_set_session` 返回 `KO_INVALID_ARGUMENT` 并保留当前会话和选区。用 `editor_dispatch` 发送下表的单条语义命令，同时传入输入发生时的会话句柄和版本，切换会话后旧输入会被拒绝。支持切换会话、尺寸、明暗、中文或英文和折叠工具栏。宿主将 `editor_render` 返回的紧密 RGBA8 行数据呈现到窗口。键鼠、IME 和可访问性到编辑器命令的完整映射仍在开发。
6. 用 `event_poll` 读取 UTF-8 JSON，空队列返回 0。发现 `EventsDropped` 时重查各会话快照。事件队列最多 1024 项。先 `editor_detach` 和 `editor_destroy`，然后 `session_close`、`runtime_destroy` 和 `k_exit`。关闭未保存文档需明确指定丢弃。

所有 C 调用的负值表示错误，可用 `error_message` 查询。布尔参数为 0 或 1。`ko_bytes` 内存归宿主所有，非空缓冲区须有对应长度的有效地址。读出时先传 `{NULL,0}` 询问长度，再传足够大的可写区。返回字节数不含字符串终止符。容量不足不会写入、消费事件或确认导出。每个运行时最多 16 个本地会话和 32 个视图。单文件上限 20 MiB，当前内容、增量历史与提案共用 128 MiB 持久内存池。历史记录只保留相邻版本中变化的字节区间。最多回退 32 步，内存不足时先淘汰本会话最旧的撤销状态。当前内容和其他会话保持完整。预览或新版本本身无法装入时返回资源限制错误。此预算不含解析器及操作期间的暂存内存。大文件操作和渲染为同步调用。

## 语义命令和 AI

| 格式 | 单条 JSON 示例 | 作用 |
| --- | --- | --- |
| docx | `{"action":"type_text","text":"合同条款"}` | 追加段落 |
| docx | `{"action":"replace_text","find":"30日","text":"45日"}` | 替换正文顶层段落中的唯一匹配，支持跨文字片段。找不到、歧义和不支持的结构均拒绝 |
| xlsx | `{"action":"set_number","sheet":0,"row":1,"col":1,"number":"125.5"}` | 写入 B2 数值，参数为十进制字符串，计算使用浮点数 |
| xlsx | `{"action":"set_formula","sheet":0,"row":1,"col":2,"formula":"=B2*2"}` | 写入 C2 公式，检查结果与相关缓存。输入只开放报表表达式子集 |
| md | `{"action":"format_markdown","command":"bold","start":2,"end":4,"expected":"原件"}` | 在 `# 原件` 中加粗原件。start 和 end 是左闭右开的 UTF-16 位置，校验原选区后才应用 |
| md | `{"action":"type_text","text":"## 审阅"}` | 在源文本末尾追加一行 |
| xlsx | `{"action":"set_cell","sheet":0,"row":2,"col":1,"text":"报告"}` | 写入文本并更新相关公式缓存，等号开头也作文字 |
| pptx | `{"action":"add_slide","text":"结论"}` | 增加一页 |
| pdf | `{"action":"rotate_pdf","page":0,"delta":90}` | 旋转页面，保留原文件并写入增量修订 |

OOXML 主文档关系及内容类型必须与对应的标准主部件一致。表格输入字段上限为 256 个 UTF-8 字节，公式结果上限为 2,048 个 UTF-8 字节。超限或无效 UTF-8 会使写回失败。公式命令接受当前表 A1 引用、算术与比较、SUM、MIN、MAX、AVERAGE、COUNT、COUNTA、PRODUCT、IF、IFERROR、ROUND、ROUNDUP、ROUNDDOWN、MOD、POWER、ABS、INT、SQRT 和 LEN。最多 32 个直接实参、256 个展开值。LEN 按 UTF-16 代码单元计数。

下标从 0 开始。sheet 和 page 缺省为 0。查询偏移按 UTF-8 字节计。调用 format_markdown 前需将选区转换为 UTF-16 单元。查询至多返回 64 个定位结果，并给出总数。批量命令是 1 至 32 个对象构成的数组，上限 1 MiB。单命令上限 64 KiB。DOCX 和 Markdown 的文本至多 16384 字节，表格和演示为 256 字节。

宿主为每次 `ai_propose` 提供版本、可信主体、命令数组和 1 至 3600000 毫秒有效期。一个会话同时只保留一个待审提案。`ai_preview` 返回版本、主体、操作、到期时间和前后结构摘要。可把 `ai_preview_bytes` 的结果打开为第二个只读视图。用户决定后调用 `ai_decide`，批准后再调用 `ai_apply`。提交复核权限、版本、提案和有效期，使用预览时生成的同一份字节。撤权、其他编辑和历史移动使旧提案失效。模型只能产生建议，宿主需隔离模型和可信接口。

```sh
bin/koffice-sdk-mcp --kind md --file /path/to/notes.md
```

这个 stdio 进程只读取启动时指定的单个文件，提供 capabilities、snapshot、inspect、query、propose、preview 六个工具。每个进程的会话独立。宿主如要采用 MCP 建议，应取出 operations，在自己的会话中重新提案和审批。原有 koffice-cli mcp 具有文件写权限，不能作为这组受限工具的等价入口。

## 指定审批人与 OA

1. 可信宿主在本地会话上调用 `ko_v1_session_bind_review(id, tenant, document, reviewer)`，传入经过身份校验的标识。租户与文档绑定后不可更换。改派审批人会取消已有提案，换回原审批人也不能恢复旧提案。
2. `ai_propose` 使用模型或建议发起人标识。调用 `ai_preview` 取得操作、版本、主体及 `reviewDigest`，必要时使用 `ai_preview_bytes` 获取完整预览。宿主将审批单与这些信息关联。摘要关联本次提案、随机值、身份、版本、命令、原件及预览内容。
3. 宿主验证 OA 回调真实性、流程结果、当前授权和审批人的身份，调用 `ko_v1_ai_review_decide(id, proposal, reviewer, digest, approve)`。digest 是 64 字节的十六进制字符串，不提供身份认证。匿名 `ai_decide` 在已绑定的会话返回 `KO_REJECTED`。
4. 本地调用 `ai_apply`，房间调用下述 `room_apply`。拒绝、改派、过期、撤权或版本不符时需重新提案。宿主将提案事件及回调凭据写入自己的审计存储，SDK 事件队列不提供持久化保证。此策略约束 AI 提案，直接编辑接口仅供可信宿主调用。

## 协作

K 示例见 [room.k](examples/room.k)。C 宿主在既有运行时上使用 `ko_v1_room_connect(rt, kind, seed, port, actor, host, ca_file)` 获得房间句柄。参数为格式、未修改的原件字节、端口、当前用户、服务地址和 CA 文件路径。服务须与此版本的 SDK 匹配。通过进程环境提供 `KOFFICE_ROOM_TOKEN`。仅本机回环允许 host 和 ca_file 同时为空。

- `room_pull(handle)` 同步并返回服务端版本。`room_submit(handle, expected, operation_id, command)` 发送一个语义操作。重试同一次操作应使用相同编号、操作和载荷。凭据和权限重新核实后，已提交操作可用原始基线或最新同步版本查询。重复编号与不同内容组合会被拒绝。
- `room_export(handle, expected, out)` 每次读取都会重新同步和检查版本。读长度和拷贝之间如发生变化，重新同步后重试。
- DOCX 和 XLSX 可用 `room_open_review(handle, expected, tenant, reviewer)` 打开审批快照。它以服务端房间 ID 为文档标识，区分发起人、指定审批人和登录提交账户。每次审批支持 1 至 32 条同文档命令，合计至多 1 MiB。多命令批次按顺序预演并复核，整批只增加一个版本。旧服务和旧客户端无法处理新批量日志，升级前须备份原件与日志。宿主可用上述本地审批接口进行预览和决定。
- 通过 `room_apply(handle, session, proposal)` 提交。房间检查登录账户、权限、基线、有效期和服务端重演后的字节摘要。旧服务会拒绝带新前缀的请求。部分结构在本地和协作引擎中的序列化可能不同，这时拒绝提交并保留原件。协作日志的操作号为 `reviewDigest`。
- 遇到 `KO_COMMIT_UNKNOWN`（-15）时，服务端可能已经写入。保留原连接、会话及提案号，恢复通信后用相同参数再次调用 `room_apply`。此时只查询回执，不会再写入。未确认期间不能改派、再次审批或正常关闭会话。宿主应保留原审批记录和摘要以供核对。强制丢弃本地会话不会撤销远端写入。
- 成功返回新的房间版本。审批快照保留审阅时的旧内容，使用 `session_close` 释放它，再用 `room_export` 读取新内容。连接用完调用 `room_close`，之后才能销毁运行时。

### 在宿主中暂存人工修改

- 连接成功后，即使服务已断开，也可以在原房间句柄上调用 `room_prepare(handle, expected, operation_id, command, out)`。只接受当前缓存版本的 DOCX 唯一正文替换或 XLSX 文字、数字和公式单元格修改。每条记录以所选基线独立生成，不会修改文档。
- 宿主按顺序持久化返回的原始字节，按敏感文档保护，禁止交给模型或让模型调用直接编辑接口。记录包含用户、房间、版本、基线摘要、命令和操作号，不保存连接令牌。校验和用于检测损坏，不能代替身份认证。
- 使用相同原件、账户和房间重新连接，调用 `room_resume(handle, record)`。服务会重新检查权限。返回非负值表示同步版本，已被接收的同一操作重试时不会再次写入。保留原记录直至成功，重连后逐条重试。
- 不相交的文字区间会按先前插入和删除的字节数调整，表格按工作表及单元格范围判断。遇到重叠、历史恢复、审批批次、过期公式或无法证明相互独立的修改，返回 `KO_STALE`。保留草稿，用 `room_draft_copy(handle, record, out)` 取得基于原版本的本地副本，另用 `room_pull` 和 `room_export` 取得远端版本。由人核对并基于新版本用新操作号提交决定。读取也会检查当前编辑权限。
- 此接口没有持久化队列和冲突界面。AI 写入始终使用审批接口，过期提案须重新预览和审批。


预览限制包括每个 C 运行时一个房间、同步调用、显式拉取和单机单写服务。不要在共享进程内并发切换凭据。MCP 仅有本地提案权限。审批人由可信宿主认证，房间自身尚不对接企业 OA 或组织目录。SDK 提供 `bin/koffice-server` 单机预览服务。

本包附带 K 源、引入头文件、动态库、示例、字体和字体许可。sdk.json 包含文件摘要和函数签名。动态库使用本地临时签名，未做企业发行签名或公证。


## 后台任务

调用 `ko_v1_task_start(id, expected, action, argument)`，返回正请求编号。支持 `inspect` 加空参数、`query` 加 UTF-8 检索词、`batch` 加人工编辑的 JSON 命令数组。每个运行时最多保留四个未释放任务。后台线程只接收文档快照和操作副本。禁止把直接执行接口暴露给模型。

- 在宿主初始化线程轮询 `task_poll(request)`。返回 `KO_BUSY` 时让出事件循环。第一次完成轮询会复核版本和权限世代，整批发布或整批拒绝。成功返回 0，重复轮询不再写入。
- 在提交前调用 `task_cancel` 会阻止发布。取消不强制终止已经开始的计算，继续轮询至 `KO_CANCELLED`。成功后通过 `task_result` 获取快照对应的结果，写入任务返回含 revision 的 JSON。
- 终态必须调用 `task_release`。会话关闭前先释放其任务。事件含 request 和 status，丢失事件后可轮询原请求。尚无跨进程任务恢复。

## 宿主条件保存

使用 `storage_bind` 绑定打开文件时的外部版本，采用 1 至 256 字节、不含 NUL 的 UTF-8 标识。绑定后旧的 `session_acknowledge_save` 被阻止，避免绕过条件保存。

1. 以当前文档版本和外部版本调用 `storage_begin`。成功返回唯一保存票据。同一会话最多一张未结票据。
2. 调用 `storage_export` 获取长度，再分配足够空间完整拷贝。宿主以绑定的外部版本执行条件写入。SDK 无法替宿主验证外部存储已持久化。
3. 调用 `storage_finish` 传入实际结果。成功传 0 和存储返回的新版本。冲突、取消或失败分别传 `KO_STORAGE_CONFLICT`、`KO_CANCELLED`、`KO_REJECTED` 及空版本。调用返回对应状态。写入结果未知时先向存储服务对账。
4. 导出后发生新编辑，迟到的成功回执仅确认已导出的历史位置。冲突保留草稿，重新读取外部文档，合并后用新会话绑定。可通过 `storage_version` 读取当前绑定。

## 单机协作服务

为演示建立私有工作目录，提供一份原件和权限为 0600 的成员文件。成员以 JSON 数组配置，每项含 actor、role 和 token，角色包括 owner、edit、comment 和 view。恰有一名 owner，各账户使用独立随机令牌。以下命令使用仅供本地测试的 TLS 身份。

```sh
bin/koffice-server --init-room-tls ./tls --room-host 127.0.0.1
bin/koffice-server --open contract.docx --serve-room history.log --members members.json --room-tls ./tls --room-port 0 --port-file port
bin/koffice-server --status --open contract.docx --serve-room history.log --members members.json
```

每进程一个文档，成员最多 32 人，日志上限 2,048 个版本或 4 MiB。日志含明文操作，限制文件访问。状态命令只读检查磁盘快照。独立服务尚未接入 PostgreSQL、S3 和 OIDC。

## 迁移与兼容

`bin/koffice-migrate` 提供 scan、dry-run、import 和 verify，接收只读的最终文件目录。导入只允许新目标目录，部署前复核 manifest.json 及副本。支持 DOCX、XLSX、PPTX、MD、MARKDOWN、PDF。旧版协作历史继续由原系统只读保留。导入示例见 [迁移手册](migration.md)。

`format_markdown` 用于源码选区。支持 bold、italic、strike、code、bullet、ordered、task、quote、code_block、paragraph、h1 到 h6、align-left、align-center、align-right、align-justify、hr、table、link、link-edit、link-remove、image 和 replace。链接和图片必须传 argument 地址，可另传 label。修改或移除链接时要选中完整的 Markdown 行内链接。replace 必须传 argument 作为替换文本。字符位置落在 UTF-16 代理对中间、预期文本不符或结果为空的命令会被拒绝。

## 受控合同与报表

使用 `koffice-server --controlled` 建立独立 TLS 房间。该模式使用 `KOfficeRoom1C` 日志，不能与普通房间互换。每个房间由其成员配置决定离线权限，编写配置时只给允许离线的成员增加 `"offlineDrafts":true`。默认授权八小时，可用 `offlineDraftSeconds` 调整至 1 到 86,400 秒。无明确授权、只读或批注身份均不能准备和补交离线草稿。

C 宿主调用 `ko_v1_room_connect_controlled`，在普通连接的参数之后传入成员凭据。K 宿主对 `room_connect` 传入最后一个非空凭据参数。受控连接不使用进程环境中的令牌。该接口仍为一个运行时连接一个房间。凭据和文件须由可信宿主提供。

- 通过 `room_draft_deadline` 查询最近一次成功同步授予的离线权限。正值是 Unix 毫秒截止时间，未获授权返回 `KO_READ_ONLY`，到期返回 `KO_EXPIRED`，普通房间返回 `KO_REJECTED`。断网不会延长时限，授权到期时保留原记录，停止准备新草稿。
- 重新连接后重新核验身份和离线授权。恢复权限后可用原记录重试。授权时限约束离线准备，不限制在线人工提交。服务收到标明为草稿的请求后，在落盘前复核权限和版本。
- 离线设备无法即时感知管理员撤权。当前实现依赖可信宿主执行策略，不能阻止已能读取原件的程序复制内容，或将普通手工操作谎报为其他来源。AI 只能使用提案接口。

## 报表指针与选区

`editor_pointer(id, session, expected, x, y, extend)` 根据当前逻辑帧左上角坐标定位首张表，宿主应先换算窗口缩放和视图偏移。传 0 重置锚点，传 1 从原锚点扩展范围。只读视图也可以选中，文档版本和历史不变。同一会话的各视图相互独立。切换会话后的旧输入或过期版本返回 `KO_STALE`。

调用 `editor_selection(id, out)` 获取零基坐标、范围终点、A1 地址和锚点矩形。选区实际变化时通过 `event_poll` 收到 `SelectionChanged`。AppKit 示例支持按住 Shift 扩展选择，编辑仍只作用于锚点。当前未覆盖冻结窗格、合并区域或自定义行列尺寸。

## PDF 视图翻页

`editor_pointer(id, session, expected, x, y, 0)` 支持 PDF 工具栏的上一页、下一页和可见的缩略图。只读会话和只读视图都可翻页。宿主传入编辑器帧内的逻辑坐标，宽度最小为 640。640px 时使用紧凑翻页按钮，缩略图栏从 641px 开始显示。非导航区域及范围扩展请求返回 `KO_INVALID_ARGUMENT`。会话或版本不匹配返回 `KO_STALE`。

`editor_selection(id, out)` 的 PDF 回执包含 `editor`、`session`、`revision`、零基 `pageIndex` 和 `pageCount`。显示给用户的页码为 `pageIndex + 1`。页面实际改变时发出 `PageChanged`，携带视图 ID、索引和总页数。宿主应重新渲染该视图。首尾继续向外翻页返回成功且不发事件。页码不会写入文档历史，也不会影响同一会话的其他视图。`editor_set_session` 重置页码。
