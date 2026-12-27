// Both reports consume document-order semantic entries. The collectors keep
// counting after the requested limit without accumulating further results.
namespace ooxml;
import std;
import json;
import koffice_formula;
import koffice_opc;
import .semantic;
import .annotated_xml;
import .annotated_comments;
import .annotated_sheet;
import .annotated_word;
import .annotated_slide;

root struct Inspection {
    limit: i64 = 200,
    count: i64 = 0,
    issues: bool = false,
    filter: u8[..40] = "",
    anchors: WordAnchor[>..] = [],
    at: u8[>..] = [],
    entries: u8[>..] = [],
    text: u8[>..] = [],
}

struct ViewField {
    key: u8[..64] = "",
    start: i64 = 0,
    length: i64 = 0,
}

root struct ViewProperties {
    fields: ViewField[>..] = [],
    pool: u8[>..] = [],
    style: u8[>..] = [],
}

fn view_property(props: ViewProperties&, key: const u8[:], value: const u8[:], empty: bool = false) {
    if value.len == 0 && !empty { return; }
    var field = ViewField { start: props.pool.len, length: value.len, .. };
    field.key.append(key);
    props.pool.append(value);
    for item,i in props.fields {
        if item.key[..] == key { props.fields[i] = field; return; }
    }
    props.fields.push(field);
}

fn field_value(props: const ViewProperties&, field: ViewField) -> const u8[:] {
    return props.pool[field.start..field.start+field.length];
}

fn view_value(props: const ViewProperties&, key: const u8[:]) -> const u8[:] {
    for field in props.fields {
        if field.key[..] == key { return field_value(props,field); }
    }
    return "";
}

// Reuse the existing cell and run readers' format dictionaries one entry at
// a time. No complete workbook tree is constructed for a limited report.
fn view_format(props: ViewProperties&, data: const u8[:], node: bool = false) -> bool {
    if data.len == 0 { return true; }
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let root,err = json::parse(data,nodes,decoded);
    if err.len > 0 { return false; }
    guard root else { return false; }
    var fields: json::Node? = root;
    if node { fields .= json::member(root,"format"); }
    guard fields else { return true; }
    json::each(fields) { item =>
        let value,ok = json::as_string(item);
        if !ok || item.key.len > 64 { return false; }
        view_property(props,item.key,value,true);
    }
    return true;
}

fn view_bounded(value: const u8[:], bytes: i64, out: u8[>..]&) {
    out.clear();
    if value.len <= bytes { out.append(value); return; }
    var end = bytes;
    while end > 0 && (value[end] & 192) == 128 { end--; }
    out.append(value[..end]);
    out.append("…");
}

fn view_escape(out: u8[>..]&, text: const u8[:]) {
    let hex = "0123456789abcdef";
    var i = 0;
    while i < text.len {
        let ch = text[i];
        if ch == '\n' { out.append("\\n"); }
        else if ch == '\r' { out.append("\\r"); }
        else if ch == '\t' { out.append("\\t"); }
        else if ch == '"' || ch == '\\' { out.push('\\'); out.push(ch); }
        else if ch < 32 || ch == 127 || (ch == 194 && i+1 < text.len && text[i+1] >= 128 && text[i+1] <= 159) {
            if ch == 194 { i++; }
            let code = text[i];
            out.append("\\u{");
            if code >= 16 { out.push(hex[code/16]); }
            out.push(hex[code%16]);
            out.push('}');
        } else { out.push(ch); }
        i++;
    }
}

fn view_internal(key: const u8[:]) -> bool {
    return key == "id" || key == "ownerPart" || key == "part" || key == "relationshipId" ||
           key == "linkRelationshipId" || key == "sheetId" || key == "slideId";
}

fn inspect_entry(book: const opc::Book&, report: Inspection&, path: const u8[:], label: const u8[:],
                 level: i64, text: const u8[:], props: ViewProperties&, owner: const u8[:] = "", background: const u8[:] = "") {
    if report.issues {
        ooxml_issues::inspect_entry_issues(book,report,path,label,text,props,owner,background);
        return;
    }
    report.count++;
    if report.count > report.limit { return; }
    var value: u8[>..] = [];
    view_bounded(text,4096,value);
    if report.count > 1 { report.entries.push(','); report.text.push('\n'); }
    for i in level { report.text.append("  "); }
    format(report.text,"[",path,"] [",label,"]");
    if text.len > 0 {
        report.text.append(" \"");
        view_escape(report.text,value[..]);
        report.text.push('"');
    }
    report.entries.append("{\"path\":");
    json::format_string(report.entries,path);
    format(report.entries,",\"type\":\"",formula::lower_ascii(label)[..],"\",\"level\":",level,",\"text\":");
    json::format_string(report.entries,value[..]);
    format(report.entries,",\"textTruncated\":",text.len > 4096);
    if props.style.len > 0 {
        view_bounded(props.style[..],512,value);
        report.text.append(" style=");
        view_escape(report.text,value[..]);
        report.entries.append(",\"style\":");
        json::format_string(report.entries,value[..]);
    }
    var info: u8[>..] = [];
    if props.fields.len > 1 {
        sort(props.fields[..]) { a,b => compare(a.key[..],b.key[..]) < 0 }
    }
    for field in props.fields {
        let key = field.key[..];
        if view_internal(key) { continue; }
        view_bounded(field_value(props,field),512,value);
        format(report.text," ",key,"=");
        view_escape(report.text,value[..]);
        info.push(if info.len == 0 { '{' } else { ',' });
        json::format_string(info,key);
        info.push(':');
        json::format_string(info,value[..]);
    }
    if info.len > 0 { format(report.entries,",\"format\":",info[..],"}"); }
    report.entries.push('}');
    if text.len > 4096 { report.text.append(" textTruncated=true"); }
}

fn inspect_document(book: const opc::Book&, report: Inspection&) -> bool {
    let kind = opc::detect_kind(book);
    if kind == opc::KIND_WORD { return inspect_word(book,report); }
    if kind == opc::KIND_SPREADSHEET { return inspect_spreadsheet(book,report); }
    if kind == opc::KIND_PRESENTATION { return inspect_presentation(book,report); }
    return false;
}

fn annotated_report(book: const opc::Book&, limit: i64, out: u8[>..]&, human: u8[>..]&) -> const u8[:] {
    out.clear();
    human.clear();
    if limit < 1 || limit > 1000 { return "use.office.annotated_limit_invalid"; }
    var report = Inspection { limit: limit, .. };
    if !inspect_document(book,report) { return "use.office.view_failed"; }
    human.append(report.text[..]);
    if report.count > limit {
        format(human,"\n... (showed ",limit," of ",report.count," annotated entries; use --limit up to 1000)");
    }
    format(out,"{\"kind\":\"",opc::kind_name(opc::detect_kind(book)),"\",\"limit\":",limit,",\"total\":",report.count,
           ",\"returned\":",min(limit,report.count),",\"truncated\":",report.count > limit,",\"text\":");
    json::format_string(out,human[..]);
    format(out,",\"entries\":[",report.entries[..],"]}");
    return "";
}
