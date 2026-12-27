# KOffice SDK 0.1.0-preview.6 公共接口

由 `sdk/contract.json` 生成。调用约定和示例见 [SDK 手册](README.md)。

## 运行时和事件

在初始化线程串行调用，轮询事件时处理 EventsDropped 并刷新快照。

```c
int64_t ko_v1_runtime_create(void);
int64_t ko_v1_runtime_destroy(int64_t rt);
int64_t ko_v1_runtime_capabilities(int64_t rt, ko_bytes out);
int64_t ko_v1_runtime_fonts(int64_t rt, ko_bytes path);
int64_t ko_v1_error_message(int64_t status, ko_bytes out);
int64_t ko_v1_event_poll(int64_t rt, ko_bytes out);
```

## 文档和会话

操作须携带当前版本。导出保留脏标志，保存成功后确认。

```c
int64_t ko_v1_session_open(int64_t rt, ko_bytes kind, ko_bytes data, int64_t readonly);
int64_t ko_v1_session_create(int64_t rt, ko_bytes kind);
int64_t ko_v1_session_close(int64_t id, int64_t discard);
int64_t ko_v1_session_readonly(int64_t id, int64_t readonly);
int64_t ko_v1_session_revision(int64_t id);
int64_t ko_v1_session_snapshot(int64_t id, ko_bytes out);
int64_t ko_v1_session_inspect(int64_t id, ko_bytes out);
int64_t ko_v1_session_query(int64_t id, ko_bytes term, ko_bytes out);
int64_t ko_v1_session_execute(int64_t id, int64_t expected, ko_bytes command);
int64_t ko_v1_session_apply_batch(int64_t id, int64_t expected, ko_bytes batch);
int64_t ko_v1_session_undo(int64_t id, int64_t expected);
int64_t ko_v1_session_redo(int64_t id, int64_t expected);
int64_t ko_v1_session_export(int64_t id, int64_t expected, ko_bytes out);
int64_t ko_v1_session_acknowledge_save(int64_t id, int64_t expected);
int64_t ko_v1_session_bind_review(int64_t id, ko_bytes tenant, ko_bytes document, ko_bytes reviewer);
```

## 建议与审批

指定审批后由可信宿主核验身份和摘要，只有被批准的版本允许应用。

```c
int64_t ko_v1_ai_review_decide(int64_t id, int64_t proposal, ko_bytes reviewer, ko_bytes digest, int64_t approve);
int64_t ko_v1_ai_propose(int64_t id, int64_t expected, ko_bytes actor, ko_bytes batch, int64_t ttl_ms);
int64_t ko_v1_ai_preview(int64_t id, int64_t proposal, ko_bytes out);
int64_t ko_v1_ai_preview_bytes(int64_t id, int64_t proposal, ko_bytes out);
int64_t ko_v1_ai_decide(int64_t id, int64_t proposal, int64_t approve);
int64_t ko_v1_ai_apply(int64_t id, int64_t proposal);
```

## 协作

单运行时支持一个同步房间。使用同一操作编号对账，审批提交须核对指定版本。

```c
int64_t ko_v1_room_connect(int64_t rt, ko_bytes kind, ko_bytes seed, int64_t port, ko_bytes actor, ko_bytes host, ko_bytes ca_file);
int64_t ko_v1_room_pull(int64_t handle);
int64_t ko_v1_room_submit(int64_t handle, int64_t expected, ko_bytes operation_id, ko_bytes command);
int64_t ko_v1_room_export(int64_t handle, int64_t expected, ko_bytes out);
int64_t ko_v1_room_open_review(int64_t handle, int64_t expected, ko_bytes tenant, ko_bytes reviewer);
int64_t ko_v1_room_apply(int64_t handle, int64_t session, int64_t proposal);
int64_t ko_v1_room_close(int64_t handle);
```

## 受控房间与报表选区

受控房间使用连接独立凭据。草稿授权截止时间采用 Unix 毫秒，未获授权和已过期返回负状态码。报表指针以当前帧左上角为原点，extend 为 0 或 1，读取选区得到 JSON。

