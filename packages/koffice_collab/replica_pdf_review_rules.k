// Separate the transport shape from proposal rules and source-page bounds.
namespace collab;
import std;
import json;
import .replica;
import .replica_value;
import .session_model;
import .replica_pdf_records;
import .replica_pdf_change;
import .markdown_mutation;

fn pdf_review_kind(action: const u8[:]) -> const u8[:] {
    if action == "pdf-propose-redaction" { return "redaction"; }
    if action == "pdf-decide-review" { return "review-decision"; }
    return "page-operation";
}

fn pdf_review_id(kind: const u8[:]) -> const u8[:] {
    if kind == "redaction" { return "proposalId"; }
    if kind == "review-decision" { return "decisionId"; }
    return "pageOperationId";
}

fn pdf_decision_values(n: json::Node?) -> bool {
    let target = session_text(n,"targetKind");
    let result = session_text(n,"decision");
    return (target == "redaction" || target == "page-operation") && (result == "approve" || result == "reject");
}

fn pdf_rects(n: json::Node?, shape: bool) -> bool {
    guard n else { return false; }
    match n.val {
        Arr a => { if !shape && (a.count < 1 || a.count > 10000) { return false; } },
        _ => { return false; },
    }
    json::each(n) { r =>
        if !session_members(r,"left top right bottom") { return false; }
        let l,ok_l = json::as_f64(json::member(r,"left"));
        let t,ok_t = json::as_f64(json::member(r,"top"));
        let x,ok_x = json::as_f64(json::member(r,"right"));
        let y,ok_y = json::as_f64(json::member(r,"bottom"));
        if !ok_l || !ok_t || !ok_x || !ok_y || (!shape && (x <= l || y <= t)) { return false; }
    }
    return true;
}

fn pdf_review_parameters(n: json::Node?) -> bool {
    let action = session_text(n,"type");
    let kind = pdf_review_kind(action);
    let _,id = json::as_string(json::member(n,pdf_review_id(kind)));
    let _,time = json::as_string(json::member(n,if kind == "review-decision" { "createdAt" } else { "proposedAt" }));
    if !id || !time { return false; }
    if kind == "review-decision" {
        let _,target = json::as_string(json::member(n,"targetId"));
        return target && pdf_decision_values(n) && session_members(n,"type decisionId targetKind targetId decision createdAt");
    }
    if kind == "redaction" {
        for key in split("text reason",' ') {
            let _,ok = json::as_string(json::member(n,key));
            if session_present(n,key) && !ok { return false; }
        }
        return session_members(n,"type proposalId pageIndex rects proposedAt reason text") &&
               pdf_u32(n,"pageIndex") && pdf_rects(json::member(n,"rects"),true);
    }
    let reorder = action == "pdf-propose-page-reorder";
    if action == "pdf-propose-page-rotation" {
        let degrees = j_i64(json::member(n,"degrees"),-1);
        if degrees < 0 || degrees > 65535 || !session_members(n,"type pageOperationId pageIndices degrees proposedAt") { return false; }
    } else if !session_members(n,if reorder { "type pageOperationId pageOrder proposedAt" }
                                   else { "type pageOperationId pageIndices proposedAt" }) { return false; }
    let pages = json::member(n,if reorder { "pageOrder" } else { "pageIndices" });
    guard pages else { return false; }
    match pages.val { Arr => {}, _ => { return false; }, }
    json::each(pages) { p =>
        let i = j_i64(p,-1);
        if i < 0 || i > 4294967295 { return false; }
    }
    return true;
}

// Browser records may predate the native UTC millisecond requirement.
fn pdf_stored_timestamp(t: const u8[:]) -> bool {
    if t.len == 10 { return review_timestamp(str(t,"T00:00:00.000Z")[..]); }
    if t.len < 20 || !review_timestamp(str(t[..19],".000Z")[..]) { return false; }
    var end = t.len-1;
    if t[end] != 'Z' {
        end = t.len-6;
        if end < 19 || (t[end] != '+' && t[end] != '-') ||
           !review_timestamp(str("2000-01-01T",t[end+1..],":00.000Z")[..]) { return false; }
    }
    if end == 19 { return true; }
    if end < 21 || t[19] != '.' { return false; }
    for b in t[20..end] { if b < '0' || b > '9' { return false; } }
    return true;
}

fn pdf_page_operation(n: json::Node?, count: i64) -> const u8[:] {
    let op = session_text(n,"kind");
    if op == "rotate" {
        let degrees = pdf_exact(n,"degrees");
        if (degrees != 90 && degrees != 180 && degrees != 270) ||
           !session_members(n,"id proposedAt proposedBy kind degrees pageIndices") { return INVALID_MUTATION; }
    } else if op == "reorder" {
        if !session_members(n,"id proposedAt proposedBy kind pageOrder") { return INVALID_MUTATION; }
    } else if op != "delete" || !session_members(n,"id proposedAt proposedBy kind pageIndices") { return INVALID_MUTATION; }
    let pages = json::member(n,if op == "reorder" { "pageOrder" } else { "pageIndices" });
    guard pages else { return INVALID_MUTATION; }
    match pages.val {
        Arr a => { if a.count < 1 || a.count > 1000000 { return INVALID_MUTATION; } },
        _ => { return INVALID_MUTATION; },
    }
    var indices: i64[>..] = [];
    json::each(pages) { p =>
        let num,ok = json::as_f64(p);
        if !ok || num < 0.0 || num > 4294967295.0 || (num as i64) != num { return INVALID_MUTATION; }
        indices.push(num as i64);
    }
    sort(indices[..]) { a,b => a < b }
    for i in 1..indices.len { if indices[i] == indices[i-1] { return INVALID_MUTATION; } }
    if indices[indices.len-1] >= count || (op == "delete" && indices.len >= count) ||
       (op == "reorder" && indices.len != count) { return RANGE_INVALID; }
    return "";
}

fn pdf_validate_review(n: json::Node?, kind: const u8[:], count: i64, stored: bool) -> const u8[:] {
    let decision = kind == "review-decision";
    let actor = session_text(n,if decision { "actorId" } else { "proposedBy" });
    let stamp = session_text(n,if decision { "createdAt" } else { "proposedAt" });
    if !pdf_identifier(session_text(n,"id")) || !pdf_identifier(actor) { return INVALID_MUTATION; }
    if stored {
        if !pdf_stored_timestamp(stamp) { return INVALID_MUTATION; }
    } else if !review_timestamp(stamp) { return INVALID_MUTATION; }
    if decision {
        if !session_members(n,"id actorId createdAt decision targetKind targetId") ||
           !pdf_decision_values(n) || !pdf_identifier(session_text(n,"targetId")) { return INVALID_MUTATION; }
        return "";
    }
    if kind == "page-operation" { return pdf_page_operation(n,count); }
    let page = pdf_exact(n,"pageIndex");
    if !session_members(n,"id pageIndex proposedBy proposedAt reason rects text") ||
       page < 0 || !pdf_rects(json::member(n,"rects"),false) { return INVALID_MUTATION; }
    for key in split("text reason",' ') {
        let _,ok = json::as_string(json::member(n,key));
        if json::member(n,key) && !ok { return INVALID_MUTATION; }
    }
    return if page < count { "" } else { RANGE_INVALID };
}
