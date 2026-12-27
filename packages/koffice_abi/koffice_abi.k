// K 0.9.2 owns a single runtime per library load. Host calls k_init/k_exit
// and every entry on the owner thread. All slices belong to the caller.
import std;
import kgpui;
import koffice_sdk;
import koffice_surface;

// K 0.9.2 includes the first module global in the capture set for the
// document writer. It must be flat. Root owners cannot cross worker
// boundaries. The build checks the emitted capture sizes before linking.
var font_ready = false;
var runtime = office::OfficeRuntime { .. };
var fonts = kgpui_window::FontBundle { .. };
var room_workspace = koffice_workspace::DesktopWorkspace { .. };
var room_id: i64 = 0;
fn connected(id: i64) -> bool { return id > 0 && id == room_id; }

fn alive(id: i64) -> bool { return id > 0 && runtime.id == id; }

fn copy_bytes(data: const u8[:], out: u8[:]) -> i64 {
    if out.len < 0 { return office::INVALID_ARGUMENT; }
    if out.len >= data.len {
        for i in data.len { out[i] = data[i]; }
    }
    return data.len;
}

export fn ko_v1_runtime_create() -> i64 { return office::initialize(runtime); }

export fn ko_v1_runtime_destroy(rt: i64) -> i64 {
    if !alive(rt) { return office::INVALID_HANDLE; }
    if room_id > 0 { return office::BUSY; }
    let status = office::shutdown(runtime);
    if status == office::OK { font_ready = false; }
    return status;
}

export fn ko_v1_runtime_capabilities(rt: i64, out: u8[:]) -> i64 {
    if !alive(rt) { return office::INVALID_HANDLE; }
    return copy_bytes(office::capabilities(),out);
}

export fn ko_v1_runtime_fonts(rt: i64, path: const u8[:]) -> i64 {
    if !alive(rt) { return office::INVALID_HANDLE; }
    if path.len <= 0 || path.len > 4096 || contains(path,0) { return office::INVALID_ARGUMENT; }
    font_ready = kgpui_window::load_fonts(fonts,path);
    if !font_ready { return office::INVALID_FILE; }
    return office::OK;
}

export fn ko_v1_error_message(status: i64, out: u8[:]) -> i64 {
    return copy_bytes(office::error_message(status),out);
}

export fn ko_v1_event_poll(rt: i64, out: u8[:]) -> i64 {
    if !alive(rt) { return office::INVALID_HANDLE; }
    let event = office::peek_event(runtime);
    let len = copy_bytes(event[..],out);
    if len > 0 && len <= out.len { office::consume_event(runtime); }
    return len;
}

export fn ko_v1_session_open(rt: i64, kind: const u8[:], data: const u8[:], readonly: i64) -> i64 {
    if !alive(rt) { return office::INVALID_HANDLE; }
    if kind.len <= 0 || data.len < 0 || readonly < 0 || readonly > 1 { return office::INVALID_ARGUMENT; }
    return office::open_bytes(runtime,kind,data,readonly == 1);
}

export fn ko_v1_session_create(rt: i64, kind: const u8[:]) -> i64 {
    if !alive(rt) { return office::INVALID_HANDLE; }
    if kind.len <= 0 { return office::INVALID_ARGUMENT; }
    return office::create_document(runtime,kind);
}

export fn ko_v1_session_close(id: i64, discard: i64) -> i64 {
    if discard < 0 || discard > 1 { return office::INVALID_ARGUMENT; }
    return office::close(runtime,id,discard == 1);
}

export fn ko_v1_session_readonly(id: i64, readonly: i64) -> i64 {
    if readonly < 0 || readonly > 1 { return office::INVALID_ARGUMENT; }
    return office::set_readonly(runtime,id,readonly == 1);
}

export fn ko_v1_session_revision(id: i64) -> i64 { return office::revision(runtime,id); }

export fn ko_v1_session_snapshot(id: i64, out: u8[:]) -> i64 {
    if office::locate(runtime,id) < 0 { return office::INVALID_HANDLE; }
    let result = office::snapshot(runtime,id);
    return copy_bytes(result[..],out);
}

export fn ko_v1_session_inspect(id: i64, out: u8[:]) -> i64 {
    if office::locate(runtime,id) < 0 { return office::INVALID_HANDLE; }
    let result = office::inspect(runtime,id);
    if result.len == 0 { return office::INVALID_FILE; }
    return copy_bytes(result[..],out);
}

