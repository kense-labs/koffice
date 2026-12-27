// The worker owns a snapshot. Only the runtime thread can publish its result.
// A separate, private channel per request avoids a process-global reply queue.
namespace office;
import std;
import channel;
import koffice_session;
import .runtime;
import .transactions;
import .contract;

thread_fn compute_task(inbox: u64, outbox: u64) {
    let input = channel::ByteChannel { id: inbox };
    let reply = channel::ByteChannel { id: outbox };
    var source: u8[>..] = [];
    var kind: u8[>..] = [];
    var action: u8[>..] = [];
    var argument: u8[>..] = [];
    if channel::try_recv(input,kind) != 1 || channel::try_recv(input,action) != 1 ||
       channel::try_recv(input,source) != 1 || channel::try_recv(input,argument) != 1 { return; }
    var bytes: u8[>..] = [];
    if action[..] == "inspect" {
        bytes = session_engine::inspect_json(kind[..],source[..]);
    } else if action[..] == "query" {
        bytes = session_engine::query_json(kind[..],source[..],argument[..]);
    } else {
        bytes = simulate(kind[..],source[..],argument[..]);
    }
    if bytes.len > 0 { let _ = channel::try_send(reply,bytes[..]); }
}

// Even a contained parsing failure signals completion to a nonblocking poll.
thread_fn supervise_task(worker: i64, inbox: u64, outbox: u64) {
    let _ = thread_wait(worker);
    channel::release(channel::ByteChannel { id: inbox });
    channel::close(channel::ByteChannel { id: outbox });
}

fn task_index(rt: const OfficeRuntime&, request: i64) -> i64 {
    for i in rt.jobs.len { if rt.jobs[i].id == request { return i; } }
    return INVALID_HANDLE;
}

fn task_start(rt: OfficeRuntime&, id: i64, expected: i64, action: const u8[:],
              argument: const u8[:] = "") -> i64 {
    let i = locate(rt,id);
    if i < 0 { return i; }
    let s = rt.sessions[i];
    if expected != s.revision { return STALE; }
    if rt.jobs.len >= TASK_LIMIT { return LIMIT; }
    if action == "batch" {
        let status = writable(rt,id,expected);
        if status < 0 { return status; }
        if argument.len <= 0 || argument.len > 1048576 { return INVALID_ARGUMENT; }
    } else if action == "query" {
        if argument.len <= 0 || argument.len > session_engine::MAX_QUERY { return INVALID_ARGUMENT; }
    } else if action != "inspect" || argument.len != 0 { return INVALID_ARGUMENT; }
    let input = channel::open_bytes(4,session_engine::MAX_INPUT);
    if input.id == 0 { return LIMIT; }
    if channel::try_send(input,s.kind[..]) != 1 || channel::try_send(input,action) != 1 ||
       channel::try_send(input,content(rt,s)) != 1 || channel::try_send(input,argument) != 1 {
        channel::release(input);
        return LIMIT;
    }
    let reply = channel::open_bytes(1,session_engine::MAX_INPUT);
    if reply.id == 0 { channel::release(input); return LIMIT; }
    // Start siblings from the owner thread. Nested spawns in a dynamically
    // loaded K 0.9.2 runtime are unsafe on macOS arm64.
    let child = thread_spawn_contained(compute_task,input.id,reply.id);
    let worker = thread_spawn(supervise_task,child,input.id,reply.id);
    let ticket = next_id(rt);
    rt.jobs.push(OfficeTask { id: ticket, owner: id, base: expected, epoch: s.access_epoch,
        worker: worker, channel_id: reply.id, mutation: action == "batch", .. });
    emit(rt,s,"TaskStarted",0,ticket);
    return ticket;
}

fn task_cancel(rt: OfficeRuntime&, request: i64) -> i64 {
    let j = task_index(rt,request);
    if j < 0 { return j; }
    if rt.jobs[j].status != BUSY { return STALE; }
    rt.jobs[j].cancelled = true;
    return OK;
}

// Poll is the commit point for an asynchronous edit. Once terminal, repeat
// polls are read-only, even if the session has advanced since completion.
fn task_poll(rt: OfficeRuntime&, request: i64) -> i64 {
    let j = task_index(rt,request);
    if j < 0 { return j; }
    var job = rt.jobs[j];
    if job.status != BUSY { return job.status; }
    let reply = channel::ByteChannel { id: job.channel_id };
    if !channel::is_closed(reply) { return BUSY; }
    let done = thread_wait(job.worker);
    var bytes: u8[>..] = [];
    let received = channel::try_recv(reply,bytes);
    channel::release(reply);
    let i = locate(rt,job.owner);
    let s = rt.sessions[i];
    if job.cancelled { job.status = CANCELLED; }
    else if job.epoch != s.access_epoch || job.base != s.revision { job.status = STALE; }
    else if !done || received != 1 || bytes.len == 0 { job.status = REJECTED; }
    else if job.mutation {
        let status = writable(rt,s.id,job.base);
        job.status = if status < 0 { status } else { publish(rt,i,bytes[..],0) };
        if job.status > 0 { bytes = str("{\"revision\":",job.status,"}"); job.status = OK; }
    } else { job.status = OK; }
    if job.status == OK {
        job.offset = rt.results.len;
        job.size = bytes.len;
        rt.results.append(bytes[..]);
    }
    rt.jobs[j] = job;
    let event = if job.status == OK { "TaskCompleted" } else if job.status == CANCELLED { "TaskCancelled" } else { "TaskFailed" };
    emit(rt,rt.sessions[i],event,0,request,job.status);
    return job.status;
}

fn task_result(rt: const OfficeRuntime&, request: i64, out: u8[>..]&) -> i64 {
    let j = task_index(rt,request);
    if j < 0 { return j; }
    let job = rt.jobs[j];
    if job.status != OK { return job.status; }
    out.clear();
    out.append(rt.results[job.offset..job.offset+job.size]);
    return OK;
}

fn task_release(rt: OfficeRuntime&, request: i64) -> i64 {
    let j = task_index(rt,request);
    if j < 0 { return j; }
    let job = rt.jobs[j];
    if job.status == BUSY { return BUSY; }
    if job.size > 0 {
        for k in rt.results.len-job.offset-job.size {
            rt.results[job.offset+k] = rt.results[job.offset+job.size+k];
        }
        rt.results.resize(rt.results.len-job.size,0);
        for k in rt.jobs.len {
            if rt.jobs[k].offset > job.offset { rt.jobs[k].offset -= job.size; }
        }
    }
    rt.jobs[j] = rt.jobs[rt.jobs.len-1];
    rt.jobs.pop();
    return OK;
}
