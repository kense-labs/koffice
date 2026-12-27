import std;
import koffice_sdk;

const SDK_CHANGE: const u8[:] = """{"action":"type_text","text":"新内容"}""";
const SDK_BATCH: const u8[:] = """[{"action":"type_text","text":"甲"},{"action":"type_text","text":"乙"}]""";

fn test_sdk_transaction_is_atomic_and_save_is_revision_bound() {
    var rt = office::OfficeRuntime { .. };
    assert(office::open_bytes(rt,"md","data") == office::INVALID_HANDLE);
    let runtime = office::initialize(rt);
    assert(runtime > 0 && office::initialize(rt) == office::BUSY);
    let a = office::open_bytes(rt,"md","old");
    let b = office::open_bytes(rt,"md","other",true);
    assert(a > 0 && b > a && office::shutdown(rt) == office::BUSY);
    assert(office::execute(rt,b,0,SDK_CHANGE) == office::READ_ONLY);
    assert(office::apply_batch(rt,a,0,"[]") == office::REJECTED);
    let invalid = """[{"action":"type_text","text":"not visible"},{"action":"save","path":"/tmp"}]""";
    assert(office::apply_batch(rt,a,0,invalid) == office::REJECTED);
    assert(office::revision(rt,a) == 0 && !office::is_dirty(rt.sessions[0]));
    var bytes: u8[>..] = [];
    assert(office::export_bytes(rt,a,0,bytes) == 0 && bytes[..] == "old");
    assert(office::apply_batch(rt,a,0,SDK_BATCH) == 1);
    assert(office::execute(rt,a,0,SDK_CHANGE) == office::STALE);
    assert(office::acknowledge_save(rt,a,0) == office::STALE);
    assert(office::acknowledge_save(rt,a,1) == office::NO_EXPORT);
    assert(office::export_bytes(rt,a,1,bytes) == 0 && bytes[..] == "old\n甲\n乙\n");
    assert(office::acknowledge_save(rt,a,1) == 0 && !office::is_dirty(rt.sessions[0]));
    assert(office::acknowledge_save(rt,a,1) == office::NO_EXPORT);
    assert(office::undo(rt,a,1) == 2 && office::is_dirty(rt.sessions[0]));
    assert(office::undo(rt,a,2) == office::NO_HISTORY);
    assert(office::redo(rt,a,2) == 3 && !office::is_dirty(rt.sessions[0]));
    assert(office::undo(rt,a,3) == 4 && office::execute(rt,a,4,SDK_CHANGE) == 5);
    assert(office::redo(rt,a,5) == office::NO_HISTORY);
    assert(office::close(rt,a) == office::DIRTY && office::close(rt,a,true) == 0);
    assert(office::export_bytes(rt,b,0,bytes) == 0 && bytes[..] == "other" && rt.pool.len == bytes.len);
    assert(office::close(rt,b) == 0 && rt.pool.len == 0 && rt.snapshots.len == 0);
    assert(office::shutdown(rt) == 0 && office::initialize(rt) > b);
    let c = office::open_bytes(rt,"md","again");
    assert(c > b && office::close(rt,a,true) == office::INVALID_HANDLE);
    assert(office::close(rt,c) == 0 && office::shutdown(rt) == 0);
}

