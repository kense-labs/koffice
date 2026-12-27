// Stage a bounded array against private copies. No disk, UI actions or
// partially visible updates are allowed between operations.
namespace office;
import std;
import os;
import json;
import text.unicode;
import koffice_session;
import koffice_collab;
import .runtime;

fn writable(rt: const OfficeRuntime&, id: i64, expected: i64, for_proposal: bool = false) -> i64 {
    let i = locate(rt,id);
    if i < 0 { return i; }
    if rt.sessions[i].readonly { return READ_ONLY; }
    if rt.sessions[i].room_rev >= 0 && (!for_proposal || rt.sessions[i].room_rev != expected) { return READ_ONLY; }
    if rt.sessions[i].revision != expected { return STALE; }
    return i;
}

fn simulate(kind: const u8[:], source: const u8[:], batch: const u8[:]) -> u8[>..] {
    return session_engine::edit_batch(kind,source,batch);
}

fn reset_proposal(s: DocumentSession&) {
    s.proposal = 0;
    s.base = 0;
    s.expires = 0;
    s.approved = false;
    s.room_unconfirmed = 0;
    s.actor.clear();
    s.review_digest.clear();
}

fn revoke(rt: OfficeRuntime&, s: DocumentSession&) {
    if s.proposal <= 0 { return; }
    let j = record_index(rt,s.proposal);
    if j >= 0 { rt.snapshots[j].owner = 0; }
    emit(rt,s,"ProposalCancelled",s.proposal);
    reset_proposal(s);
    compact(rt);
}

fn set_readonly(rt: OfficeRuntime&, id: i64, readonly: bool) -> i64 {
    let i = locate(rt,id);
    if i < 0 { return i; }
    var s = rt.sessions[i];
    if s.readonly == readonly { return OK; }
    s.readonly = readonly;
    s.access_epoch += 1;
    s.exported = -1;
    if s.room_unconfirmed != 0 { s.approved = false; }
    else { revoke(rt,s); }
    rt.sessions[i] = s;
    emit(rt,s,"PermissionChanged");
    return OK;
}

// A branch drops redo snapshots for this document only. Retain up to
// HISTORY_LIMIT predecessors. Proposal snapshots are outside that chain.
fn publish(rt: OfficeRuntime&, i: i64, data: const u8[:], proposal: i64) -> i64 {
    var s = rt.sessions[i];
    let cursor = record_index(rt,s.cursor);
    let original = content(rt,s);
    var prefix: i64 = 0;
    var suffix: i64 = 0;
    let n = min(original.len,data.len);
    while prefix < n && original[prefix] == data[prefix] { prefix += 1; }
    while suffix < n-prefix && original[original.len-1-suffix] == data[data.len-1-suffix] { suffix += 1; }
    // Reserve other sessions first. Evict only our oldest undo states,
    // never a link in the middle of the delta chain.
    var total = data.len;
    for row in rt.snapshots {
        if row.owner != s.id { total += row.size + row.commands; }
    }
    if total > rt.pool_limit { return LIMIT; }
    var keep: i64 = 0;
    var discard_older = false;
    for k in rt.snapshots.len {
        let j = rt.snapshots.len - k - 1;
        var row = rt.snapshots[j];
        if row.owner != s.id { continue; }
        if row.pending || j > cursor {
            rt.snapshots[j].owner = 0;
            continue;
        }
        if j == cursor {
            row.start += prefix;
            row.size -= prefix + suffix;
            row.prefix = prefix;
            row.suffix = suffix;
        }
        if discard_older || keep >= HISTORY_LIMIT || row.size > rt.pool_limit - total {
            discard_older = true;
            row.owner = 0;
        } else {
            total += row.size;
            keep += 1;
        }
        rt.snapshots[j] = row;
    }
    compact(rt);
    if s.proposal != 0 && proposal == 0 { emit(rt,s,"ProposalCancelled",s.proposal); }
    s.cursor = store(rt,s.id,data,"");
    s.revision += 1;
    s.exported = -1;
    if proposal != 0 { emit(rt,s,"ProposalApplied",proposal); }
    reset_proposal(s);
    rt.sessions[i] = s;
    emit(rt,s,"DocumentChanged",proposal);
    return s.revision;
}

