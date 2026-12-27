namespace collab;
import std;
import json;
import koffice_grapheme;
import .replica;
import .replica_value;
import .session_model;
import .markdown_mutation;
import .crdt;
import .projection;
import .replica_document_settings;
import .replica_document_change;
import .replica_document_review_change;
import .replica_sheet;
import .replica_sheet_table_schema;
import .replica_pdf;
import .replica_presentation;
import .yjs_v1;
import .replica_watch;

fn apply_typed_mutation(r: ReplicaStore&, mut_json: const u8[:], actor_id: const u8[:],
                         op_id: const u8[:], mode_str: const u8[:], if_sv_b64: const u8[:]) -> bool, bool, const u8[:] {
    var report = MutationReport { .. };
    // The original in-process Markdown API checks the vector on first
    // submission only. CLI and MCP also bind it to the operation ID.
    return mutate_replica(r,mut_json,actor_id,op_id,mode_str,if_sv_b64,true,report,false);
}

fn mutate_replica(
    r: ReplicaStore&,
    mut_json: const u8[:],
    actor_id: const u8[:],
    op_id: const u8[:],
    mode_str: const u8[:],
    if_sv_b64: const u8[:],
    legacy: bool,
    report: MutationReport&,
    bind_markdown_guard: bool = true
) -> bool, bool, const u8[:] {
    if mut_json.len > MAX_MESSAGE { return false,false,MUTATION_TOO_LARGE; }
    report.invalid_parameters = true;
    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let root, jerr = json::parse(mut_json, nodes, buf);
    if jerr.len > 0 { return false, false, INVALID_MUTATION; }
    let tag,ok_t = json::as_string(json::member(root,"type"));
    if !ok_t || tag.len == 0 || tag.len > 32 { return false,false,INVALID_MUTATION; }
    var action: u8[..32] = ""; action.append(tag);
    let mtype = action[..];
    let review = document_review(mtype) && !legacy_document_review(root);
    let legacy_pdf = ((mtype == "pdf-propose-redaction" || mtype == "pdf-propose-page-rotation") &&
                      session_members(root,"type id text") && session_present(root,"text")) ||
                     (mtype == "pdf-decide-review" && session_members(root,"type id decision") && session_present(root,"id"));
    let pdf_review = pdf_review_action(mtype) && !legacy_pdf;
    let same_kind = starts_with(mtype,str(r.kind[..],"-")[..]);
    let flat_alias = legacy && ((mtype == "document-replace-text" && json::member(root,"find") != null) ||
        (mtype == "document-insert-paragraph" && session_members(root,"type text")));
    let markdown = mtype == "markdown-splice" || mtype == "markdown-replace" || mtype == "markdown-replace-text";
    let structured = review || pdf_review || document_setting(mtype) || (document_action(mtype) && !flat_alias) || table_mutation(mtype) ||
       sheet_axis_mutation(mtype) || mtype == "spreadsheet-sort-rows" || presentation_object(mtype) ||
       mtype == "spreadsheet-set-cell" || mtype == "spreadsheet-delete-cell" ||
       mtype == "spreadsheet-batch-cells" || mtype == "spreadsheet-splice" ||
       pdf_annotation_action(mtype) || mtype == "pdf-set-form-value" ||
       mtype == "presentation-replace-text" || mtype == "presentation-splice";
    let requested = parse_mode(mode_str);
    report.invalid_parameters = false;
    if structured {
        if requested < 0 { return false,false,"office.collaboration.invalid_mode"; }
        if r.actor_id[..] != actor_id { return false,false,"office.collaboration.actor_mismatch"; }
        if r.mode != requested { return false,false,"office.collaboration.mode_mismatch"; }
        if !same_kind { return false,false,"office.collaboration.mutation_kind_mismatch"; }
        // Comment and suggest are independent capabilities. Replays require
        // the same authority as the original edit.
        if review && !document_review_parameters(root) {
            report.invalid_parameters = true;
            return false,false,INVALID_MUTATION;
        }
        let allowed = if review { document_review_allowed(mtype,requested) } else { requested == MODE_EDIT };
        if !allowed { return false,false,"office.collaboration.mutation_forbidden"; }
    }
    let req_level = if review { requested }
        else if mtype == "document-comment-create" { MODE_COMMENT }
        else if mtype == "document-suggestion-create" || (legacy_pdf && mtype != "pdf-decide-review") { MODE_SUGGEST }
        else { MODE_EDIT };
    if mtype == "markdown-splice" {
        let insert,_ = json::as_string(json::member(root,"insert"));
        report.caret = uint_field(root,"indexUtf16",0) + grapheme::utf16_len(insert);
    }
    var payload: u8[>..] = [];
    var work = MAX_MESSAGE;
    if !canonical_value(root,payload,0,work,false,mtype) {
        report.invalid_parameters = true;
        return false,false,INVALID_MUTATION;
    }
    let prior = find_receipt(r,op_id);
    // Markdown receipts from before guard binding still identify the same payload.
    let unguarded = markdown && prior >= 0 &&
                    r.receipts[prior].digest[..] == request_digest("typed-mutation",payload[..])[..];
    if structured || (markdown && bind_markdown_guard) { payload.push('\n'); payload.append(if_sv_b64); }
    let digest = request_digest("typed-mutation",payload[..]);
    let old = unguarded || (prior >= 0 && r.receipts[prior].digest[..] == request_digest("mutation",mut_json)[..]);
    let key = if old { r.receipts[prior].digest[..] } else { digest[..] };
    let ok, replay, err = validate_operation(r,actor_id,op_id,mode_str,req_level,key,if_sv_b64);
    if !ok {
        if structured && err == "office.collaboration.operation_id_conflict" {
            return false,false,"office.collaboration.operation_conflict";
        }
        return ok,replay,err;
    }
    report.structured = structured || markdown;
    if replay {
        report.edit_sequence = r.receipts[prior].sequence;
        report.state_changed = report.edit_sequence > 0;
        if structured { mutation_cursor(root,mtype,report.cursor); }
        return true,true,"";
    }
    if structured {
        let issue = edit_structured(r,root,action[..],actor_id,op_id,digest[..],requested,if_sv_b64,report);
        return issue.len == 0,false,issue;
    }
    if (markdown || flat_alias) && actor_id != r.actor_id[..] {
        return false,false,"office.collaboration.actor_mismatch";
    }

    // Proposal / comment mutations
    if mtype == "document-suggestion-create" || mtype == "document-comment-create" ||
       mtype == "pdf-propose-redaction" || mtype == "pdf-propose-page-rotation" {
        if !legacy && !same_kind { return false,false,"office.collaboration.mutation_kind_mismatch"; }
        let txt, ok_text = json::as_string(json::member(root, "text"));
        let pid_s, ok_pid = json::as_string(json::member(root, "id"));
        if !session_members(root,"type text id") || !ok_text || (json::member(root,"id") && !ok_pid) { return false,false,INVALID_MUTATION; }
        if txt.len > 256 || (ok_pid && !valid_identifier(pid_s)) { return false, false, "office.collaboration.invalid_proposal"; }
        var pr = ProposalItem { status: 0, .. };
        if ok_pid && pid_s.len > 0 { pr.id.append(pid_s[..min(pid_s.len, 64)]); }
        else { let gen = str("prop-", r.proposals.len + 1); pr.id.append(gen[..min(gen.len, 64)]); }
        pr.author.append(actor_id[..min(actor_id.len, 64)]);
        pr.kind.append(mtype[..min(mtype.len, 32)]);
        pr.text.append(txt[..min(txt.len, 256)]);
        r.proposals.push(pr);
        record_receipt_and_event(r, actor_id, op_id, mtype, txt,digest[..]);
        return true, false, "";
    }

    if mtype == "document-suggestion-decide" || mtype == "pdf-decide-review" {
        if !legacy && !same_kind { return false,false,"office.collaboration.mutation_kind_mismatch"; }
        let pid_s, _ = json::as_string(json::member(root, "id"));
        let dec, _ = json::as_string(json::member(root, "decision"));
        if !session_members(root,"type id decision") || !valid_identifier(pid_s) { return false,false,INVALID_MUTATION; }
        if dec != "accept" && dec != "reject" { return false, false, "office.collaboration.invalid_decision"; }
        for i in r.proposals.len {
            if r.proposals[i].id[..] == pid_s {
                if !policy::revision_decision_allowed(r.proposals[i].status) {
                    return false, false, "office.collaboration.already_decided";
                }
                var pr = r.proposals[i];
                pr.status = if dec == "accept" { 1 } else { 2 };
                r.proposals[i] = pr;
                record_receipt_and_event(r, actor_id, op_id, mtype, dec,digest[..]);
                return true, false, "";
            }
        }
        return false, false, "office.collaboration.proposal_not_found";
    }

    if !same_kind && !(legacy && r.kind[..] == "markdown" && mtype == "markdown.replace_all") {
        if mtype == "markdown-replace" || mtype == "markdown-splice" || mtype == "markdown-replace-text" ||
           mtype == "document-replace-text" {
            return false,false,"office.collaboration.mutation_kind_mismatch";
        }
        report.invalid_parameters = true;
        return false,false,INVALID_MUTATION;
    }
    var ydoc = ycrdt::YDoc { .. };
    if !restore_document(r,ydoc,false) { return false,false,"office.collaboration.invalid_store"; }
    var before = yjs::StateVector { .. };
    ycrdt::ydoc_state_vector(ydoc,before);
    let inserts = ydoc.items.len;
    let deletes = ycrdt::deleted_clocks(ydoc);
    let use_ns = if r.ns.len > 0 { r.ns[..] } else { ycrdt::DEFAULT_NS };
    if !ycrdt::ydoc_is_bootstrapped(ydoc, use_ns) {
        ycrdt::bootstrap_canonical(ydoc, use_ns, r.artifact_id[..], r.kind[..], "");
    }
    if flat_alias {
        let native = str(use_ns,".document.content");
        for it in ydoc.items {
            if it.parent_name[..] == native[..] { return false,false,INVALID_MUTATION; }
        }
    }
    let text_root = str(use_ns, ".markdown.source");
    var new_text: u8[>..] = [];
    let caret_u16,issue = edit_replica_text(ydoc,text_root[..],r.content[..],root,mtype,legacy,new_text,report);
    if issue.len > 0 { return false,false,issue; }
    var visible: u8[>..] = [];
    ycrdt::ydoc_read_text(ydoc,text_root[..],visible);
    if visible[..] != new_text[..] { return false,false,"office.collaboration.mutation_failed"; }

    report.state_changed = ydoc.items.len != inserts || ycrdt::deleted_clocks(ydoc) != deletes;
    let saved = commit_mutation(r,ydoc,before,action[..],actor_id,op_id,digest[..],root,if_sv_b64,report);
    if saved.len > 0 { return false,false,saved; }
    if report.state_changed {
        r.caret.frame_seq = report.edit_sequence;
        r.caret.anchor_utf16 = caret_u16;
        r.caret.head_utf16 = caret_u16;
    }
    return true, false, "";
}

