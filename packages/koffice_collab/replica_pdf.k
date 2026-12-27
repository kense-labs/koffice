// PDF collaboration edits affect the structured replica, never the PDF bytes.
namespace collab;
import std;
import json;
import koffice_grapheme;
import .crdt;
import .containers;
import .replica;
import .markdown_mutation;
import .session_model;
import .replica_pdf_records;
import .replica_pdf_annotations;
import .replica_pdf_change;
import .replica_pdf_review;
import .replica_pdf_review_rules;

const PDF_INVALID: const u8[:] = "office.collaboration.content_invalid";

fn project_pdf(doc: const ycrdt::YDoc&, ns: const u8[:], out: u8[>..]&) -> const u8[:] {
    var total = 0;
    return walk_pdf(doc,ns,"",0,out,total);
}

fn find_pdf(doc: const ycrdt::YDoc&, ns: const u8[:], needle: const u8[:], limit: i64,
            out: u8[>..]&, total: i64&) -> const u8[:] {
    if needle.len == 0 { return INVALID_MUTATION; }
    if limit <= 0 { return "office.collaboration.find_limit_invalid"; }
    return walk_pdf(doc,ns,needle,limit,out,total);
}

// PDF find emits only the first occurrence in each live field or FreeText note.
fn pdf_hit(needle: const u8[:], value: const u8[:], id: const u8[:], page: i64,
           limit: i64, hits: u8[>..]&, total: i64&) {
    if total >= MAX_MATCHES { return; }
    let pos = find(value,needle);
    if pos < 0 { return; }
    total++;
    if total > limit { return; }
    if total > 1 { hits.push(','); }
    format(hits,"{\"occurrence\":",total,",\"text\":");
    json::format_string(hits,needle);
    hits.append(if page < 0 { ",\"fieldId\":" } else { ",\"annotationId\":" });
    json::format_string(hits,id);
    if page >= 0 { format(hits,",\"pageIndex\":",page,",\"annotationType\":3"); }
    format(hits,",\"indexUtf16\":",grapheme::utf16_len(value[..pos]),"}");
}

fn walk_pdf(doc: const ycrdt::YDoc&, ns: const u8[:], needle: const u8[:], limit: i64,
            out: u8[>..]&, total: i64&) -> const u8[:] {
    total = 0;
    let pages = pdf_pages(doc,ns);
    var forms = PdfCollection { .. };
    var notes = PdfCollection { .. };
    if pages < 1 || !pdf_records(doc,ns,true,forms) || !pdf_annotations(doc,ns,pages,notes) { return PDF_INVALID; }
    var data: u8[>..] = [];
    if limit == 0 { format(data,"{\"kind\":\"pdf\",\"pageCount\":",pages,",\"formFields\":["); }
    for rec,i in forms.order {
        let id = pdf_name(forms,rec);
        let value = pdf_string(doc,pdf_leaf(forms,rec,"value"));
        if limit > 0 { pdf_hit(needle,value,id,-1,limit,data,total); }
        else {
            if i > 0 { data.push(','); }
            data.append("{\"fieldId\":");
            json::format_string(data,id);
            data.append(",\"value\":");
            json::format_string(data,value);
            data.push('}');
        }
        if data.len > MAX_MESSAGE { return MUTATION_TOO_LARGE; }
    }
    if limit == 0 { data.append("],\"annotations\":["); }
    var comma = false;
    for rec in notes.order {
        if pdf_leaf(notes,rec,"deleted") >= 0 { continue; }
        let id = pdf_name(notes,rec);
        let page = pdf_number(doc,pdf_leaf(notes,rec,"pageIndex"));
        let ann = pdf_lookup(notes,rec,"annotation");
        let typ = pdf_number(doc,pdf_leaf(notes,ann,"type"));
        if limit > 0 {
            if typ == 3 { pdf_hit(needle,pdf_string(doc,pdf_leaf(notes,ann,"contents")),id,page,limit,data,total); }
        } else {
            if comma { data.push(','); }
            comma = true;
            data.append("{\"annotationId\":");
            json::format_string(data,id);
            format(data,",\"pageIndex\":",page,",\"annotationType\":",typ,",\"source\":");
            json::format_string(data,pdf_string(doc,pdf_leaf(notes,rec,"source")));
            data.append(",\"annotation\":");
            if !pdf_write_object(doc,notes,ann,data) { return PDF_INVALID; }
            data.push('}');
        }
        if data.len > MAX_MESSAGE { return MUTATION_TOO_LARGE; }
    }
    if limit > 0 {
        out.append("{\"search\":");
        json::format_string(out,needle);
        format(out,",\"matchCount\":",total,",\"truncated\":",total > limit,",\"matches\":[");
    }
    out.append(data[..]);
    out.append("]}");
    return "";
}

fn pdf_value_key(id: const u8[:], name: const u8[:], key: u8[>..]&) {
    key.push('[');
    json::format_string(key,id);
    key.push(',');
    let path = str("[\"value\",\"",name,"\"]");
    json::format_string(key,path[..]);
    key.push(']');
}

