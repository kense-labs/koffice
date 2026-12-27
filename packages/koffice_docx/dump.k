// Versioned replay serializes typed mutations only. The application must
// apply them to the current blank template and compare every uncompressed
// package part before publishing an artifact.
namespace office_dump;
import std;
import crypto;
import hex;
import json;
import koffice_opc;
import koffice_xml;
import .semantic;
import .dump_sheet;
import .dump_decode;
import .dump_slides;

const FORMAT: const u8[:] = "aster.office.native-replay";
const UNSUPPORTED: const u8[:] = "use.office.dump_unsupported";
const MAX_BYTES: i64 = 8388608;
const INLINE_BYTES: i64 = 1048576;
const MAX_MUTATIONS: i64 = 10000;

root struct Plan {
    mutations: u8[>..] = [],
    path: u8[>..] = [],
    count: i64 = 0,
    style_invalid: bool = false,
}

fn hash_size(hash: crypto::Sha256&, size: i64) {
    var bytes: u8[8] = [0,0,0,0,0,0,0,0];
    for i in 8 { bytes[7-i] = ((size >> (8*i)) & 255) as! u8; }
    crypto::sha256_update(hash,bytes[..]);
}

fn fingerprint(book: const opc::Book&) -> u8[>..] {
    var order: i64[>..] = [];
    for part,i in book.parts { if !part.deleted { order.push(i); } }
    sort(order[..]) { a,b => compare(opc::name(book,a),opc::name(book,b)) < 0 }
    var hash = crypto::sha256_init();
    crypto::sha256_update(hash,"aster-office-package-v1\x00");
    hash_size(hash,order.len);
    for i in order {
        let part = book.parts[i];
        let key = opc::name(book,i);
        hash_size(hash,key.len);
        crypto::sha256_update(hash,key);
        hash_size(hash,part.size);
        crypto::sha256_update(hash,book.buffer[part.offset..part.offset+part.size]);
    }
    let digest = crypto::sha256_final(hash);
    var out: u8[>..] = [];
    hex::encode(out,digest[..]);
    return out;
}

fn differing_part(source: const opc::Book&, candidate: const opc::Book&) -> u8[>..] {
    var first: u8[>..] = [];
    for part,i in source.parts {
        if part.deleted { continue; }
        let key = opc::name(source,i);
        if first.len > 0 && compare(first[..],key) < 0 { continue; }
        if opc::index(candidate,key) < 0 || opc::read(source,key) != opc::read(candidate,key) { first.clear(); first.append(key); }
    }
    for part,i in candidate.parts {
        if part.deleted { continue; }
        let key = opc::name(candidate,i);
        if (first.len == 0 || compare(key,first[..]) < 0) && opc::index(source,key) < 0 { first.clear(); first.append(key); }
    }
    return first;
}

fn blank(kind: i64, book: opc::Book&) -> bool {
    var bytes: u8[>..] = [];
    let made = if kind == opc::KIND_WORD { markup::create_blank_docx(bytes) }
        else if kind == opc::KIND_SPREADSHEET { markup::create_blank_xlsx(bytes) }
        else { kind == opc::KIND_PRESENTATION && markup::create_blank_pptx(bytes) };
    return made && opc::open(bytes[..],book);
}

fn start(plan: Plan&, operation: const u8[:]) -> bool {
    plan.count++;
    if plan.count > MAX_MUTATIONS || plan.mutations.len > MAX_BYTES { return false; }
    if plan.count > 1 { plan.mutations.push(','); }
    format(plan.mutations,"{\"operation\":\"",operation,"\"");
    return true;
}

fn field(out: u8[>..]&, key: const u8[:], value: const u8[:]) {
    if out[out.len-1] != '{' { out.push(','); }
    format(out,"\"",key,"\":");
    json::format_string(out,value);
}

fn optional(out: u8[>..]&, key: const u8[:], value: const u8[:]) {
    if value.len > 0 { field(out,key,value); }
}

