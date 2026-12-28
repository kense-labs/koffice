# Aster Office 宿主 API 迁移对照

对照版本为 `@aster-ai-lab/office` 0.312.0，Aster 提交 `a24ecc6ea3c68ee8abdc6d6ec0157ecd428ecd6e`。以 `packages/office/package.json` 的公开入口、`dist/*.d.ts` 声明和对应 `src` 包装器为准。目标为 KOffice SDK 0.1.0-preview.6，见 [K 源码](../packages/koffice_sdk)、[C 头文件](../sdk/include/koffice.h)、[接口契约](../sdk/contract.json) 和 [宿主示例](../sdk/examples)。本表说明重写调用方的路径，未提供 npm 兼容层。涉及的缺口均不能作为替代验收通过项。

下文的 C 函数省略 `ko_v1_` 前缀，`k_init` 和 `k_exit` 保留原名。K 入口采用 `import koffice_sdk;`，下文省略 `office::`。宿主负责窗口、事件循环、身份、模型及持久化。C 接口须在初始化线程调用，避免重入。传入的 `ko_bytes` 在调用期间借用，文本采用 UTF-8。先传零容量缓冲区查询输出长度，再由宿主分配并读取，检查两次结果及所需版本。

## npm 入口

| 原包子路径 | 原宿主使用方式 | 原生替代路径及缺口 |
| --- | --- | --- |
| `.` | 合并导出 `./core` 和 `./react` | 选择 K SDK 或 C ABI，按下表重建宿主调用 |
| `./core` | 文件、内容模型、协作、AI、导出和通知 | 文件字节、会话、版本化命令、房间及轮询事件。旧对象及协议不能直接传入 |
| `./file-import` | `importOfficeFile` 和 `OfficeFileImportOptions` | 宿主读取文件，验证格式，调用 `session_open` |
| `./spreadsheet` | 专用 `importOfficeFile`、`createArtifactBlob` 和表格类型 | `session_open` 传 `xlsx`，`session_export` 取回 XLSX |
| `./react` | 五类组件、预加载、字体、错误边界、语言和邮件合并 | KGPUI 编辑器配合宿主界面。React 生命周期及子节点需改写 |
| `./vue` | 五类同名组件及加 `Aster` 前缀的别名，双向绑定和事件 | 采用下表的会话版本及事件循环。没有 Vue 组件 |
| `./web-component` | `ASTER_OFFICE_ELEMENT_NAMES`、`defineAsterOfficeElements` 和五个元素类 | 宿主负责创建、挂载、重绘、卸载和销毁。没有 DOM、属性观察和自定义事件分发 |
| `./styles.css` | 浏览器主题和布局 | 原生主题设置及宿主容器。CSS 规则无法直接使用 |

## K 和 C 入口索引

| 调用意图 | K | C |
| --- | --- | --- |
| 生命周期、能力、错误及事件 | `initialize`、`capabilities`、`error_message`、`poll_event`、`shutdown` | `k_init`、`runtime_create`、`runtime_capabilities`、`error_message`、`event_poll`、`runtime_destroy`、`k_exit` |
| 打开、新建、读写权限、关闭 | `open_bytes`、`create_document`、`set_readonly`、`close` | `session_open`、`session_create`、`session_readonly`、`session_close` |
| 版本、状态、结构、检索 | `revision`、`snapshot`、`inspect`、`query` | `session_revision`、`session_snapshot`、`session_inspect`、`session_query` |
| 单次操作、原子批次、撤销、重做 | `execute`、`apply_batch`、`undo`、`redo` | `session_execute`、`session_apply_batch`、`session_undo`、`session_redo` |
| 导出和确认已保存版本 | `export_bytes`、`acknowledge_save` | `session_export`、`session_acknowledge_save` |
| 绑定外部版本并保存 | `storage_bind`、`storage_check`、`storage_begin`、`storage_export`、`storage_finish` | `storage_bind`、`storage_version`、`storage_begin`、`storage_export`、`storage_finish`，K 的 `storage_check` 校验票据、权限和修订号，C 的 `storage_version` 读取外部版本 |
| 创建视图、设置字体和布局 | `create_editor` 或 `create_viewer`、`mount`、`configure`、`resize`，渲染时提供字体包 | `runtime_fonts`、`editor_create`、`editor_attach`、`editor_configure`、`editor_resize` |
| 换文档、输入、绘制、释放 | `set_session`、`dispatch_input`、`render`、`unmount`、`destroy_editor` | `editor_set_session`、`editor_dispatch`、`editor_render`、`editor_detach`、`editor_destroy` |
| 异步结构检查、检索、人工批量编辑 | `task_start`、`task_poll`、`task_cancel`、`task_result`、`task_release` | 同名 C 入口。仅接受 `inspect`、`query` 和 `batch`，没有异步文件加载进度 |
| 绑定指定审批人及其决定 | `bind_review`、`review_decide` | `session_bind_review`、`ai_review_decide` |
| 提案、预演、读取结果、普通决定、应用 | `propose`、`preview`、`preview_bytes`、`decide`、`apply_proposal` | `ai_propose`、`ai_preview`、`ai_preview_bytes`、`ai_decide`、`ai_apply` |
| 房间连接、拉取、提交、导出、审批快照、审批提交、释放 | `room_connect`、`room_pull`、`room_submit`、`room_export`、`room_open_review`、`room_apply`、`room_close`，K 显式持有工作区 | 同名 C 入口，使用运行时和房间句柄 |
| DOCX 和 XLSX 的人工离线修改 | `room_prepare`、`room_resume`、`room_draft_copy` | 同名 C 入口。宿主保管记录并处理重叠冲突，旧协作历史只读归档 |