fn edit_replica_text(doc: ycrdt::YDoc&, parent: const u8[:], source: const u8[:], item: json::Node?,
                      action: const u8[:], legacy: bool, out: u8[>..]&, report: MutationReport&) -> i64, const u8[:] {
    report.invalid_parameters = true;
    if action == "markdown-replace" {
        let expected,ok_e = json::as_string(json::member(item,"expectedMarkdown"));
        let md,ok_m = json::as_string(json::member(item,"markdown"));
        if !session_members(item,"type expectedMarkdown markdown") || !ok_e || !ok_m { return 0,INVALID_MUTATION; }
        report.invalid_parameters = false;
        if expected != source { return 0,MATCH_CONFLICT; }
        return rewrite_markdown(doc,parent,source,md,out),"";
    }
    if action == "markdown-splice" {
        let expected,ok_e = json::as_string(json::member(item,"expectedSlice"));
        let insert,ok_i = json::as_string(json::member(item,"insert"));
        let index = uint_field(item,"indexUtf16",-1);
        let length = uint_field(item,"deleteUtf16",-1);
        if !session_members(item,"type indexUtf16 deleteUtf16 expectedSlice insert") || !ok_e || !ok_i ||
           index < 0 || length < 0 { return 0,INVALID_MUTATION; }
        report.invalid_parameters = false;
        let range = MarkdownRange { index: index, delete: length };
        return splice_markdown(doc,parent,source,range,expected,insert,out,report);
    }
    if action == "markdown-replace-text" || action == "document-replace-text" {
        let markdown = action == "markdown-replace-text";
        let alias = legacy && json::member(item,"find") != null;
        let keys = if alias { "type find replace" }
                   else if markdown { "type search replacement expectedMatches occurrence indexUtf16" }
                   else { "type search replacement expectedMatches" };
        let search,ok_s = json::as_string(json::member(item,if alias { "find" } else { "search" }));
        let replacement,ok_r = json::as_string(json::member(item,if alias { "replace" } else { "replacement" }));
        let count = uint_field(item,"expectedMatches",if markdown && !alias { -1 } else { 1 });
        let occurrence = if session_present(item,"occurrence") { uint_field(item,"occurrence",-1) } else { 0 };
        let anchor = uint_field(item,"indexUtf16",-1);
        if !session_members(item,keys) || !ok_s || !ok_r || count < 0 || occurrence < 0 ||
           (session_present(item,"indexUtf16") && anchor < 0) || (!markdown && count != 1) { return 0,INVALID_MUTATION; }
        report.invalid_parameters = false;
        let nth = if occurrence == 0 && session_present(item,"occurrence") { -1 } else { occurrence };
        let selected = MatchSelection { expected: count, occurrence: nth, index: anchor };
        return replace_text_matches(doc,parent,source,search,replacement,selected,out,report);
    }
    // Original KOffice stores used these two plain-text commands.
    if legacy && (action == "markdown.replace_all" || action == "document-insert-paragraph") {
        let text,ok = json::as_string(json::member(item,"text"));
        if !session_members(item,"type text") || !ok { return 0,INVALID_MUTATION; }
        report.invalid_parameters = false;
        if action == "markdown.replace_all" { return rewrite_markdown(doc,parent,source,text,out),""; }
        out.append(source);
        if source.len > 0 { out.push('\n'); }
        out.append(text);
        ycrdt::ydoc_text_insert(doc,parent,out[source.len..]);
        return grapheme::utf16_len(out[..]),"";
    }
    return 0,INVALID_MUTATION;
}