fn word(book: const opc::Book&, plan: Plan&) -> bool {
    for part,i in book.parts {
        if part.deleted { continue; }
        let key = opc::name(book,i);
        if starts_with(key,"word/header") || starts_with(key,"word/footer") {
            plan.path.append(if starts_with(key,"word/header") { "/header[1]" } else { "/footer[1]" });
            return false;
        }
    }
    let src = opc::read(book,"word/document.xml");
    var paragraphs: xml_dom::Span[>..] = [];
    var tables: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"p",3,paragraphs) || !xml_dom::find_spans_at_depth(src,"tbl",3,tables) { return false; }
    let native = native_template::matches(book);
    if native && (paragraphs.len == 0 || (tables.len > 0 && tables[0].start < paragraphs[0].start)) {
        if !start(plan,"remove") { return false; }
        plan.mutations.append(",\"path\":\"/body/p[1]\"}");
    }
    var p = 0;
    var t = 0;
    while p < paragraphs.len || t < tables.len {
        if t == tables.len || (p < paragraphs.len && paragraphs[p].start < tables[t].start) {
            let span = paragraphs[p];
            p++;
            let paragraph = src[span.start..span.end];
            var text: u8[>..] = [];
            if !xml_dom::extract_t_text(paragraph,text) { return false; }
            if native && p == 1 && t == 0 {
                var runs: xml_dom::Span[>..] = [];
                if !xml_dom::find_spans_at_depth(paragraph,"r",2,runs) { return false; }
                if runs.len == 0 && text.len == 0 { continue; }
            }
            // Both appenders consume the first self-closing placeholder.
            // Setting that path directly in Aster produces a run outside w:p.
            if !start(plan,"add-paragraph") { return false; }
            field(plan.mutations,"parent","/body");
            field(plan.mutations,"text",text[..]);
            plan.mutations.push('}');
        } else {
            let span = tables[t];
            t++;
            if !word_table(src[span.start..span.end],t,plan) {
                format(plan.path,"/body/tbl[",t,"]");
                return false;
            }
        }
    }
    return true;
}

fn word_table(table: const u8[:], index: i64, plan: Plan&) -> bool {
    var rows: xml_dom::Span[>..] = [];
    var cells: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(table,"tr",2,rows) || rows.len == 0 { return false; }
    var width = 0;
    var text: u8[>..] = [];
    for row,r in rows {
        let data = table[row.start..row.end];
        if !xml_dom::find_spans_at_depth(data,"tc",2,cells) || cells.len == 0 { return false; }
        if r == 0 {
            width = cells.len;
            if !start(plan,"add-table") { return false; }
            format(plan.mutations,",\"parent\":\"/body\",\"rows\":",rows.len,",\"columns\":",width,"}");
        }
        if cells.len != width { return false; }
        for cell,c in cells {
            text.clear();
            if !xml_dom::extract_t_text(data[cell.start..cell.end],text) { return false; }
            if text.len == 0 { continue; }
            if !start(plan,"set-text") { return false; }
            format(plan.mutations,",\"path\":\"/body/tbl[",index,"]/tr[",r+1,"]/tc[",c+1,"]\"");
            field(plan.mutations,"text",text[..]);
            plan.mutations.push('}');
        }
    }
    return true;
}

fn collect(book: const opc::Book&, plan: Plan&) -> const u8[:] {
    let kind = opc::detect_kind(book);
    plan.mutations.push('[');
    let ok = if kind == opc::KIND_WORD { word(book,plan) }
        else if kind == opc::KIND_SPREADSHEET { spreadsheet(book,plan) }
        else { kind == opc::KIND_PRESENTATION && presentation(book,plan) };
    plan.mutations.push(']');
    if plan.style_invalid { return "use.office.spreadsheet_style_invalid"; }
    if plan.count > MAX_MUTATIONS { return "use.office.dump_mutation_limit"; }
    if plan.mutations.len > MAX_BYTES { return "use.office.dump_output_too_large"; }
    return if ok { "" } else { UNSUPPORTED };
}

fn artifact(kind: i64, base: const u8[:], result: const u8[:], mutations: const u8[:], out: u8[>..]&) {
    format(out,"{\"format\":\"",FORMAT,"\",\"schemaVersion\":1,\"documentKind\":\"",opc::kind_name(kind),
           "\",\"scope\":\"/\",\"base\":\"blank\",\"baseSha256\":\"",base,"\",\"resultSha256\":\"",result,
           "\",\"mutations\":",mutations,"}");
}

// Pretty-print the generated compact JSON without reordering object members.
fn pretty(src: const u8[:], out: u8[>..]&) -> bool {
    var depth = 0;
    var quoted = false;
    var escaped = false;
    for ch,i in src {
        if quoted {
            if escaped { escaped = false; }
            else if ch == '\\' { escaped = true; }
            else if ch == '"' { quoted = false; }
            out.push(ch);
            continue;
        }
        if ch == '"' { quoted = true; }
        let open = ch == '[' || ch == '{';
        let close = ch == ']' || ch == '}';
        if close { depth--; }
        if !close { out.push(ch); }
        if open { depth++; }
        if ch == ':' { out.push(' '); }
        if ch == ',' || (open && src[i+1] != ']' && src[i+1] != '}') || (close && src[i-1] != '[' && src[i-1] != '{') {
            out.push('\n');
            for j in depth { out.append("  "); }
        }
        if close { out.push(ch); }
        if out.len > MAX_BYTES { return false; }
    }
    out.push('\n');
    return out.len <= MAX_BYTES;
}