## 五类编辑器

以下组件名同时适用于 React 和 Vue。Vue 另有 `AsterDocumentEditor`、`AsterMarkdownEditor`、`AsterSpreadsheetEditor`、`AsterPresentationEditor`、`AsterPdfViewer`。每类编辑器可用的实际命令须以运行时能力和返回码为准。命令集只覆盖下表列出的编辑范围。

| 组件、元素类和标签 | 输入与已开放操作 | 原专属属性和缺口 |
| --- | --- | --- |
| `DocumentEditor`、`AsterDocumentEditorElement`、`aster-document-editor` | `DocumentContent` 先导出 DOCX，传 `docx`。用 `type_text` 追加段落，`replace_text` 替换正文顶层唯一匹配 | `artifactId` 由宿主绑定，`fitToContainerWidth` 需宿主管理尺寸，`defaultCommentsOpen`、`hideCommentsPanel`、`selectionToolbarAction`、`mailMergeSource`、`onMailMergeSourceChange` 无等价能力 |
| `MarkdownEditor`、`AsterMarkdownEditorElement`、`aster-markdown-editor` | `MarkdownContent` 保存为 UTF-8 文件，传 `md`。支持 `type_text` 和 `format_markdown`，后者传 `command`、UTF-16 偏移 `start/end`、原文 `expected` 及适用的 `argument` | `sourceSelection` 可提供命令范围，宿主仍负责选区显示和定位。桌面 Ctrl/Cmd 快捷键不构成 ABI 键盘事件接收接口。`historyKey`、`presentation` 无直接映射 |
| `SpreadsheetEditor`、`AsterSpreadsheetEditorElement`、`aster-spreadsheet-editor` | `SpreadsheetContent` 导出 XLSX，传 `xlsx`。用 `set_cell`、`set_number`、`set_formula` 写零基工作表、行、列。公式范围见 [SDK 限制](../sdk/README.md) | `virtualGrid`、`sortCustomListStore` 无等价接口。派生结果可检查导出文件，缺少 `onDerivedChange` 增量事件 |
| `PresentationEditor`、`AsterPresentationEditorElement`、`aster-presentation-editor` | `PresentationContent` 导出 PPTX，传 `pptx`。用 `add_slide` 增加幻灯片 | `previewMode` 和 `onStartSlideshow` 需另行实现。缺少完整放映和元素编辑 |
| `PdfViewer`、`AsterPdfViewerElement`、`aster-pdf-viewer` | 宿主执行 `loadSource`，传最终 PDF 字节和 `pdf`。查看用只读会话，编辑副本可执行 `rotate_pdf` | `sourceKey`、`fileName`、`saveLabel`、`themePreference` 由宿主管理。`PdfContent` 中独立批注和 `evidenceOverlay`、`selectedEvidenceRegionId`、`PDF_EVIDENCE_COORDINATE_BASIS` 无等价接口。`wasmUrl`、`worker` 不适用 |