fn edit_structured(rep: ReplicaStore&, mutation: json::Node?, action: const u8[:], actor: const u8[:],
                   operation: const u8[:], digest: const u8[:], requested: i64,
                   guard_sv: const u8[:], report: MutationReport&) -> const u8[:] {
    var doc = ycrdt::YDoc { .. };
    let issue = open_projection(rep,doc);
    if issue == NOT_INITIALIZED { return "office.collaboration.mutation_uninitialized"; }
    if issue.len > 0 { return issue; }
    var before = yjs::StateVector { .. };
    ycrdt::ydoc_state_vector(doc,before);
    let inserts = doc.items.len;
    let deletes = ycrdt::deleted_clocks(doc);
    let edit_issue = if document_review(action) { change_document_review(doc,rep.ns[..],mutation,actor,requested) }
                     else if document_setting(action) { change_document_setting(doc,rep.ns[..],mutation) }
                     else if rep.kind[..] == "document" { change_document(doc,rep.ns[..],mutation,report) }
                     else if rep.kind[..] == "spreadsheet" { change_sheet(doc,rep.ns[..],mutation) }
                     else if rep.kind[..] == "presentation" { change_presentation(doc,rep.ns[..],mutation,report.cursor) }
                     else { change_pdf(doc,rep.ns[..],mutation,actor) };
    if edit_issue.len > 0 {
        if edit_issue == INVALID_MUTATION {
            report.invalid_parameters = if document_review(action) { false }
                else if document_setting(action) { !document_setting_parameters(mutation) }
                else if rep.kind[..] == "document" { !document_parameters(mutation) }
                else if rep.kind[..] == "spreadsheet" { !sheet_parameters(mutation) }
                else if rep.kind[..] == "presentation" { !presentation_parameters(mutation) }
                else { !pdf_parameters(mutation) };
        }
        return edit_issue;
    }
    mutation_cursor(mutation,action,report.cursor);
    report.state_changed = doc.items.len != inserts || ycrdt::deleted_clocks(doc) != deletes;
    return commit_mutation(rep,doc,before,action,actor,operation,digest,mutation,guard_sv,report);
}