export fn ko_v1_session_query(id: i64, term: const u8[:], out: u8[:]) -> i64 {
    if office::locate(runtime,id) < 0 { return office::INVALID_HANDLE; }
    if term.len <= 0 { return office::INVALID_ARGUMENT; }
    let result = office::query(runtime,id,term);
    if result.len == 0 { return office::INVALID_ARGUMENT; }
    return copy_bytes(result[..],out);
}

export fn ko_v1_session_execute(id: i64, expected: i64, command: const u8[:]) -> i64 {
    if command.len <= 0 { return office::INVALID_ARGUMENT; }
    return office::execute(runtime,id,expected,command);
}

export fn ko_v1_session_apply_batch(id: i64, expected: i64, batch: const u8[:]) -> i64 {
    if batch.len <= 0 { return office::INVALID_ARGUMENT; }
    return office::apply_batch(runtime,id,expected,batch);
}

export fn ko_v1_session_undo(id: i64, expected: i64) -> i64 { return office::undo(runtime,id,expected); }
export fn ko_v1_session_redo(id: i64, expected: i64) -> i64 { return office::redo(runtime,id,expected); }

export fn ko_v1_session_export(id: i64, expected: i64, out: u8[:]) -> i64 {
    let i = office::locate(runtime,id);
    if i < 0 { return i; }
    let s = runtime.sessions[i];
    if expected != s.revision { return office::STALE; }
    let len = copy_bytes(office::content(runtime,s),out);
    if len >= 0 && len <= out.len { runtime.sessions[i].exported = expected; }
    return len;
}

export fn ko_v1_session_acknowledge_save(id: i64, expected: i64) -> i64 {
    return office::acknowledge_save(runtime,id,expected);
}

export fn ko_v1_ai_propose(id: i64, expected: i64, actor: const u8[:], batch: const u8[:], ttl_ms: i64) -> i64 {
    if actor.len <= 0 || batch.len <= 0 { return office::INVALID_ARGUMENT; }
    return office::propose(runtime,id,expected,actor,batch,ttl_ms);
}

export fn ko_v1_ai_preview(id: i64, proposal: i64, out: u8[:]) -> i64 {
    let status = office::proposal_status(runtime,id,proposal);
    if status < 0 { return status; }
    let result = office::preview(runtime,id,proposal);
    if result.len == 0 { return office::REJECTED; }
    return copy_bytes(result[..],out);
}

export fn ko_v1_ai_decide(id: i64, proposal: i64, approve: i64) -> i64 {
    if approve < 0 || approve > 1 { return office::INVALID_ARGUMENT; }
    return office::decide(runtime,id,proposal,approve == 1);
}

export fn ko_v1_ai_apply(id: i64, proposal: i64) -> i64 {
    return office::apply_proposal(runtime,id,proposal);
}

export fn ko_v1_editor_create(session: i64, viewer: i64) -> i64 {
    if viewer < 0 || viewer > 1 { return office::INVALID_ARGUMENT; }
    return office::create_editor(runtime,session,viewer == 1);
}

export fn ko_v1_editor_attach(id: i64, width: i64, height: i64) -> i64 {
    return office::mount(runtime,id,width,height);
}

export fn ko_v1_editor_configure(id: i64, dark: i64, english: i64, compact: i64) -> i64 {
    if dark < 0 || dark > 1 || english < 0 || english > 1 || compact < 0 || compact > 1 {
        return office::INVALID_ARGUMENT;
    }
    return office::configure(runtime,id,dark == 1,english == 1,compact == 1);
}

export fn ko_v1_editor_set_session(id: i64, session: i64) -> i64 { return office::set_session(runtime,id,session); }

export fn ko_v1_editor_dispatch(id: i64, session: i64, expected: i64, command: const u8[:]) -> i64 {
    if command.len <= 0 { return office::INVALID_ARGUMENT; }
    return office::dispatch_input(runtime,id,session,expected,command);
}

export fn ko_v1_editor_resize(id: i64, width: i64, height: i64) -> i64 {
    return office::resize(runtime,id,width,height);
}