fn pdf_optional(n: json::Node?) -> bool {
    guard n else { return false; }
    match n.val { Null => { return false; }, _ => { return true; }, }
}

// Shape/type errors are invalid MCP parameters. Preconditions on well-typed
// values (an empty ID, missing span partner, etc.) are mutation errors.
fn pdf_parameters(mutation: json::Node?) -> bool {
    if pdf_review_action(session_text(mutation,"type")) { return pdf_review_parameters(mutation); }
    if pdf_annotation_action(session_text(mutation,"type")) { return pdf_annotation_parameters(mutation); }
    if !session_members(mutation,"type fieldId expectedValue value search indexUtf16") ||
       session_text(mutation,"type") != "pdf-set-form-value" { return false; }
    for key in split("fieldId expectedValue value search",' ') {
        let member = json::member(mutation,key);
        if key == "search" && !pdf_optional(member) { continue; }
        let _,ok = json::as_string(member);
        if !ok { return false; }
    }
    let node = json::member(mutation,"indexUtf16");
    if !pdf_optional(node) { return true; }
    let n = j_i64(node,-1);
    return n >= 0 && n <= 4294967295;
}

fn change_pdf(doc: ycrdt::YDoc&, ns: const u8[:], mutation: json::Node?, actor: const u8[:] = "") -> const u8[:] {
    if !pdf_parameters(mutation) { return INVALID_MUTATION; }
    if pdf_review_action(session_text(mutation,"type")) { return pdf_review(doc,ns,mutation,actor); }
    if pdf_annotation_action(session_text(mutation,"type")) {
        let issue = pdf_annotate(doc,ns,mutation);
        if issue.len > 0 { return issue; }
        var notes = PdfCollection { .. };
        return if pdf_annotations(doc,ns,pdf_pages(doc,ns),notes) { "" } else { PDF_INVALID };
    }
    let id = session_text(mutation,"fieldId");
    let expected = session_text(mutation,"expectedValue");
    let value = session_text(mutation,"value");
    let search = session_text(mutation,"search");
    let span = pdf_optional(json::member(mutation,"search"));
    let index = j_i64(json::member(mutation,"indexUtf16"),-1);
    if !pdf_identifier(id) || span != (index >= 0) || (span && search.len == 0) { return INVALID_MUTATION; }

    var forms = PdfCollection { .. };
    if !pdf_records(doc,ns,true,forms) { return PDF_INVALID; }
    let rec = pdf_lookup(forms,-1,id);
    if rec < 0 {
        if expected.len > 0 || span { return MATCH_CONFLICT; }
        if forms.order.len >= 1000000 { return MUTATION_TOO_LARGE; }
    } else if pdf_string(doc,pdf_leaf(forms,rec,"value")) != expected { return MATCH_CONFLICT; }
    var next: u8[>..] = [];
    if span {
        let start = grapheme::utf16_to_byte_offset(expected,index);
        if start < 0 || !starts_with(expected[start..],search) { return MATCH_CONFLICT; }
        next.append(expected[..start]);
        next.append(value);
        next.append(expected[start+search.len..]);
    } else { next.append(value); }
    if rec >= 0 && expected == next[..] { return ""; }
    if next.len > MAX_MESSAGE { return MUTATION_TOO_LARGE; }

    let fields = ycrdt::named(ns,"pdf.form-values.fields");
    var encoded: u8[>..] = [];
    json::format_string(encoded,next[..]);
    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let replacement,err = json::parse(encoded[..],nodes,buf);
    if err.len > 0 { return INVALID_MUTATION; }
    if rec < 0 {
        var id_key: u8[>..] = [];
        pdf_value_key(id,"id",id_key);
        var tmp: json::Node[>..] = [];
        var scratch: u8[>..] = [];
        let yes,e = json::parse("true",tmp,scratch);
        if e.len > 0 || !ycrdt::map_json(doc,ycrdt::named(ns,"pdf.form-values.presence"),id,yes) ||
           !ycrdt::map_json(doc,fields,id_key[..],json::member(mutation,"fieldId")) ||
           !ycrdt::array_push(doc,ycrdt::named(ns,"pdf.form-values.order"),id) { return PDF_INVALID; }
    }
    var key: u8[>..] = [];
    pdf_value_key(id,"value",key);
    if !ycrdt::map_json(doc,fields,key[..],replacement) { return PDF_INVALID; }
    return "";
}

fn pdf_annotation_action(action: const u8[:]) -> bool {
    return action == "pdf-create-annotation" || action == "pdf-update-annotation" || action == "pdf-delete-annotation";
}

fn pdf_review_action(action: const u8[:]) -> bool {
    return action == "pdf-propose-redaction" || action == "pdf-propose-page-rotation" ||
           action == "pdf-propose-page-deletion" || action == "pdf-propose-page-reorder" ||
           action == "pdf-decide-review";
}