// The receipt binds the delta relative to the original vector. A no-op
// records its identity without advancing the snapshot or emitting an event.
fn commit_mutation(rep: ReplicaStore&, doc: const ycrdt::YDoc&, before: const yjs::StateVector&,
                   action: const u8[:], actor: const u8[:], operation: const u8[:], digest: const u8[:],
                   mutation: json::Node?, guard_sv: const u8[:], report: MutationReport&) -> const u8[:] {
    var bytes: u8[>..] = [];
    if !ycrdt::ydoc_encode_update_v1(doc,before,bytes) { return "office.collaboration.mutation_failed"; }
    if bytes.len > MAX_MESSAGE { return MUTATION_TOO_LARGE; }
    let update_hash = sha256_hex_bytes(bytes[..]);
    var watch = WatchUpdate { .. };
    if report.state_changed {
        watch = prepare_watch_update(rep,actor,operation,guard_sv,mutation,"",bytes.len);
        var sv = yjs::StateVector { .. };
        ycrdt::ydoc_state_vector(doc,sv);
        var empty = yjs::StateVector { .. };
        var snapshot: u8[>..] = [];
        if !ycrdt::ydoc_encode_update_v1(doc,empty,snapshot) { return "office.collaboration.mutation_failed"; }
        if snapshot.len > MAX_MESSAGE { return MUTATION_TOO_LARGE; }
        if !store_vector(rep,sv) { return "office.collaboration.state_vector_too_large"; }
        yjs::b64_encode(snapshot[..],rep.last_update_b64);
        read_replica_text(doc,rep.ns[..],rep.content);
        report.edit_sequence = rep.sequence+1;
    }
    record_receipt_and_event(rep,actor,operation,action,"mutated",digest,report.state_changed,update_hash[..],watch,bytes[..]);
    return "";
}