## 受控内容、属性和回调

1. 将 `content` 对应的最终文件交给 `session_open`，保存宿主文档 ID、外部版本、会话句柄和修订号。回传新内容时先用新句柄打开并检查，处理旧草稿后用 `editor_set_session` 切换。拒绝使用旧会话或旧版本的延迟输入。不要对每次回调重新打开文档，否则会丢失当前会话历史。
2. `autoFocus`、`className`、`style`、`fileActions`、`saveStatus`、系统主题跟随和输入法由宿主管理。`preview` 使用查看器并按权限设置会话只读。`theme`、`locale`、`defaultRibbonCollapsed` 分别映射到明暗、中文或英文、紧凑模式。宿主把 `editor_render` 输出的 RGBA8 显示到窗口并在尺寸变化后重新绘制。
3. 本地写入传入当前版本。成功后读取事件和新快照，按需要重新导出。异步任务在结束或取消后释放。关闭时先结清保存票据和任务，再释放视图、会话、房间和运行时。对未保存草稿须显式选择保留或丢弃。

纯 K 宿主若需要在首次打开 XLSX 时将缺失的数值公式缓存同步到受控内容，可先用 `import koffice_xlsx;` 调用 [`xlsx_ops::derive_on_open`](../packages/koffice_xlsx/recalculate.k)，再将选定的字节交给 `session_open`。参见[可编译的宿主示例](../verification/aster/derived.k)。

- 有可补算的单元格时，同步回调一次并提供整个 XLSX 快照。需要留存时在回调内复制字节，返回 `true` 表示接收。返回值为补算单元格数和空错误串。由宿主决定何时持久化，导入本身不会写盘或添加撤销记录。
- 已有缓存、手动计算模式或没有可补算的数值时，返回零和空错误串，不触发回调，继续使用原始字节。共享、数组和非数值公式不在此补算范围内。
- 返回 `false` 时调用方收到零和 `use.office.derived_change_rejected`，可用原始字节重试。错误串非空时不要采用本次快照。此接口不增加 C ABI 入口。

| React 回调或扩展点 | Vue 事件和自定义元素事件（适用时） | 迁移方式 |
| --- | --- | --- |
| `onReady`、`onEditorReady` | 无统一事件 | 以打开、挂载和首次渲染成功为宿主就绪条件。无编辑器内部对象回传 |
| `onChange` | Vue `update:content` 和 `change`，元素 `change` | 轮询 `DocumentChanged` 后读取 `session_snapshot` 的版本和脏状态，按需 `session_export`。若收到 `EventsDropped`，重查所有会话 |
| Markdown 和 PDF 的 `onSave` | 按宿主属性触发 | 通过保存票据导出，宿主以预期外部版本进行条件写入，成功持久化后 `storage_finish`。冲突时保留草稿，不自动覆盖。可写 PDF 编辑器在下次绘制时显示当前修订的成功或失败提示，重试中、编辑后或权限变更后隐藏旧回执。宿主仍需处理保存事件 |
| `onAgentRequest` | `agentRequest`、`agent-request` | 宿主从选区和查询结果构建请求，获得命令数组后发起提案。没有自动模型调用 |
| `onReviewConflict` | `reviewConflict`、`review-conflict` | 检查版本、权限、提案状态和错误码。没有完整 `DocumentReviewConflictEvent` 冲突位置及原因对象 |
| `onStartSlideshow` | `startSlideshow`、`start-slideshow` | 缺少放映事件，宿主须提供播放器 |
| `onCollaborationChange` | `collaborationChange`、`collaboration-change` | 显式拉取房间版本及文件。没有 PDF 协作对象变更回调 |
| `onEvidenceRegionSelect`、`onPageChange` | `evidenceRegionSelect`、`pageChange`，元素 `evidence-select`、`page-change` | 无原生证据选择和页面切换回调 |
| `onPageExport` | PDF 属性 | `session_export` 返回整个文件。缺少独立页面组织导出及布尔回调 |
| `onDiagnostic`、`onError` | `diagnostic`、`error` | 每次检查负状态码并查询 `error_message`，结合事件上下文自行归类。没有完整的错误阶段、诊断回调或 `OfficeEditorErrorBoundary` |
| `extensions`、`renderSelectionTools`、`getSelectionMenuItems`、`textReviewRef` | 部分作为元素属性 | 缺少 Tiptap 扩展、视图注入、完整选区对象、标记和命令引用。宿主可自绘菜单，仅分发已支持命令 |