```c
int64_t ko_v1_room_connect_controlled(int64_t rt, ko_bytes kind, ko_bytes seed, int64_t port, ko_bytes actor, ko_bytes host, ko_bytes ca_file, ko_bytes credential);
int64_t ko_v1_room_draft_deadline(int64_t handle);
int64_t ko_v1_editor_pointer(int64_t id, int64_t session, int64_t expected, int64_t x, int64_t y, int64_t extend);
int64_t ko_v1_editor_selection(int64_t id, ko_bytes out);
```

## 人工离线草稿

断线时在已连接的文档会话准备人工操作。重连后按顺序补交，冲突时保留记录，并对照草稿副本与在线版本。

```c
int64_t ko_v1_room_prepare(int64_t handle, int64_t expected, ko_bytes operation_id, ko_bytes command, ko_bytes out);
int64_t ko_v1_room_resume(int64_t handle, ko_bytes record);
int64_t ko_v1_room_draft_copy(int64_t handle, ko_bytes record, ko_bytes out);
```

## 嵌入编辑器

先挂载再输入，切换标签页后丢弃旧输入。

```c
int64_t ko_v1_editor_create(int64_t session, int64_t viewer);
int64_t ko_v1_editor_attach(int64_t id, int64_t width, int64_t height);
int64_t ko_v1_editor_configure(int64_t id, int64_t dark, int64_t english, int64_t compact);
int64_t ko_v1_editor_set_session(int64_t id, int64_t session);
int64_t ko_v1_editor_dispatch(int64_t id, int64_t session, int64_t expected, ko_bytes command);
int64_t ko_v1_editor_resize(int64_t id, int64_t width, int64_t height);
int64_t ko_v1_editor_render(int64_t id, ko_bytes out);
int64_t ko_v1_editor_detach(int64_t id);
int64_t ko_v1_editor_destroy(int64_t id);
```

## 后台任务

启动后获得请求编号。轮询至终态，成功后读取结果并释放。后台任务仅用于可信宿主，AI 提案走独立审批流程。

```c
int64_t ko_v1_task_start(int64_t id, int64_t expected, ko_bytes action, ko_bytes argument);
int64_t ko_v1_task_poll(int64_t request);
int64_t ko_v1_task_cancel(int64_t request);
int64_t ko_v1_task_result(int64_t request, ko_bytes out);
int64_t ko_v1_task_release(int64_t request);
```

## 宿主条件保存

绑定存储版本，开始保存并导出。宿主执行条件写入后按实际结果回传票据。冲突须保留草稿，未确定写入结果时先向存储提供者对账。

```c
int64_t ko_v1_storage_bind(int64_t id, ko_bytes version);
int64_t ko_v1_storage_version(int64_t id, ko_bytes out);
int64_t ko_v1_storage_begin(int64_t id, int64_t expected, ko_bytes version);
int64_t ko_v1_storage_export(int64_t id, int64_t ticket, ko_bytes out);
int64_t ko_v1_storage_finish(int64_t id, int64_t ticket, int64_t status, ko_bytes version);
```

## 状态码

| 名称 | 值 |
|---|---:|
| `KO_OK` | 0 |
| `KO_INVALID_HANDLE` | -1 |
| `KO_INVALID_ARGUMENT` | -2 |
| `KO_INVALID_FILE` | -3 |
| `KO_READ_ONLY` | -4 |
| `KO_STALE` | -5 |
| `KO_DIRTY` | -6 |
| `KO_LIMIT` | -7 |
| `KO_REJECTED` | -8 |
| `KO_NO_HISTORY` | -9 |
| `KO_NO_EXPORT` | -10 |
| `KO_BUSY` | -11 |
| `KO_NEED_APPROVAL` | -12 |
| `KO_EXPIRED` | -13 |
| `KO_RENDER_FAILED` | -14 |
| `KO_COMMIT_UNKNOWN` | -15 |
| `KO_CANCELLED` | -16 |
| `KO_STORAGE_CONFLICT` | -17 |