fn sheet_axis_mutation(action: const u8[:]) -> bool {
    return action == "spreadsheet-insert-rows" || action == "spreadsheet-delete-rows" ||
        action == "spreadsheet-insert-columns" || action == "spreadsheet-delete-columns";
}

fn table_mutation(action: const u8[:]) -> bool {
    return action == "spreadsheet-create-table" || action == "spreadsheet-update-table" ||
        action == "spreadsheet-delete-table";
}

fn mutation_cursor(root: json::Node?, action: const u8[:], out: u8[>..]&) {
    if action == "document-splice" {
        out.append("{\"kind\":\"document\",\"paragraphId\":");
        json::format_string(out,session_text(root,"paragraphId"));
        out.append(",\"textId\":");
        json::format_string(out,session_text(root,"textId"));
        let index = uint_field(root,"indexUtf16",0);
        format(out,",\"indexUtf16\":",index+grapheme::utf16_len(session_text(root,"insert")),"}");
    } else if action == "pdf-create-annotation" || action == "pdf-update-annotation" {
        out.append("{\"kind\":\"pdf-annotation\",\"annotationId\":");
        json::format_string(out,session_text(root,"annotationId"));
        out.push('}');
    } else if action == "pdf-set-form-value" {
        out.append("{\"kind\":\"pdf-field\",\"fieldId\":");
        json::format_string(out,session_text(root,"fieldId"));
        out.push('}');
    } else if action == "presentation-update-element" ||
              action == "presentation-replace-text" || action == "presentation-splice" {
        if out.len == 0 { presentation_cursor(root,out); }
    } else if table_mutation(action) || sheet_axis_mutation(action) || action == "spreadsheet-sort-rows" ||
              action == "spreadsheet-set-cell" || action == "spreadsheet-batch-cells" || action == "spreadsheet-splice" {
        var row = j_i64(json::member(root,"row"),-1);
        var column = j_i64(json::member(root,"column"),-1);
        if sheet_axis_mutation(action) {
            let at = uint_field(root,"at",-1);
            row = if ends_with(action,"-rows") { at } else { 0 };
            column = if ends_with(action,"-columns") { at } else { 0 };
        }
        if table_mutation(action) {
            let first_row,first_column = sheet_table_origin(root);
            row = first_row;
            column = first_column;
        }
        let changes = json::member(root,"changes");
        if changes {
            json::each(changes) { item =>
                row = j_i64(json::member(item,"row"),-1);
                column = j_i64(json::member(item,"column"),-1);
            }
        }
        out.append("{\"kind\":\"spreadsheet\",\"sheetId\":");
        json::format_string(out,session_text(root,"sheetId"));
        format(out,",\"row\":",row,",\"column\":",column);
        if action == "spreadsheet-splice" {
            let index = j_i64(json::member(root,"indexUtf16"),0);
            format(out,",\"indexUtf16\":",index+grapheme::utf16_len(session_text(root,"insert")));
        }
        out.push('}');
    }
}