export fn ko_v1_editor_render(id: i64, out: u8[:]) -> i64 {
    let i = office::editor_index(runtime,id);
    if i < 0 || !runtime.editors[i].attached { return office::INVALID_HANDLE; }
    if out.len < 0 { return office::INVALID_ARGUMENT; }
    if !font_ready { return office::RENDER_FAILED; }
    let n = runtime.editors[i].width * runtime.editors[i].height * 4;
    if out.len < n { return n; }
    var rgba: u8[>..] = [];
    let status = office::render(runtime,id,fonts,rgba);
    if status < 0 { return status; }
    if rgba.len != n { return office::RENDER_FAILED; }
    return copy_bytes(rgba[..],out);
}

export fn ko_v1_editor_detach(id: i64) -> i64 { return office::unmount(runtime,id); }
export fn ko_v1_editor_destroy(id: i64) -> i64 { return office::destroy_editor(runtime,id); }

export fn ko_v1_ai_preview_bytes(id: i64, proposal: i64, out: u8[:]) -> i64 {
    var data: u8[>..] = [];
    let result = office::preview_bytes(runtime,id,proposal,data);
    if result < 0 { return result; }
    return copy_bytes(data[..],out);
}

export fn ko_v1_session_bind_review(id: i64, tenant: const u8[:], document: const u8[:], reviewer: const u8[:]) -> i64 {
    return office::bind_review(runtime,id,tenant,document,reviewer);
}

export fn ko_v1_ai_review_decide(id: i64, proposal: i64, reviewer: const u8[:], digest: const u8[:], approve: i64) -> i64 {
    if reviewer.len <= 0 || digest.len != 64 || approve < 0 || approve > 1 { return office::INVALID_ARGUMENT; }
    return office::review_decide(runtime,id,proposal,reviewer,digest,approve == 1);
}

// Preview supports a single live room per C runtime. Room handles share
// the runtime generation sequence so closed rooms cannot alias new ones.
fn connect_room(rt: i64, kind: const u8[:], seed: const u8[:], port: i64,
        actor: const u8[:], host: const u8[:], ca_file: const u8[:], credential: const u8[:]) -> i64 {
    if !alive(rt) { return office::INVALID_HANDLE; }
    if room_id > 0 { return office::BUSY; }
    if port < 1 || port > 65535 || kind.len < 1 || seed.len < 0 || actor.len < 1 ||
       host.len < 0 || ca_file.len < 0 { return office::INVALID_ARGUMENT; }
    let result = office::room_connect(room_workspace,kind,seed,port as i32,actor,host,ca_file,credential);
    if result < 0 { return result; }
    room_id = office::next_id(runtime);
    return room_id;
}

export fn ko_v1_room_connect(rt: i64, kind: const u8[:], seed: const u8[:], port: i64,
        actor: const u8[:], host: const u8[:], ca_file: const u8[:]) -> i64 {
    return connect_room(rt,kind,seed,port,actor,host,ca_file,"");
}

export fn ko_v1_room_connect_controlled(rt: i64, kind: const u8[:], seed: const u8[:], port: i64,
        actor: const u8[:], host: const u8[:], ca_file: const u8[:], credential: const u8[:]) -> i64 {
    if credential.len < 16 || credential.len > 128 || host.len < 1 || ca_file.len < 1 { return office::INVALID_ARGUMENT; }
    return connect_room(rt,kind,seed,port,actor,host,ca_file,credential);
}

export fn ko_v1_room_draft_deadline(handle: i64) -> i64 {
    if !connected(handle) { return office::INVALID_HANDLE; }
    return office::room_draft_deadline(room_workspace);
}

export fn ko_v1_room_pull(handle: i64) -> i64 {
    if !connected(handle) { return office::INVALID_HANDLE; }
    return office::room_pull(room_workspace);
}

export fn ko_v1_room_submit(handle: i64, expected: i64, operation_id: const u8[:], command: const u8[:]) -> i64 {
    if !connected(handle) { return office::INVALID_HANDLE; }
    if command.len <= 0 || operation_id.len <= 0 { return office::INVALID_ARGUMENT; }
    return office::room_submit(room_workspace,expected,operation_id,command);
}

export fn ko_v1_room_export(handle: i64, expected: i64, out: u8[:]) -> i64 {
    if !connected(handle) { return office::INVALID_HANDLE; }
    if out.len < 0 { return office::INVALID_ARGUMENT; }
    var data: u8[>..] = [];
    let result = office::room_export(room_workspace,expected,data);
    if result < 0 { return result; }
    return copy_bytes(data[..],out);
}

