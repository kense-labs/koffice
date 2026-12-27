import std;
import os;
import koffice_sdk;
fn await_job(rt: office::OfficeRuntime&, id: i64) -> i64 {
    for i in 10000 {
        let status = office::task_poll(rt,id);
        if status != office::BUSY { return status; }
        sleep_ms(1);
    }
    return office::BUSY;
}

fn test_sdk_job_lifecycle() {
    var rt = office::OfficeRuntime { .. };
    assert(office::initialize(rt) > 0);
    let id = office::open_bytes(rt,"md","abc");
    let work = office::task_start(rt,id,0,"inspect");
    assert(work > 0 && await_job(rt,work) == office::OK);
    assert(office::task_release(rt,work) == office::OK);
    assert(office::close(rt,id) == 0 && office::shutdown(rt) == 0);
}

fn test_async_mutations_check_epoch_revision_and_cancel_before_publish() {
    var rt = office::OfficeRuntime { .. };
    assert(office::initialize(rt) > 0);
    let id = office::open_bytes(rt,"md","abc");
    let batch = """[{"action":"type_text","text":"y"},{"action":"type_text","text":"z"}]""";
    let a = office::task_start(rt,id,0,"batch",batch);
    let b = office::task_start(rt,id,0,"batch",batch);
    let c = office::task_start(rt,id,0,"query","abc");
    let d = office::task_start(rt,id,0,"inspect");
    assert(a > 0 && b > a && c > b && d > c);
    assert(office::task_start(rt,id,0,"inspect") == office::LIMIT);
    assert(office::close(rt,id,true) == office::BUSY);
    assert(office::task_release(rt,a) == office::BUSY);
    assert(office::task_cancel(rt,b) == 0);
    assert(await_job(rt,b) == office::CANCELLED);
    assert(office::revision(rt,id) == 0);
    assert(await_job(rt,c) == 0 && await_job(rt,a) == 0);
    assert(office::task_poll(rt,a) == 0 && office::revision(rt,id) == 1);
    assert(office::content(rt,rt.sessions[0]) == "abc\ny\nz\n");
    assert(await_job(rt,d) == office::STALE);
    assert(office::task_release(rt,c) == 0);
    var bytes: u8[>..] = [];
    assert(office::task_result(rt,a,bytes) == 0 && bytes[..] == """{"revision":1}""");
    assert(office::task_cancel(rt,a) == office::STALE);
    assert(office::task_release(rt,a) == 0 && office::task_release(rt,a) == office::INVALID_HANDLE);
    assert(office::task_release(rt,b) == 0 && office::task_release(rt,d) == 0);
    let grant = office::task_start(rt,id,1,"batch",batch);
    assert(office::set_readonly(rt,id,true) == 0);
    assert(office::task_start(rt,id,1,"batch",batch) == office::READ_ONLY);
    assert(office::set_readonly(rt,id,false) == 0);
    assert(await_job(rt,grant) == office::STALE && office::task_release(rt,grant) == 0);
    let bad = office::task_start(rt,id,1,"batch","""[{"action":"type_text","text":"leak"},{}]""");
    assert(await_job(rt,bad) == office::REJECTED && office::revision(rt,id) == 1);
    assert(office::task_release(rt,bad) == 0 && rt.results.len == 0);
    assert(office::undo(rt,id,1) == 2 && office::content(rt,rt.sessions[0]) == "abc");
    assert(office::close(rt,id) == 0 && office::shutdown(rt) == 0);
}

fn test_storage_ticket_matches_export_and_never_marks_newer_content_saved() {
    var rt = office::OfficeRuntime { .. };
    var bytes: u8[>..] = [];
    assert(office::initialize(rt) > 0);
    let id = office::open_bytes(rt,"md","old");
    assert(office::storage_bind(rt,id,"v1") == 0);
    assert(office::storage_bind(rt,id,"other") == office::STORAGE_CONFLICT);
    let command = """{"action":"type_text","text":"hi"}""";
    assert(office::execute(rt,id,0,command) == 1);
    assert(office::storage_begin(rt,id,0,"v1") == office::STALE);
    assert(office::storage_begin(rt,id,1,"other") == office::STORAGE_CONFLICT);
    let a = office::storage_begin(rt,id,1,"v1");
    assert(a > 0 && office::storage_begin(rt,id,1,"v1") == office::BUSY);
    assert(office::storage_finish(rt,id,a,0,"v2") == office::NO_EXPORT);
    assert(office::storage_export(rt,id,a,bytes) == 0 && bytes[..] == "old\nhi\n");
    assert(office::close(rt,id,true) == office::BUSY);
    assert(office::execute(rt,id,1,command) == 2);
    assert(office::storage_export(rt,id,a,bytes) == office::STALE);
    assert(office::storage_finish(rt,id,a,0,"v2") == 0 && office::is_dirty(rt.sessions[0]));
    assert(office::storage_finish(rt,id,a,0,"v2") == office::STALE);
    assert(office::storage_begin(rt,id,2,"v1") == office::STORAGE_CONFLICT);
    let b = office::storage_begin(rt,id,2,"v2");
    assert(office::storage_finish(rt,id,b,office::STORAGE_CONFLICT) == office::STORAGE_CONFLICT);
    assert(office::is_dirty(rt.sessions[0]));
    assert(office::export_bytes(rt,id,2,bytes) == 0 && office::acknowledge_save(rt,id,2) == office::STORAGE_CONFLICT);
    let c = office::storage_begin(rt,id,2,"v2");
    assert(office::set_readonly(rt,id,true) == 0 && office::set_readonly(rt,id,false) == 0);
    assert(office::storage_export(rt,id,c,bytes) == office::STALE);
    assert(office::storage_finish(rt,id,c,office::CANCELLED) == office::CANCELLED);
    assert(office::undo(rt,id,2) == 3 && !office::is_dirty(rt.sessions[0]));
    assert(office::close(rt,id) == 0 && office::shutdown(rt) == 0);
}
