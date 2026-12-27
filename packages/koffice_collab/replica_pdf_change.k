namespace collab;
import std;
import json;
import koffice_grapheme;
import .crdt;
import .containers;
import .replica;
import .replica_value;
import .session_model;
import .markdown_mutation;
import .replica_pdf;
import .replica_pdf_annotations;
import .replica_pdf_records;
import .replica_pdf_patch;

fn pdf_u32(input: json::Node?, key: const u8[:]) -> bool {
    let value = j_i64(json::member(input,key),-1);
    return value >= 0 && value <= 4294967295;
}

fn pdf_annotation_parameters(input: json::Node?) -> bool {
    let action = session_text(input,"type");
    let _,ok = json::as_string(json::member(input,"annotationId"));
    if !ok { return false; }
    if action == "pdf-create-annotation" {
        return session_members(input,"type annotationId pageIndex annotation") && pdf_u32(input,"pageIndex") &&
               json::member(input,"annotation") != null;
    }
    if action == "pdf-delete-annotation" {
        let source = session_text(input,"expectedSource");
        return session_members(input,"type annotationId expectedSource expectedPageIndex expectedType") &&
               (source == "created" || source == "base") && pdf_u32(input,"expectedPageIndex") && pdf_u32(input,"expectedType");
    }
    let _,text = json::as_string(json::member(input,"search"));
    return session_members(input,"type annotationId expectedAnnotation nextAnnotation search indexUtf16") &&
           json::member(input,"expectedAnnotation") != null && json::member(input,"nextAnnotation") != null &&
           (!session_present(input,"search") || text) && (!session_present(input,"indexUtf16") || pdf_u32(input,"indexUtf16"));
}

fn pdf_annotation_type(typ: i64) -> bool {
    return typ == 3 || typ == 9 || typ == 10 || typ == 12 || typ == 15;
}

fn pdf_exact(node: json::Node?, key: const u8[:]) -> i64 {
    let number,ok = json::as_f64(json::member(node,key));
    if !ok || number < 0.0 || number > 4294967295.0 || (number as i64) != number { return -1; }
    return number as i64;
}

fn pdf_annotate(doc: ycrdt::YDoc&, ns: const u8[:], input: json::Node?) -> const u8[:] {
    let id = session_text(input,"annotationId");
    let action = session_text(input,"type");
    let create = action == "pdf-create-annotation";
    let remove = action == "pdf-delete-annotation";
    let expected = json::member(input,"expectedAnnotation");
    let next = json::member(input,if create { "annotation" } else { "nextAnnotation" });
    let page = if remove { j_i64(json::member(input,"expectedPageIndex"),-1) } else { pdf_exact(next,"pageIndex") };
    let typ = if remove { j_i64(json::member(input,"expectedType"),-1) } else { pdf_exact(next,"type") };
    if !pdf_identifier(id) || page < 0 || !pdf_annotation_type(typ) { return INVALID_MUTATION; }
    if create && page != j_i64(json::member(input,"pageIndex"),-1) { return INVALID_MUTATION; }
    var canonical: u8[>..] = [];
    if !remove && (id != session_text(next,"id") || !json_canonical(next,canonical,true)) { return INVALID_MUTATION; }
    let search = session_text(input,"search");
    let span = session_present(input,"search");
    let index = j_i64(json::member(input,"indexUtf16"),-1);
    if span != (index >= 0) || (span && (search.len == 0 || typ != 3)) { return INVALID_MUTATION; }
    if !remove && !create {
        var previous: u8[>..] = [];
        if id != session_text(expected,"id") || page != pdf_exact(expected,"pageIndex") ||
           typ != pdf_exact(expected,"type") || !json_canonical(expected,previous,true) { return INVALID_MUTATION; }
        if span {
            let _,old_ok = json::as_string(json::member(expected,"contents"));
            let _,new_ok = json::as_string(json::member(next,"contents"));
            if !old_ok || !new_ok { return INVALID_MUTATION; }
        }
    }
    let pages = pdf_pages(doc,ns);
    var notes = PdfCollection { .. };
    if pages < 1 || !pdf_annotations(doc,ns,pages,notes) { return PDF_INVALID; }
    let rec = pdf_lookup(notes,-1,id);
    if create {
        if page >= pages { return RANGE_INVALID; }
        return pdf_create_note(doc,ns,id,page,rec >= 0,canonical[..]);
    }
    if rec < 0 { return MATCH_CONFLICT; }
    let ann = pdf_lookup(notes,rec,"annotation");
    if pdf_number(doc,pdf_leaf(notes,rec,"pageIndex")) != page || pdf_number(doc,pdf_leaf(notes,ann,"type")) != typ {
        return MATCH_CONFLICT;
    }
    let fields = ycrdt::named(ns,"pdf.annotations.fields");
    if remove {
        if pdf_string(doc,pdf_leaf(notes,rec,"source")) != session_text(input,"expectedSource") { return MATCH_CONFLICT; }
        if pdf_leaf(notes,rec,"deleted") >= 0 { return ""; }
        var nodes: json::Node[>..] = [];
        var buf: u8[>..] = [];
        let yes,_ = json::parse("true",nodes,buf);
        return pdf_apply_fields(doc,fields,id,"deleted",null,null,yes);
    }
    var raw: u8[>..] = [];
    if !pdf_write_object(doc,notes,ann,raw) { return PDF_INVALID; }
    var tree: json::Node[>..] = [];
    var scratch: u8[>..] = [];
    let live,err = json::parse(raw[..],tree,scratch);
    if err.len > 0 { return PDF_INVALID; }
    if !span { return pdf_apply_fields(doc,fields,id,"annotation",expected,live,next); }
    return pdf_replace_note(doc,fields,id,expected,live,next,search,index);
}