fn test_sdk_proposals_bind_preview_content_session_permission_revision_and_expiry() {
    var rt = office::OfficeRuntime { .. };
    assert(office::initialize(rt) > 0);
    let a = office::open_bytes(rt,"md","原文");
    let b = office::open_bytes(rt,"md","另一个");
    let attack = """[{"action":"type_text","text":"追加","approved":true}]""";
    assert(office::propose(rt,a,0,"bot",attack,30000) == office::REJECTED);
    let p = office::propose(rt,a,0,"bot",SDK_BATCH,30000);
    assert(p > 0 && office::revision(rt,a) == 0);
    let preview = office::preview(rt,a,p);
    assert(find(preview[..],SDK_BATCH) >= 0 && find(preview[..],"\"approved\":false") > 0);
    assert(office::apply_proposal(rt,a,p) == office::NEED_APPROVAL);
    assert(office::decide(rt,b,p,true) == office::STALE);
    assert(office::decide(rt,a,p,false) == 0 && office::apply_proposal(rt,a,p) == office::STALE);
    assert(office::content(rt,rt.sessions[0]) == "原文");
    let q = office::propose(rt,a,0,"agent",SDK_BATCH,30000);
    assert(q > p && office::decide(rt,a,q,true) == 0);
    assert(office::set_readonly(rt,a,true) == 0 && office::apply_proposal(rt,a,q) == office::READ_ONLY);
    assert(office::set_readonly(rt,a,false) == 0 && office::apply_proposal(rt,a,q) == office::STALE);
    let r = office::propose(rt,a,0,"agent",SDK_BATCH,30000);
    assert(r > q && office::decide(rt,a,r,true) == 0);
    assert(office::execute(rt,a,0,SDK_CHANGE) == 1 && office::apply_proposal(rt,a,r) == office::STALE);
    let expired = office::propose(rt,a,1,"agent",SDK_BATCH,30000);
    assert(expired > r && office::decide(rt,a,expired,true) == 0);
    rt.sessions[0].expires = 0;
    assert(office::apply_proposal(rt,a,expired) == office::EXPIRED);
    let next = office::propose(rt,a,1,"agent",SDK_BATCH,30000);
    assert(next > expired && office::decide(rt,a,next,true) == 0);
    assert(office::apply_proposal(rt,a,next) == 2 && office::apply_proposal(rt,a,next) == office::STALE);
    assert(office::content(rt,rt.sessions[0]) == "原文\n新内容\n甲\n乙\n");
    assert(office::undo(rt,a,2) == 3 && office::content(rt,rt.sessions[0]) == "原文\n新内容\n");
    assert(office::content(rt,rt.sessions[1]) == "另一个");
    assert(office::close(rt,a,true) == 0 && office::close(rt,b) == 0);
}

fn test_sdk_editor_lifetime_and_bounded_history() {
    var rt = office::OfficeRuntime { .. };
    assert(office::initialize(rt) > 0);
    let a = office::create_document(rt,"md");
    let viewer = office::create_viewer(rt,a);
    assert(office::mount(rt,viewer,1,1) == office::INVALID_ARGUMENT);
    assert(office::mount(rt,viewer,960,640) == 0);
    assert(office::dispatch_input(rt,viewer,a,0,SDK_CHANGE) == office::READ_ONLY);
    assert(office::destroy_editor(rt,viewer) == office::BUSY && office::close(rt,a,true) == office::BUSY);
    assert(office::unmount(rt,viewer) == 0 && office::destroy_editor(rt,viewer) == 0);
    assert(office::mount(rt,viewer,960,640) == office::INVALID_HANDLE);
    for i in 40 { assert(office::execute(rt,a,i,SDK_CHANGE) == i+1); }
    assert(rt.snapshots.len == office::HISTORY_LIMIT+1);
    for i in office::HISTORY_LIMIT { assert(office::undo(rt,a,i+40) == i+41); }
    assert(office::undo(rt,a,40+office::HISTORY_LIMIT) == office::NO_HISTORY);
    assert(office::close(rt,a,true) == 0 && rt.pool.len == 0);
}

fn test_sdk_event_loss_is_explicit_and_session_storage_reclaimed() {
    var rt = office::OfficeRuntime { .. };
    assert(office::initialize(rt) > 0);
    var old = 0;
    for _ in 10000 {
        let id = office::open_bytes(rt,"md","tiny");
        assert(id > old && office::revision(rt,old) == office::INVALID_HANDLE);
        assert(office::close(rt,id) == 0 && rt.snapshots.len == 0 && rt.pool.len == 0);
        old = id;
    }
    let gap = office::poll_event(rt);
    assert(find(gap[..],"EventsDropped") > 0 && rt.events.len <= 1024);
    assert(office::shutdown(rt) == 0);
}

fn test_sdk_queued_input_cannot_cross_a_session_switch() {
    var rt = office::OfficeRuntime { .. };
    assert(office::initialize(rt) > 0);
    let first = office::open_bytes(rt,"md","first");
    let second = office::open_bytes(rt,"md","second");
    let editor = office::create_editor(rt,first);
    assert(office::mount(rt,editor,800,600) == 0 && office::set_session(rt,editor,second) == 0);
    assert(office::dispatch_input(rt,editor,first,0,SDK_CHANGE) == office::STALE);
    assert(office::revision(rt,first) == 0 && office::revision(rt,second) == 0);
    assert(office::dispatch_input(rt,editor,second,0,SDK_CHANGE) == 1);
    assert(office::content(rt,rt.sessions[0]) == "first");
    assert(office::unmount(rt,editor) == 0 && office::destroy_editor(rt,editor) == 0);
    assert(office::close(rt,first) == 0 && office::close(rt,second,true) == 0);
}