## 文件、导出、配置和辅助函数

| Aster 公开符号 | KOffice 接入方式及限制 |
| --- | --- |
| `createArtifact`、`createOfficeId`、`officeTemplates`、`artifactExtension`、`artifactKindLabel` | `session_create` 或打开模板副本。宿主管理稳定 ID、模板目录、扩展名和显示名。会话句柄仅在本次运行时有效 |
| `OFFICE_FILE_ACCEPT`、`officeKindForFile`、`importOfficeFile` | 宿主选择并读取文件，再调用 `session_open`。不复用原接受列表。五种主格式之外的扩展名按[迁移工具说明](aster-migration.md)逐项阻断。没有导入阶段及进度回调 |
| `createArtifactBlob`、`downloadArtifact`、`registerSourceBlob`、`readSourceBlob`、`forgetSourceBlob` | `session_export` 提供字节。宿主管理原始文件、副本、生命周期及下载。没有浏览器 Blob 注册表、完整 `ArtifactExportOptions` 或逐项 `CompatibilityReport` |
| `decodeDocumentSnapshot`、`encodeDocumentSnapshot`、`DOCUMENT_SNAPSHOT_MEDIA_TYPE`、`DOCUMENT_SNAPSHOT_SCHEMA`、`DOCUMENT_SNAPSHOT_VERSION` | 无快照编解码兼容。KOffice 会话快照仅含状态信息，旧内容须在原系统导出为最终文件 |
| `applyDocumentSource`、`projectDocumentSource`、`DOCUMENT_SOURCE_MEDIA_TYPE`、`DOCUMENT_SOURCE_SCHEMA`、`DOCUMENT_SOURCE_VERSION` | `session_inspect`、`session_query` 可读取有限结构和命中项。缺少原源码投影及回写协议 |
| `createArtifactPdf`、`downloadArtifactPdf`、`pdfPagesForExport`、`PdfPageOrganizationExport` | 仅支持现有 PDF 的有限编辑及整份导出。无通用跨格式 PDF 生成和页面重组接口 |
| `clearPdfCjkFont`、`registerPdfCjkFont`、`pdfCjkFontRegistered` | 原生显示字体可通过 `runtime_fonts` 设置，缺少 PDF 导出字体注册及查询 |
| `defaultPptxRuntimeUrl`、`preloadOfficeEditor`、`defaultPdfiumWasmUrl`、`defaultOfficeKernelWasmUrl`、`kernelWasmUrl` | 使用本地 K 引擎，不加载网页脚本和 WASM。宿主可提前初始化运行时 |
| `defaultDocumentLayoutFontUrl`、`defaultDocumentLatinLayoutFontUrl`、`defaultDocumentArabicLayoutFontUrl`、`defaultDocumentHebrewLayoutFontUrl`、`defaultDocumentLayoutFonts`、`layoutFonts` | 宿主预置本地字体目录。没有按 URL、字重、风格逐项下载和注入的兼容接口，需另测目标语种排版 |
| `DEFAULT_SPREADSHEET_SORT_CUSTOM_LIST_STORAGE_KEY`、`LocalStorageSpreadsheetSortCustomListStore` | 没有浏览器存储或自定义排序列表接口 |
| `OFFICE_NOTIFICATION_EVENT`、`subscribeOfficeNotifications` | `event_poll` 轮询。宿主负责分发、取消订阅和用户提示 |
| `OFFICE_DEFAULT_LOCALE`、`officeMessage`、`resolveOfficeLocale`、`resolveOfficeMessages`、`messages` | `editor_configure` 提供中英文切换。宿主自管其他翻译，缺少逐条覆盖目录 |
| `emptyMailMergeSource`、`normalizeMailMergeSource`、`normalizeMailMergeRecord`、`normalizeMailMergeRecipientFilter`、`setMailMergeRecipientFilter`、`mailMergeRecordMatchesFilter`、`filteredMailMergeRecords` | 无邮件合并数据源、规范化、过滤和收件人接口 |
| `activeMailMergeRecord`、`stepMailMergeSource`、`previewMailMergeSource`、`createMailMergeFieldContextResolver`、`mailMergeFieldNamesFromEditor`、`mailMergeFieldNamesFromHtml`、`mailMergeFieldNamesFromRecords`、`generateMailMergeDocuments` | 无合并域发现、上下文解析、预览及批量生成接口 |