fn apply_batch(rt: OfficeRuntime&, id: i64, expected: i64, batch: const u8[:]) -> i64 {
    let i = writable(rt,id,expected);
    if i < 0 { return i; }
    let s = rt.sessions[i];
    let staged = simulate(s.kind[..],content(rt,s),batch);
    if staged.len == 0 { return REJECTED; }
    return publish(rt,i,staged[..],0);
}

fn execute(rt: OfficeRuntime&, id: i64, expected: i64, command: const u8[:]) -> i64 {
    let i = writable(rt,id,expected);
    if i < 0 { return i; }
    let s = rt.sessions[i];
    let staged = session_engine::edit(s.kind[..],content(rt,s),command);
    if staged.len == 0 { return REJECTED; }
    return publish(rt,i,staged[..],0);
}

// Crossing one edge reverses that delta. The full bytes plus the changed
// middle have exactly the same combined length in either direction.
// Other sessions can have records between these two and retain their order.
fn cross_delta(rt: OfficeRuntime&, current: i64, target: i64) {
    var active = rt.snapshots[current];
    var row = rt.snapshots[target];
    let first = min(current,target);
    let last = max(current,target);
    let start = rt.snapshots[first].start;
    let end = rt.snapshots[last].start + rt.snapshots[last].size;
    let middle = rt.snapshots[first].start + rt.snapshots[first].size;
    let gap = rt.snapshots[last].start - middle;
    let before = active.start + row.prefix;
    let after = active.start + active.size - row.suffix;
    var tmp: u8[>..] = [];
    if current < target {
        tmp.append(rt.pool[before..after]);
        tmp.append(rt.pool[middle..middle+gap]);
    }
    tmp.append(rt.pool[active.start..before]);
    tmp.append(rt.pool[row.start..row.start+row.size]);
    tmp.append(rt.pool[after..active.start+active.size]);
    if target < current {
        tmp.append(rt.pool[middle..middle+gap]);
        tmp.append(rt.pool[before..after]);
    }
    active.size = after-before;
    active.prefix = row.prefix;
    active.suffix = row.suffix;
    row.size += row.prefix + row.suffix;
    row.prefix = 0;
    row.suffix = 0;
    rt.snapshots[current] = active;
    rt.snapshots[target] = row;
    var pos = start;
    for k in last-first+1 {
        rt.snapshots[first+k].start = pos;
        pos += rt.snapshots[first+k].size + rt.snapshots[first+k].commands;
    }
    assert(pos == end && tmp.len == end-start);
    for k in tmp.len { rt.pool[start+k] = tmp[k]; }
}

fn move_history(rt: OfficeRuntime&, id: i64, expected: i64, direction: i64) -> i64 {
    let i = writable(rt,id,expected);
    if i < 0 { return i; }
    if direction != 1 && direction != -1 { return INVALID_ARGUMENT; }
    var s = rt.sessions[i];
    var j = record_index(rt,s.cursor) + direction;
    while j >= 0 && j < rt.snapshots.len {
        let row = rt.snapshots[j];
        if row.owner == id && !row.pending {
            cross_delta(rt,record_index(rt,s.cursor),j);
            revoke(rt,s);
            s.cursor = row.id;
            s.revision += 1;
            s.exported = -1;
            rt.sessions[i] = s;
            emit(rt,s,"DocumentChanged");
            return s.revision;
        }
        j += direction;
    }
    return NO_HISTORY;
}

fn undo(rt: OfficeRuntime&, id: i64, expected: i64) -> i64 { return move_history(rt,id,expected,-1); }
fn redo(rt: OfficeRuntime&, id: i64, expected: i64) -> i64 { return move_history(rt,id,expected,1); }