fn pdf_create_note(doc: ycrdt::YDoc&, ns: const u8[:], id: const u8[:], page: i64, exists: bool,
                   annotation: const u8[:]) -> const u8[:] {
    let root = ycrdt::named(ns,"pdf.record-claims");
    var record = str("{\"annotation\":",annotation,",\"id\":");
    json::format_string(record,id);
    format(record,",\"pageIndex\":",page,",\"source\":\"created\"}");
    var claimed = false;
    for it,i in doc.items {
        if it.deleted || !ycrdt::belongs(it,root) { continue; }
        var nodes: json::Node[>..] = [];
        var buf: u8[>..] = [];
        let claim,err = json::parse(pdf_string(doc,i),nodes,buf);
        if err.len > 0 { return PDF_INVALID; }
        if session_text(claim,"kind") != "annotation" || session_text(claim,"id") != id { continue; }
        if session_text(claim,"fingerprint") != record[..] { return MATCH_CONFLICT; }
        claimed = true;
    }
    if exists { return if claimed { "" } else { MATCH_CONFLICT }; }
    var encoded: u8[>..] = [];
    if !claimed {
        encoded.append("{\"fingerprint\":");
        json::format_string(encoded,record[..]);
        encoded.append(",\"id\":");
        json::format_string(encoded,id);
        encoded.append(",\"kind\":\"annotation\"}");
    }
    var fields: json::Node[>..] = [];
    var scratch: u8[>..] = [];
    let node,issue = json::parse(record[..],fields,scratch);
    if issue.len > 0 { return INVALID_MUTATION; }
    return pdf_append_record(doc,ns,"annotations",id,node,encoded[..]);
}

fn pdf_replace_note(doc: ycrdt::YDoc&, fields: ycrdt::Container, id: const u8[:], expected: json::Node?,
                    live: json::Node?, next: json::Node?, search: const u8[:], index: i64) -> const u8[:] {
    guard next else { return INVALID_MUTATION; }
    let content,ok = json::as_string(json::member(live,"contents"));
    if !ok { return INVALID_MUTATION; }
    let at = grapheme::utf16_to_byte_offset(content,index);
    if at < 0 || !starts_with(content[at..],search) { return MATCH_CONFLICT; }
    let replacement = str(content[..at],session_text(next,"contents"),content[at+search.len..]);
    var out: u8[>..] = [];
    out.push('{');
    json::each(next) { field =>
        if out.len > 1 { out.push(','); }
        json::format_key(out,field.key);
        if field.key == "contents" { json::format_string(out,replacement[..]); }
        else if !json_canonical(field,out,true) { return INVALID_MUTATION; }
    }
    out.push('}');
    if out.len > MAX_MESSAGE { return MUTATION_TOO_LARGE; }
    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let merged,err = json::parse(out[..],nodes,buf);
    if err.len > 0 { return INVALID_MUTATION; }
    return pdf_apply_fields(doc,fields,id,"annotation",expected,live,merged);
}