## AI 审阅和协作

| Aster 公开符号 | 新边界及缺口 |
| --- | --- |
| `createAgentProposalRequest`、`createAgentProposalInstruction`、`AGENT_PROPOSAL_PROTOCOL`、`AGENT_REPLACEMENT_LIMIT` | 宿主构造提示词和受限命令。通过 `ai_propose`、`ai_preview`、`ai_preview_bytes` 交给人审阅。禁止把直接编辑、授权及提交入口交给模型。旧协议和替换上限不能直接套用 |
| `getAgentProposalStatus`、`getAgentReviewSpans` | 结合事件、返回码、提案号和版本判断状态。缺少 Aster 审阅范围、悬浮锚点及建议高亮对象 |
| `createOfficeCollaborationSession`、`readOfficeCollaborationMetadata`、`OFFICE_COLLABORATION_NAMESPACE`、`OFFICE_COLLABORATION_PROTOCOL`、`OFFICE_COLLABORATION_VERSION`、`OfficeCollaborationError` | `collaboration` 改为独立的房间句柄。以相同原件字节、格式、端口、身份、服务地址和 CA 建立新房间连接，检查状态码。原 Y.Doc、命名空间、来源和模式无法绑定。角色权限需新服务重新配置 |
| `createOfficeCollaborationPresence`、`OFFICE_COLLABORATION_PRESENCE_FIELD` | `presence`、Awareness、参与者活动、远端选区、光标及单元格范围没有一一对应的 SDK 接口 |
| `createOfficeCollaborationTransportBinding`、`OFFICE_COLLABORATION_DEFAULT_MAX_TRANSPORT_PAYLOAD_BYTES`、`OFFICE_COLLABORATION_MAX_TRANSPORT_PAYLOAD_BYTES` | `room_pull` 显式同步，`room_submit` 依服务版本提交，`room_export` 按版本取回。SDK 使用自身传输及限制，不能挂接原发布订阅和 Yjs 更新帧。非回环连接须配置 TLS |
| `createOfficeDocumentCollaborationBinding`、`initializeOfficeDocumentCollaboration`、`readOfficeDocumentCollaboration`、`officeDocumentCollaborationFragment` | 以 DOCX 原件建房并使用受限命令。没有原可编辑 XML 片段及通用修订决策接口 |
| `createOfficeMarkdownCollaborationBinding`、`initializeOfficeMarkdownCollaboration`、`readOfficeMarkdownCollaboration`、`replaceOfficeMarkdownCollaboration` | 以 Markdown 原件建房。原共享文本、离线更新和全量替换协议不迁移 |
| `createOfficeSpreadsheetCollaborationBinding`、`initializeOfficeSpreadsheetCollaboration`、`readOfficeSpreadsheetCollaboration`、`replaceOfficeSpreadsheetCollaboration` | 以 XLSX 原件建房。支持限定单元格操作，缺少旧模型整体替换 |
| `createOfficePresentationCollaborationBinding`、`initializeOfficePresentationCollaboration`、`readOfficePresentationCollaboration`、`replaceOfficePresentationCollaboration` | 以 PPTX 原件建房。缺少幻灯片对象协同及整体替换 |
| `createOfficePdfCollaborationBinding`、`initializeOfficePdfCollaboration`、`readOfficePdfCollaboration`、`replaceOfficePdfCollaboration`、`assertPdfCollaborationSource`、`readOfficePdfCollaborationSource`、`createPdfCollaborationContent` | 以最终 PDF 建房。原来源对象、批注、表单、遮盖提案、签名、删除、重排及审阅决定无直接迁移入口 |

**切换顺序。** 在原系统保存最终文件并停止写入。使用[批量迁移](aster-migration.md)完成扫描、试运行、导入及独立核对。只有已写入最终文件的内容随文件保留。原用户、权限、在线状态、历史操作、审批记录和未固化的批注须由原系统另行留存。新房间从核对后的同一份原件开始，宿主重新配置成员和授权，再进行双客户端写入、拉取、重连、版本冲突及只读拒绝测试。