// A trusted host binds the authenticated document before sharing a
// proposal with its review workflow. The tenant and document are immutable.
// Reassigning the approver always invalidates any outstanding decision.
fn bind_review(rt: OfficeRuntime&, id: i64, tenant: const u8[:], document: const u8[:],
        reviewer: const u8[:]) -> i64 {
    let i = locate(rt,id);
    if i < 0 { return i; }
    if !room::valid_string(tenant,1,64) || !room::valid_string(document,1,128) ||
       !room::valid_string(reviewer,1,64) { return INVALID_ARGUMENT; }
    var s = rt.sessions[i];
    if s.tenant.len > 0 && (s.tenant[..] != tenant || s.document[..] != document) { return REJECTED; }
    if s.reviewer[..] == reviewer { return OK; }
    if s.room_unconfirmed != 0 { return COMMIT_UNKNOWN; }
    revoke(rt,s);
    if s.tenant.len == 0 {
        s.tenant.append(tenant);
        s.document.append(document);
    }
    s.reviewer.clear();
    s.reviewer.append(reviewer);
    rt.sessions[i] = s;
    emit(rt,s,"ReviewAssigned");
    return OK;
}

// A correlation digest for an OA round trip. Authentication of the
// callback and the reviewer remains the host's responsibility.
fn review_binding(s: DocumentSession, nonce: const u8[:], original: const u8[:],
        batch: const u8[:], staged: const u8[:]) -> u8[>..] {
    let binding = str("ko-review-v1\n",nonce,"\n",s.tenant[..],"\n",s.document[..],"\n",
        s.id,"\n",s.proposal,"\n",s.base,"\n",s.actor[..],"\n",s.reviewer[..],"\n",s.expires,
        "\n",s.room_rev,"\n",s.submitter[..],
        "\n",collab::sha256_hex_bytes(original)[..],"\n",collab::sha256_hex_bytes(batch)[..],
        "\n",collab::sha256_hex_bytes(staged)[..]);
    return collab::sha256_hex_bytes(binding[..]);
}

// Only the trusted host supplies the actor, approves a proposal and changes
// permissions. Model output is an untrusted batch, never an approval token.
fn propose(rt: OfficeRuntime&, id: i64, expected: i64, actor: const u8[:], batch: const u8[:], ttl_ms: i64) -> i64 {
    let i = writable(rt,id,expected,true);
    if i < 0 { return i; }
    var s = rt.sessions[i];
    if actor.len < 1 || actor.len > 64 || !unicode::valid_utf8(actor) || ttl_ms < 1 || ttl_ms > 3600000 {
        return INVALID_ARGUMENT;
    }
    for ch in actor { if ch < 32 || ch == 127 { return INVALID_ARGUMENT; } }
    if s.room_unconfirmed != 0 { return COMMIT_UNKNOWN; }
    if s.proposal > 0 && time_ns()/1000000 < s.expires { return BUSY; }
    let staged = simulate(s.kind[..],content(rt,s),batch);
    if staged.len == 0 { return REJECTED; }
    var nonce: u8[>..] = [];
    if s.reviewer.len > 0 && !room::new_id(nonce) { return REJECTED; }
    revoke(rt,s);
    rt.sessions[i] = s;
    if staged.len + batch.len > rt.pool_limit - rt.pool.len { return LIMIT; }
    s.proposal = store(rt,id,staged[..],batch);
    s.base = expected;
    s.expires = time_ns()/1000000 + ttl_ms;
    s.actor.append(actor);
    if s.reviewer.len > 0 {
        let digest = review_binding(s,nonce[..],content(rt,s),batch,staged[..]);
        s.review_digest.append(digest[..]);
    }
    rt.sessions[i] = s;
    emit(rt,s,"ProposalReady",s.proposal);
    return s.proposal;
}

fn proposal_status(rt: const OfficeRuntime&, id: i64, proposal: i64) -> i64 {
    let i = locate(rt,id);
    if i < 0 { return i; }
    let s = rt.sessions[i];
    if s.readonly { return READ_ONLY; }
    if s.room_unconfirmed != 0 { return COMMIT_UNKNOWN; }
    if proposal <= 0 || s.proposal != proposal || s.revision != s.base { return STALE; }
    if time_ns()/1000000 >= s.expires { return EXPIRED; }
    return i;
}

