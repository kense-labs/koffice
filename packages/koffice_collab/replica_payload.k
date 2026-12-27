// A watch event identifies the typed wire request. The local replay key
// deliberately uses different canonicalization and remains independent.
namespace collab;
import std;
import json;
import .replica;
import .replica_binary;
import .replica_value;
import .session_model;
import .yjs_v1;

fn watch_payload_hash(rep: const ReplicaStore&, operation: const u8[:], guard_sv_b64: const u8[:],
                      mutation: json::Node?, update_hash: const u8[:],
                      origin: SyncOrigin = SyncOrigin { .. }) -> u8[>..] {
    // Serde declaration order is part of the protocol, including optional
    // fields between required fields. CLI schemas group fields by requiredness.
    fn fields(tag: const u8[:]) -> const u8[:] {
        if tag == "markdown-replace" { return "type expectedMarkdown markdown"; }
        if tag == "markdown-splice" { return "type indexUtf16 deleteUtf16 expectedSlice insert"; }
        if tag == "markdown-replace-text" { return "type search replacement expectedMatches occurrence indexUtf16"; }

        if tag == "document-replace-text" { return "type search replacement expectedMatches occurrence paragraphId textId indexUtf16"; }
        if tag == "document-splice" { return "type paragraphId textId indexUtf16 deleteUtf16 expectedSlice insert"; }
        if tag == "document-replace-paragraph" { return "type paragraphId expectedTextId expectedText replacement"; }
        if tag == "document-set-page-color" { return "type pageColor"; }
        if tag == "document-set-track-changes" { return "type trackChanges"; }
        if tag == "document-clear-page-color" || tag == "document-clear-track-changes" { return "type"; }
        if tag == "document-insert-paragraph" { return "type anchorParagraphId position paragraphId textId text"; }
        if tag == "document-delete-paragraph" || tag == "document-delete-list-item" { return "type paragraphId expectedTextId expectedText"; }
        if tag == "document-insert-table-row" { return "type anchorRowId expectedRowTextId position rowId rowTextId paragraphId textId text"; }
        if tag == "document-delete-table-row" { return "type rowId expectedRowTextId paragraphId expectedTextId expectedText"; }
        if tag == "document-insert-list-item" { return "type anchorParagraphId expectedTextId position paragraphId textId text"; }
        if tag == "document-insert-section" { return "type anchorSectionId expectedParagraphId expectedTextId position sectionId paragraphId textId text"; }
        if tag == "document-delete-section" { return "type sectionId paragraphId expectedTextId expectedText"; }
        if tag == "document-comment-create" { return "type commentId paragraphId expectedTextId startUtf16 endUtf16 expectedText author createdAt text"; }
        if tag == "document-comment-reply" { return "type commentId replyId author createdAt text"; }
        if tag == "document-comment-set-resolved" { return "type commentId resolved"; }
        if tag == "document-comment-delete" { return "type commentId replyId"; }
        if tag == "document-suggestion-create" { return "type paragraphId expectedTextId startUtf16 endUtf16 expectedText replacement insertionId deletionId author createdAt"; }
        if tag == "document-suggestion-decide" { return "type suggestions decision decidedBy decidedAt"; }

        if tag == "spreadsheet-set-cell" { return "type sheetId row column expectedCell nextCell"; }
        if tag == "spreadsheet-delete-cell" { return "type sheetId row column expectedCell"; }
        if tag == "spreadsheet-batch-cells" { return "type sheetId changes"; }
        if tag == "spreadsheet-splice" { return "type sheetId row column indexUtf16 deleteUtf16 expectedSlice insert"; }
        if tag == "spreadsheet-insert-rows" || tag == "spreadsheet-delete-rows" ||
           tag == "spreadsheet-insert-columns" || tag == "spreadsheet-delete-columns" { return "type sheetId at count"; }
        if tag == "spreadsheet-sort-rows" { return "type sheetId row column rowCount columnCount sourceRows expectedCells"; }
        if tag == "spreadsheet-create-table" { return "type sheetId table"; }
        if tag == "spreadsheet-update-table" { return "type sheetId tableId expectedTable nextTable"; }
        if tag == "spreadsheet-delete-table" { return "type sheetId tableId expectedTable"; }

        if tag == "presentation-create-element" { return "type containerKind containerId element afterElementId"; }
        if tag == "presentation-update-element" { return "type containerKind containerId elementId expectedElement nextElement"; }
        if tag == "presentation-delete-element" { return "type containerKind containerId expectedElement"; }
        if tag == "presentation-move-element" { return "type containerKind containerId elementId expectedAfterElementId afterElementId"; }
        if tag == "presentation-splice" { return "type containerKind containerId elementId indexUtf16 deleteUtf16 expectedSlice insert"; }
        if tag == "presentation-replace-text" { return "type search replacement expectedMatches occurrence containerKind containerId elementId indexUtf16"; }
        if tag == "presentation-move-slide" { return "type slideId expectedAfterSlideId afterSlideId"; }
        if tag == "presentation-set-group" { return "type containerKind containerId members"; }
        if tag == "presentation-set-background" { return "type containerKind containerId expectedBackground nextBackground"; }

        if tag == "pdf-create-annotation" { return "type annotationId pageIndex annotation"; }
        if tag == "pdf-update-annotation" { return "type annotationId expectedAnnotation nextAnnotation search indexUtf16"; }
        if tag == "pdf-delete-annotation" { return "type annotationId expectedSource expectedPageIndex expectedType"; }
        if tag == "pdf-set-form-value" { return "type fieldId expectedValue value search indexUtf16"; }
        if tag == "pdf-propose-redaction" { return "type proposalId pageIndex rects proposedAt reason text"; }
        if tag == "pdf-propose-page-rotation" { return "type pageOperationId pageIndices degrees proposedAt"; }
        if tag == "pdf-propose-page-deletion" { return "type pageOperationId pageIndices proposedAt"; }
        if tag == "pdf-propose-page-reorder" { return "type pageOperationId pageOrder proposedAt"; }
        if tag == "pdf-decide-review" { return "type decisionId targetKind targetId decision createdAt"; }
        return "";
    }

    fn row_fields(key: const u8[:]) -> const u8[:] {
        if key == "changes" { return "row column expectedCell nextCell"; }
        if key == "suggestions" { return "id kind expectedActorId expectedAuthor expectedCreatedAt expectedText"; }
        if key == "members" { return "elementId expectedGroupIds nextGroupIds"; }
        if key == "rects" { return "left top right bottom"; }
        return "";
    }

    fn wire_float(value: f64, dst: u8[>..]&) {
        if abs(value) < 1e16 { json::format_number(dst,value); return; }
        // serde_json's formatter includes '+' before positive exponents.
        var number: u8[>..] = [];
        json::format_number(number,value);
        let split_at = find(number[..],"e")+1;
        dst.append(number[..split_at]);
        if split_at > 0 { dst.push('+'); }
        dst.append(number[split_at..]);
    }

    recursive fn encode(node: json::Node?, order: const u8[:], tag: const u8[:], depth: i64, dst: u8[>..]&) -> bool {
        guard node else { dst.append("null"); return true; }
        if depth > 64 || dst.len > MAX_MESSAGE { return false; }
        match node.val {
            Null => { dst.append("null"); },
            Bool b => { json::format_bool(dst,b.v); },
            Str s => { json::format_string(dst,s.s); },
            Int i => { json::format_int(dst,i.v); },
            Num n => { wire_float(n.v,dst); },
            Arr => {
                dst.push('[');
                var item = node.first;
                while item {
                    if !encode(item,order,tag,depth+1,dst) { return false; }
                    item .= item.next;
                    if item { dst.push(','); }
                }
                dst.push(']');
            },
            Obj => {
                dst.push('{');
                if order.len == 0 {
                    // Untyped JsonValue maps keep insertion order, even when
                    // their keys resemble typed mutation fields.
                    var item = node.first;
                    while item {
                        json::format_key(dst,item.key);
                        if !encode(item,"",tag,depth+1,dst) { return false; }
                        item .= item.next;
                        if item { dst.push(','); }
                    }
                } else {
                    let omit = depth == 0 && (ends_with(tag,"-replace-text") ||
                        tag == "pdf-update-annotation" || tag == "pdf-set-form-value");
                    var emitted = false;
                    var start = 0;
                    for i in order.len+1 {
                        if i < order.len && order[i] != ' ' { continue; }
                        let key = order[start..i];
                        start = i+1;
                        if omit && optional_mutation_field(tag,key,depth) && !session_present(node,key) { continue; }
                        let child = json::member(node,key);
                        if emitted { dst.push(','); }
                        emitted = true;
                        json::format_key(dst,key);
                        if order == "left top right bottom" {
                            let value,ok = json::as_f64(child);
                            if !ok { return false; }
                            wire_float(value,dst);
                        } else if !encode(child,if depth == 0 { row_fields(key) } else { "" },tag,depth+1,dst) { return false; }
                    }
                }
                dst.push('}');
            },
        }
        return true;
    }

    var out = str("{\"actorId\":");
    json::format_string(out,rep.actor_id[..]);
    out.append(",\"artifactId\":"); json::format_string(out,rep.artifact_id[..]);
    out.append(",\"artifactKind\":"); json::format_string(out,rep.kind[..]);
    out.append(",\"kind\":"); json::format_string(out,if mutation { "mutate" } else { "synchronize" });
    out.append(",\"mode\":"); json::format_string(out,mode_name(rep.mode));
    if mutation {
        let action = session_text(mutation,"type");
        let order = fields(action);
        // Legacy K edits can reuse a typed action name with different keys.
        var typed = order.len > 0 && session_members(mutation,order);
        if typed {
            for key in split(order,' ') {
                if !optional_mutation_field(action,key,0) && !json::member(mutation,key) { typed = false; break; }
            }
        }
        out.append(",\"mutation\":");
        if !encode(mutation,if typed { order } else { "" },action,0,out) { return []; }
    }
    out.append(",\"operationId\":"); json::format_string(out,operation);
    out.append(",\"preconditionStateVectorSha256\":");
    if guard_sv_b64.len == 0 { out.append("null"); }
    else {
        var raw: u8[>..] = [];
        var vector = yjs::StateVector { .. };
        if decode_vector_base64(guard_sv_b64,raw).len > 0 || decode_vector(raw[..],vector).len > 0 { return []; }
        sort(vector.entries[..]) { a,b => a.client_id < b.client_id }
        yjs::sv_encode(vector,raw);
        json::format_string(out,sha256_hex_bytes(raw[..])[..]);
    }
    if !mutation {
        out.append(",\"updateSha256\":"); json::format_string(out,update_hash);
        if origin.kind.len > 0 {
            out.append(",\"origin\":");
            format_origin(out,origin);
        }
    }
    out.push('}');
    return sha256_hex_bytes(out[..]);
}