export fn ko_v1_room_open_review(handle: i64, expected: i64, tenant: const u8[:], reviewer: const u8[:]) -> i64 {
    if !connected(handle) { return office::INVALID_HANDLE; }
    return office::room_open_review(room_workspace,runtime,expected,tenant,reviewer);
}

export fn ko_v1_room_apply(handle: i64, session: i64, proposal: i64) -> i64 {
    if !connected(handle) { return office::INVALID_HANDLE; }
    return office::room_apply(room_workspace,runtime,session,proposal);
}

export fn ko_v1_room_close(handle: i64) -> i64 {
    if !connected(handle) { return office::INVALID_HANDLE; }
    let result = office::room_close(room_workspace);
    if result == office::OK { room_id = 0; }
    return result;
}

// Only task_poll can publish the staged batch. Workers cannot access runtime.
export fn ko_v1_task_start(id: i64, expected: i64, action: const u8[:], argument: const u8[:]) -> i64 {
    if action.len <= 0 || action.len > 8 || argument.len < 0 { return office::INVALID_ARGUMENT; }
    return office::task_start(runtime,id,expected,action,argument);
}
export fn ko_v1_task_poll(request: i64) -> i64 { return office::task_poll(runtime,request); }
export fn ko_v1_task_cancel(request: i64) -> i64 { return office::task_cancel(runtime,request); }
export fn ko_v1_task_result(request: i64, out: u8[:]) -> i64 {
    var result: u8[>..] = [];
    let status = office::task_result(runtime,request,result);
    if status < 0 { return status; }
    return copy_bytes(result[..],out);
}
export fn ko_v1_task_release(request: i64) -> i64 { return office::task_release(runtime,request); }

export fn ko_v1_storage_bind(id: i64, version: const u8[:]) -> i64 {
    return office::storage_bind(runtime,id,version);
}
export fn ko_v1_storage_version(id: i64, out: u8[:]) -> i64 {
    let i = office::locate(runtime,id);
    if i < 0 { return i; }
    return copy_bytes(runtime.sessions[i].storage_version[..],out);
}
export fn ko_v1_storage_begin(id: i64, expected: i64, version: const u8[:]) -> i64 {
    return office::storage_begin(runtime,id,expected,version);
}
export fn ko_v1_storage_export(id: i64, ticket: i64, out: u8[:]) -> i64 {
    let i = office::storage_check(runtime,id,ticket);
    if i < 0 { return i; }
    let len = copy_bytes(office::content(runtime,runtime.sessions[i]),out);
    if len >= 0 && out.len > 0 && len <= out.len { runtime.sessions[i].save_exported = true; }
    return len;
}
export fn ko_v1_storage_finish(id: i64, ticket: i64, status: i64, version: const u8[:]) -> i64 {
    return office::storage_finish(runtime,id,ticket,status,version);
}

export fn ko_v1_room_prepare(handle: i64, expected: i64, operation_id: const u8[:],
        command: const u8[:], out: u8[:]) -> i64 {
    if !connected(handle) { return office::INVALID_HANDLE; }
    if command.len <= 0 || operation_id.len <= 0 || out.len < 0 { return office::INVALID_ARGUMENT; }
    var data: u8[>..] = [];
    let result = office::room_prepare(room_workspace,expected,operation_id,command,data);
    if result < 0 { return result; }
    return copy_bytes(data[..],out);
}

export fn ko_v1_room_resume(handle: i64, record: const u8[:]) -> i64 {
    if !connected(handle) { return office::INVALID_HANDLE; }
    return office::room_resume(room_workspace,record);
}

export fn ko_v1_room_draft_copy(handle: i64, record: const u8[:], out: u8[:]) -> i64 {
    if !connected(handle) { return office::INVALID_HANDLE; }
    if out.len < 0 { return office::INVALID_ARGUMENT; }
    var data: u8[>..] = [];
    let result = office::room_draft_copy(room_workspace,record,data);
    if result < 0 { return result; }
    return copy_bytes(data[..],out);
}

export fn ko_v1_editor_pointer(id: i64, session: i64, expected: i64, x: i64, y: i64, extend: i64) -> i64 {
    return office::editor_pointer(runtime,id,session,expected,x,y,extend);
}

export fn ko_v1_editor_selection(id: i64, out: u8[:]) -> i64 {
    if out.len < 0 { return office::INVALID_ARGUMENT; }
    var data: u8[>..] = [];
    let result = office::editor_selection(runtime,id,data);
    if result < 0 { return result; }
    return copy_bytes(data[..],out);
}