fn preview(rt: const OfficeRuntime&, id: i64, proposal: i64) -> u8[>..] {
    let i = proposal_status(rt,id,proposal);
    if i < 0 { return []; }
    let s = rt.sessions[i];
    let row = rt.snapshots[record_index(rt,proposal)];
    let end = row.start + row.size;
    let before = inspect(rt,id);
    let after = session_engine::inspect_json(s.kind[..],rt.pool[row.start..end]);
    if before.len == 0 || after.len == 0 { return []; }
    var actor: u8[>..] = [];
    json::format_string(actor,s.actor[..]);
    if s.reviewer.len > 0 {
        actor.append(",\"tenant\":");
        json::format_string(actor,s.tenant[..]);
        actor.append(",\"document\":");
        json::format_string(actor,s.document[..]);
        actor.append(",\"reviewer\":");
        json::format_string(actor,s.reviewer[..]);
        actor.append(",\"submitter\":");
        json::format_string(actor,s.submitter[..]);
        actor.append(",\"reviewDigest\":");
        json::format_string(actor,s.review_digest[..]);
    }
    return str("{\"id\":",proposal,",\"session\":",id,",\"baseRevision\":",s.base,
        ",\"actor\":",actor[..],",\"expiresAt\":",s.expires,",\"approved\":",if s.approved { "true" } else { "false" },
        ",\"requiredPermissions\":[\"edit\"],\"operations\":",rt.pool[end..end+row.commands],
        ",\"before\":",before[..],",\"after\":",after[..],"}");
}

fn decide(rt: OfficeRuntime&, id: i64, proposal: i64, approve: bool) -> i64 {
    return review_decide(rt,id,proposal,"","",approve);
}

fn review_decide(rt: OfficeRuntime&, id: i64, proposal: i64, reviewer: const u8[:],
        digest: const u8[:], approve: bool) -> i64 {
    let i = proposal_status(rt,id,proposal);
    if i < 0 { return i; }
    var s = rt.sessions[i];
    if reviewer != s.reviewer[..] || digest != s.review_digest[..] { return REJECTED; }
    if !approve { revoke(rt,s); }
    else {
        if s.approved { return BUSY; }
        s.approved = true;
        emit(rt,s,"ProposalApproved",proposal);
    }
    rt.sessions[i] = s;
    return OK;
}

fn apply_proposal(rt: OfficeRuntime&, id: i64, proposal: i64) -> i64 {
    let i = proposal_status(rt,id,proposal);
    if i < 0 { return i; }
    if !rt.sessions[i].approved { return NEED_APPROVAL; }
    if rt.sessions[i].room_rev >= 0 { return REJECTED; }
    let row = rt.snapshots[record_index(rt,proposal)];
    var data: u8[>..] = [];
    data.append(rt.pool[row.start..row.start+row.size]);
    return publish(rt,i,data[..],proposal);
}

// Preserve the existing on-wire operation for a one-command proposal.
fn single_command(batch: const u8[:], out: u8[>..]&) -> bool {
    if batch.len == 0 || batch.len > 1048576 { return false; }
    var reader = json::reader(batch);
    json::each_element(reader) {
        if out.len != 0 { return false; }
        let start = reader.pos;
        json::skip(reader);
        out.append(batch[start..reader.pos]);
    }
    return out.len > 0 && json::finish(reader);
}

// Export the simulated result without minting a save receipt. A host can
// mount these bytes as a separate read-only session for visual comparison.
fn preview_bytes(rt: const OfficeRuntime&, id: i64, proposal: i64, out: u8[>..]&) -> i64 {
    let i = proposal_status(rt,id,proposal);
    if i < 0 { return i; }
    let row = rt.snapshots[record_index(rt,proposal)];
    out.clear();
    out.append(rt.pool[row.start..row.start+row.size]);
    return OK;
}