**提交和审批。** 普通操作重试复用原操作号和原命令。DOCX 和 XLSX 可通过 `room_open_review` 创建绑定租户、文档版本与审批人的快照。宿主验证身份，完成审批后使用 `room_apply`，成功后重新导出房间版本。一次审批可包含 1 至 32 条命令，总量不超过 1 MiB。收到 `KO_COMMIT_UNKNOWN` 时保留原连接、会话、提案号和审核摘要，以相同参数查询回执。多级 OA 流程、审计留存及组织身份由宿主承担。预览服务为单机单写，每个 C 运行时只能连接一个房间，不能据此判定高可用或全量协作协议兼容。


## TypeScript 公开类型索引

下列类型按原声明分组。`./file-import` 和 `./spreadsheet` 复用的同名类型只列一次。重写调用方时，按右列处理原类型所承载的数据，避免将 TypeScript 对象布局直接当作 C 结构。

| 原公开类型 | 迁移处理 |
| --- | --- |
| `OfficeCollaborationActor`、`OfficeCollaborationActorKind`、`OfficeCollaborationAwareness`、`OfficeCollaborationErrorCode`、`OfficeCollaborationMetadata`、`OfficeCollaborationMode`、`OfficeCollaborationMutationScope`、`OfficeCollaborationOrigin`、`OfficeCollaborationOriginKind`、`OfficeCollaborationSession`、`OfficeCollaborationSessionOptions` | 宿主身份、授权、房间句柄和错误码。无共享对象及原来源分类 |
| `OfficeCollaborationParticipant`、`OfficeCollaborationPresence`、`OfficeCollaborationPresenceActivity`、`OfficeCollaborationPresenceActor`、`OfficeCollaborationPresenceLocation`、`OfficeCollaborationPresenceSnapshot`、`OfficeCollaborationPresenceState`、`OfficeCollaborationPresenceUpdate`、`OfficeDocumentPresenceLocation`、`OfficeMarkdownPresenceLocation`、`OfficePdfPresenceLocation`、`OfficePresentationPresenceLocation`、`OfficeSpreadsheetPresenceCell`、`OfficeSpreadsheetPresenceLocation`、`OfficeSpreadsheetPresenceRange`、`OfficeTextPresenceLocation` | 无参与者状态、跨端光标和选区同步接口 |
| `OfficeCollaborationTransport`、`OfficeCollaborationTransportBinding`、`OfficeCollaborationTransportBindingOptions`、`OfficeCollaborationTransportMessage`、`OfficeCollaborationTransportMessageType` | 房间内部传输，无法注入原消息帧 |
| `OfficeDocumentCollaborationBinding`、`OfficeDocumentCollaborationBindingOptions`、`OfficeDocumentCollaborationChange`、`OfficeDocumentChangeDecisionOptions` | DOCX 房间命令。片段变更和修订决定需另行实现 |
| `OfficeMarkdownCollaborationBinding`、`OfficeMarkdownCollaborationBindingOptions`、`OfficeMarkdownCollaborationChange` | Markdown 房间命令。无原始变更对象 |
| `OfficePdfCollaborationBinding`、`OfficePdfCollaborationBindingOptions`、`OfficePdfCollaborationChange`、`PdfCollaborationAnnotation`、`PdfCollaborationContent`、`PdfCollaborationDeletePagesOperation`、`PdfCollaborationFormValue`、`PdfCollaborationPageOperation`、`PdfCollaborationRect`、`PdfCollaborationRedactionProposal`、`PdfCollaborationReorderPagesOperation`、`PdfCollaborationReviewDecision`、`PdfCollaborationRotatePagesOperation`、`PdfCollaborationSignatureAppearance`、`PdfCollaborationSignaturePlacement`、`PdfCollaborationSource` | 最终 PDF 文件和有限旋转操作。缺少独立协作对象 |
| `OfficePresentationCollaborationBinding`、`OfficePresentationCollaborationBindingOptions`、`OfficePresentationCollaborationChange` | PPTX 房间命令。无原始变更对象 |
| `OfficeSpreadsheetCollaborationBinding`、`OfficeSpreadsheetCollaborationBindingOptions`、`OfficeSpreadsheetCollaborationChange` | XLSX 房间命令。无原始变更对象 |
| `AgentProposal`、`AgentProposalApplyResult`、`AgentProposalChange`、`AgentProposalConflict`、`AgentProposalMessage`、`AgentProposalRequest`、`EditorTextReview`、`AgentProposalStatus`、`AgentProposalTarget` | 重新构造命令、预演结果、状态和审批决定。不得直接提交旧提案 |
| `EditorAgentAnchorClipRect`、`EditorAgentAnchorRect`、`EditorAgentPresence`、`EditorAgentRequest`、`EditorSelectionAction`、`SuggestionHighlightState` | 宿主自行描述选区和渲染锚点。缺少原建议高亮 |
| `DocumentReviewConflict`、`DocumentReviewConflictEvent`、`DocumentReviewConflictReason`、`DocumentReviewKind` | 错误码及过期版本检查，无法还原原始冲突对象 |
| `DocumentSelectionCommandFailure`、`DocumentSelectionCommandResult`、`DocumentSelectionCommands`、`DocumentSelectionContext`、`DocumentSelectionMenuIcon`、`DocumentSelectionMenuItem`、`DocumentSelectionSnapshot`、`GetDocumentSelectionMenuItems` | 缺少通用文档选区命令和菜单 API |
| `ArtifactExportOptions` | 整份文件导出，仅限当前格式 |
| `OfficeFileImportOptions`、`OfficeFileImportProgress`、`OfficeFileImportStage` | 同步打开字节，无阶段及进度对象 |
| `DocumentSnapshot` | 无对应编解码器 |
| `DocumentSource` | 无对应源码投影协议 |
| `GetMarkdownSelectionMenuItems`、`MarkdownSelectionCommandFailure`、`MarkdownSelectionCommandResult`、`MarkdownSelectionCommands`、`MarkdownSelectionContext`、`MarkdownSelectionMenuIcon`、`MarkdownSelectionMenuItem`、`MarkdownSelectionSnapshot` | 有限范围格式命令，菜单和选择状态由宿主维护 |
| `PdfExportOptions` | 无跨格式 PDF 导出选项 |
| `PdfCjkFontRegistration` | 无 PDF 输出字体注册 |
| `PdfPageOrganizationExport` | 无页面重组导出 |
| `SpreadsheetSortCustomListStore` | 无自定义排序存储接口 |
| `OfficeArtifact`、`OfficeArtifactContent`、`OfficeArtifactKind`、`CompatibilityIssue`、`CompatibilityReport`、`DocumentContent`、`MarkdownContent`、`PdfContent`、`PresentationContent`、`SourceFile`、`SpreadsheetContent`、`OfficeTemplate` | 最终文件字节和格式标识。模板、兼容性报告、业务标识均须单独管理 |
| `OfficeNotification`、`OfficeNotificationTone` | 轮询事件，宿主决定提示方式 |
| `OfficeEditorDiagnostic`、`OfficeEditorHostError`、`OfficeEditorHostErrorPhase`、`OfficeEditorKind` | 错误码和事件，宿主补充阶段及诊断信息 |
| `OfficeLocale`、`OfficeMessageCatalog`、`OfficeMessageKey`、`OfficeMessagesOverride` | 仅中英文内置配置，宿主自行维护文案目录 |
| `PdfEvidenceBounds`、`PdfEvidenceOverlay`、`PdfEvidencePage`、`PdfEvidenceRegion`、`PdfEvidenceRegionLocation` | 无证据标注坐标和选择模型 |
| `DocumentMailMergeFilterOperator`、`DocumentMailMergeFilterRule`、`DocumentMailMergeGeneratedDocument`、`DocumentMailMergeRecipientFilter`、`DocumentMailMergeRecord`、`DocumentMailMergeSource` | 无邮件合并模型 |
| `OfficeSurfaceProps`、`OfficeTheme`、`OfficeFileAction` | 原生视图配置，文件操作和外围界面由宿主管理 |
| `OfficeEditorPreloadOptions`、`DocumentLayoutFont`、`DocumentEditorProps`、`MarkdownEditorProps`、`SpreadsheetEditorProps`、`PresentationEditorProps`、`PdfViewerProps` | 按前述组件表分别处理字体、容器和内容。无原组件属性注入 |
