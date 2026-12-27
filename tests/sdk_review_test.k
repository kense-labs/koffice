import std;
import koffice_sdk;

const REVIEW_BATCH: const u8[:] = """[{"action":"type_text","text":"private-body"}]""";

fn test_review_reassignment_and_authenticated_result_binding() {
    var rt = office::OfficeRuntime { .. };
    assert(office::initialize(rt) > 0);
    let id = office::open_bytes(rt,"md","original\n");
    assert(office::bind_review(rt,id,"acme","🔏","audit\n") == office::INVALID_ARGUMENT);
    assert(office::bind_review(rt,id,"acme","contract/42","reviewer-1") == 0);
    let proposal = office::propose(rt,id,0,"bot",REVIEW_BATCH,60000);
    let digest = rt.sessions[0].review_digest;
    assert(proposal > 0 && digest.len == 64);
    assert(find(office::preview(rt,id,proposal)[..],digest[..]) >= 0);
    assert(office::bind_review(rt,id,"other","contract/42","reviewer-1") == office::REJECTED);
    assert(office::decide(rt,id,proposal,true) == office::REJECTED);
    assert(office::review_decide(rt,id,proposal,"bot",digest[..],true) == office::REJECTED);
    assert(office::review_decide(rt,id,proposal,"reviewer-1",digest[..],true) == 0);
    assert(office::bind_review(rt,id,"acme","contract/42","reviewer-2") == 0);
    assert(office::bind_review(rt,id,"acme","contract/42","reviewer-1") == 0);
    assert(office::apply_proposal(rt,id,proposal) == office::STALE);
    let next = office::propose(rt,id,0,"bot",REVIEW_BATCH,60000);
    let updated = rt.sessions[0].review_digest;
    assert(updated.len == 64 && updated[..] != digest[..]);
    assert(office::review_decide(rt,id,next,"reviewer-1",digest[..],true) == office::REJECTED);
    assert(office::apply_proposal(rt,id,next) == office::NEED_APPROVAL);
    assert(office::review_decide(rt,id,next,"reviewer-1",updated[..],true) == 0);
    assert(office::apply_proposal(rt,id,next) == 1);
    assert(office::content(rt,rt.sessions[0]) == "original\nprivate-body\n");
    var receipts = 0;
    while rt.events.len > 0 {
        let event = office::poll_event(rt);
        assert(find(event[..],"private-body") < 0);
        if find(event[..],updated[..]) >= 0 {
            assert(find(event[..],"reviewer-1") >= 0 && find(event[..],"contract/42") >= 0);
            receipts++;
        }
    }
    assert(receipts == 3);
}

fn test_sdk_delta_history_is_reversible_across_interleaved_sessions() {
    var rt = office::OfficeRuntime { pool_limit: 400, .. };
    assert(office::initialize(rt) > 0);
    let prefix = "The first part of a long text containing some unchanged data.";
    let suffix = "The final part of an edited document containing a footer.\n";
    let seed = str(prefix,"中文",suffix);
    let a = office::open_bytes(rt,"md",seed[..]);
    let b = office::open_bytes(rt,"md","B\n");
    assert(office::execute(rt,b,0,"""{"action":"type_text","text":"other"}""") == 1);
    for n in 20 {
        let value = str(prefix,n,suffix);
        assert(office::publish(rt,0,value[..],0) == n+1);
        if n == 5 { assert(office::undo(rt,b,1) == 2); }
    }
    assert(rt.pool.len < 220);
    let q = office::propose(rt,b,2,"bot",REVIEW_BATCH,60000);
    assert(q > 0);
    for n in 20 {
        assert(office::undo(rt,a,n+20) == n+21);
        if n < 19 { assert(office::content(rt,rt.sessions[0]) == str(prefix,18-n,suffix)[..]); }
    }
    assert(!office::is_dirty(rt.sessions[0]) && office::content(rt,rt.sessions[0]) == seed[..]);
    assert(office::decide(rt,b,q,true) == 0 && office::apply_proposal(rt,b,q) == 3);
    for n in 20 { assert(office::redo(rt,a,n+40) == n+41); }
    assert(office::content(rt,rt.sessions[0]) == str(prefix,19,suffix)[..]);
    assert(office::content(rt,rt.sessions[1]) == "B\nprivate-body\n");
    assert(office::close(rt,a,true) == 0 && office::undo(rt,b,3) == 4);
    assert(office::content(rt,rt.sessions[0]) == "B\n");
}

fn test_sdk_budget_eviction_never_skips_a_delta_or_steals_another_cursor() {
    var rt = office::OfficeRuntime { pool_limit: 11, .. };
    assert(office::initialize(rt) > 0);
    let a = office::open_bytes(rt,"md","aaa");
    let b = office::open_bytes(rt,"md","BB");
    assert(office::publish(rt,0,"bbbb",0) == 1);
    assert(office::publish(rt,0,"ccccc",0) == 2);
    assert(office::publish(rt,0,"too long to fit",0) == office::LIMIT);
    assert(office::revision(rt,a) == 2 && office::content(rt,rt.sessions[0]) == "ccccc");
    assert(office::undo(rt,a,2) == 3 && office::content(rt,rt.sessions[0]) == "bbbb");
    assert(office::undo(rt,a,3) == office::NO_HISTORY);
    assert(office::revision(rt,b) == 0 && office::content(rt,rt.sessions[1]) == "BB");
}
