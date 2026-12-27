// File-independent, single-command operations. Inputs are borrowed only for
// the duration of a call. Each result owns its bytes, including JSON results.
namespace session_engine;
import std;
import path;
import json;
import encoding.xml;
import text.unicode;
import koffice_policy;
import koffice_grapheme;
import koffice_xml;
import koffice_opc;
import koffice_docx;
import koffice_formula;
import koffice_pptx;
import koffice_markdown;
import koffice_pdf;
import .sheets;
import .report_input;

const MAX_INPUT: i64 = opc::MAX_FILE;
const MAX_COMMAND: i64 = 65536;
const MAX_QUERY: i64 = 1024;
const MAX_LOCATIONS: i64 = 64;

// Extension routing only. The selected parser must still validate every file.
fn format_kind(name: const u8[:]) -> const u8[:] {
    var suffix = str(path::ext(name));
    to_lower(suffix[..]);
    if suffix[..] == ".docx" { return "docx"; }
    if suffix[..] == ".xlsx" { return "xlsx"; }
    if suffix[..] == ".pptx" { return "pptx"; }
    if suffix[..] == ".pdf" { return "pdf"; }
    if suffix[..] == ".md" || suffix[..] == ".markdown" { return "md"; }
    return "";
}

root struct Command {
    action: u8[..16] = "",
    needle: u8[>..] = [],
    format_name: u8[..24] = "",
    label: u8[>..] = [],
    start: i64 = 0,
    end: i64 = 0,
    text: u8[>..] = [],
    sheet: i64 = 0,
    row: i64 = 0,
    col: i64 = 0,
    page: i64 = 0,
    delta: i64 = 0,
}

// Require every field explicitly, then compare the count to the number
// consumed. JSON object counts include duplicate keys, even escaped aliases.
fn decode(kind: const u8[:], raw: const u8[:], cmd: Command&) -> bool {
    if raw.len == 0 || raw.len > MAX_COMMAND || !unicode::valid_utf8(raw) { return false; }
    cmd.action.clear();
    cmd.label.clear();
    cmd.format_name.clear();
    cmd.text.clear();
    cmd.needle.clear();
    cmd.sheet = 0;
    cmd.page = 0;
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let obj, error = json::parse(raw, nodes, decoded);
    if error.len != 0 { return false; }
    guard obj else { return false; }
    var count = 0;
    match obj.val {
        Obj x => { count = x.count; },
        _ => { return false; },
    }
    let action, ok = json::as_string(json::member(obj, "action"));
    if !ok || action.len == 0 || action.len > 16 { return false; }
    cmd.action.append(action);
    if kind == "md" && action == "format_markdown" {
        let name, named = json::as_string(json::member(obj,"command"));
        let start, left = json::as_i64(json::member(obj,"start"));
        let end, right = json::as_i64(json::member(obj,"end"));
        let expected, present = json::as_string(json::member(obj,"expected"));
        if !named || name.len == 0 || name.len > 24 || !left || !right || start < 0 || end < start ||
           end > MAX_INPUT || !present || expected.len > 16384 || !docx_search::valid_text(expected) ||
           grapheme::utf16_len(expected) != end-start { return false; }
        cmd.start = start;
        cmd.end = end;
        cmd.format_name.append(name);
        cmd.needle.append(expected);
        if json::member(obj,"argument") {
            let arg, has_arg = json::as_string(json::member(obj,"argument"));
            if !has_arg || arg.len > 16384 || !docx_search::valid_text(arg) ||
                (name != "image" && name != "link" && name != "link-edit" && name != "replace" && name != "code_block") {
                return false;
            }
            cmd.text.append(arg);
            count--;
        } else if name == "replace" || name == "link" || name == "link-edit" || name == "image" { return false; }
        if json::member(obj,"label") {
            let label, has_label = json::as_string(json::member(obj,"label"));
            if !has_label || label.len > 16384 || !docx_search::valid_text(label) ||
                (name != "link" && name != "link-edit" && name != "image") { return false; }
            cmd.label.append(label);
            count--;
        }
        return count == 5;
    }
    if kind == "pdf" {
        let delta, has_delta = json::as_i64(json::member(obj, "delta"));
        if action != "rotate_pdf" || !has_delta || delta == 0 || delta < -270 || delta > 270 || delta % 90 != 0 {
            return false;
        }
        cmd.delta = delta;
        if json::member(obj, "page") {
            let page, has_page = json::as_i64(json::member(obj, "page"));
            if !has_page || page < 0 || page >= pdf::PDF_MAX_PAGES { return false; }
            cmd.page = page;
            count--;
        }
        return count == 2;
    }
    let key = if action == "set_number" { "number" } else if action == "set_formula" { "formula" } else { "text" };
    let text, has_text = json::as_string(json::member(obj, key));
    if !has_text || text.len == 0 || text.len > 16384 || !docx_search::valid_text(text) { return false; }
    cmd.text.append(text);
    if kind == "docx" && action == "replace_text" {
        let needle, found = json::as_string(json::member(obj, "find"));
        if count != 3 || !found || needle.len == 0 || needle.len > 16384 ||
            needle == text || !docx_search::valid_text(needle) { return false; }
        cmd.needle.append(needle);
        return true;
    }
    if kind == "docx" || kind == "md" { return count == 2 && action == "type_text"; }
    if text.len > 256 { return false; }
    if kind == "pptx" { return count == 2 && action == "add_slide"; }
    if kind != "xlsx" { return false; }
    if action == "set_number" {
        if !report_input::number(text) { return false; }
    } else if action == "set_formula" {
        if !report_input::expression(text) { return false; }
    } else if action != "set_cell" { return false; }
    let row, has_row = json::as_i64(json::member(obj, "row"));
    let col, has_col = json::as_i64(json::member(obj, "col"));
    if !has_row || !has_col || !policy::spreadsheet_coord_ok(row, col) { return false; }
    cmd.row = row;
    cmd.col = col;
    if json::member(obj, "sheet") {
        let sheet, has_sheet = json::as_i64(json::member(obj, "sheet"));
        if !has_sheet || sheet < 0 || sheet >= opc::MAX_PARTS { return false; }
        cmd.sheet = sheet;
        count--;
    }
    return count == 4;
}

fn valid_command(kind: const u8[:], command: const u8[:]) -> bool {
    var cmd = Command { .. };
    return decode(kind, command, cmd);
}

fn root_is(src: const u8[:], tag: const u8[:], uri: const u8[:]) -> bool {
    var name: u8[>..] = [];
    var ns: u8[>..] = [];
    return xml_dom::root_info(src, name, ns) && name[..] == tag && ns[..] == uri;
}

// All supported writers address a canonical main part. Never infer which
// part is live from a familiar ZIP filename alone.
fn main_binding(book: const opc::Book&, target: const u8[:], kind: const u8[:]) -> bool {
    let rels = opc::read(book, "_rels/.rels");
    let types = opc::read(book, "[Content_Types].xml");
    if !root_is(rels, "Relationships", opc::REL) ||
        !root_is(types, "Types", "http://schemas.openxmlformats.org/package/2006/content-types") { return false; }
    let relation = str(opc::R, "/officeDocument");
    let absolute = str("/", target);
    let mime = str("application/vnd.openxmlformats-officedocument.",
        if kind == "docx" { "wordprocessingml.document" } else if kind == "xlsx" { "spreadsheetml.sheet" }
        else { "presentationml.presentation" }, ".main+xml");
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(rels, "Relationship", 2, spans) { return false; }
    var bound = false;
    for span in spans {
        var parser = xml::parser_new(rels[span.start..span.end]);
        let token = xml::next_token(parser);
        let pos = span.start + token.data_start;
        let attrs = rels[pos..pos+token.data_len];
        let role = xml_dom::get_attr(attrs, "Type");
        if !ends_with(role[..], "/officeDocument") { continue; }
        let path = xml_dom::get_attr(attrs, "Target");
        let mode = xml_dom::get_attr(attrs, "TargetMode", "Internal");
        if bound || role[..] != relation[..] || mode[..] != "Internal" ||
            xml_dom::get_attr(attrs, "Id").len == 0 ||
            (path[..] != target && path[..] != absolute[..]) { return false; }
        bound = true;
    }
    if !bound || !xml_dom::find_spans_at_depth(types, "Override", 2, spans) { return false; }
    var declared = false;
    for span in spans {
        var parser = xml::parser_new(types[span.start..span.end]);
        let token = xml::next_token(parser);
        let pos = span.start + token.data_start;
        let attrs = types[pos..pos+token.data_len];
        if xml_dom::get_attr(attrs, "PartName")[..] != absolute[..] { continue; }
        if declared || xml_dom::get_attr(attrs, "ContentType")[..] != mime[..] { return false; }
        declared = true;
    }
    return declared;
}

fn open_package(kind: const u8[:], data: const u8[:], book: opc::Book&) -> bool {
    if !opc::open(data, book) { return false; }
    let target = if kind == "docx" { "word/document.xml" } else if kind == "xlsx" { "xl/workbook.xml" }
        else if kind == "pptx" { "ppt/presentation.xml" } else { "" };
    if target.len == 0 { return false; }
    for _, i in book.parts {
        let key = opc::name(book, i);
        if (ends_with(key, ".xml") || ends_with(key, ".rels")) && !xml_dom::validate(opc::read(book, key)) {
            return false;
        }
        if key != target && (key == "word/document.xml" || key == "xl/workbook.xml" || key == "ppt/presentation.xml") {
            return false;
        }
    }
    if !main_binding(book, target, kind) { return false; }
    let src = opc::read(book, target);
    if kind == "docx" { return root_is(src, "document", markup::WORD_NS); }
    if kind == "xlsx" { return root_is(src, "workbook", markup::XL_NS); }
    return root_is(src, "presentation", markup::PPT_NS);
}

fn read_word(book: const opc::Book&, doc: writer::WriterDocument&) -> bool {
    let src = opc::read(book, "word/document.xml");
    var body: xml_dom::Span[>..] = [];
    var ps: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src, "body", 2, body) || body.len != 1 ||
        !xml_dom::find_spans_at_depth(src, "p", 3, ps) || ps.len > 200000 { return false; }
    writer::doc_init(doc, "", "");
    var text: u8[>..] = [];
    for p in ps {
        if p.start < body[0].inner_start || p.end > body[0].inner_end ||
            !xml_dom::extract_t_text(src[p.start..p.end], text) { return false; }
        writer::add_paragraph(doc, text[..], 24);
    }
    return true;
}

// Offsets are zero-based byte offsets within a paragraph, cell, slide
// element, Markdown source or PDF page. The match count is never truncated.
fn locate(source: const u8[:], needle: const u8[:], where: const u8[:], hits: i64&, out: u8[>..]&) {
    if needle.len == 0 { return; }
    var offset = 0;
    while offset + needle.len <= source.len {
        let delta = find(source[offset..], needle);
        if delta < 0 { break; }
        offset += delta;
        if hits < MAX_LOCATIONS {
            if hits > 0 { out.push(','); }
            format(out, "{", where, "\"offset\":", offset, "}");
        }
        hits++;
        offset += needle.len;
    }
}

fn analyze(kind: const u8[:], data: const u8[:], needle: const u8[:], result: u8[>..]&) -> bool {
    if data.len > MAX_INPUT { return false; }
    var hits = 0;
    var locations: u8[>..] = [];
    if kind == "md" {
        var md = markdown::MdDocument { .. };
        if !unicode::valid_utf8(data) || starts_with(data, "%PDF-") || !markdown::parse(data, md) { return false; }
        format(result, "\"blocks\":", md.blocks.len, ",\"headings\":", md.stats.heading_count);
        locate(data, needle, "", hits, locations);
    } else if kind == "pdf" {
        var doc = pdf::PdfDocument { .. };
        if !pdf::open_bytes(data, doc) || doc.pages.len == 0 { return false; }
        format(result, "\"pages\":", doc.pages.len, ",\"rotation\":", doc.pages[0].rotation_deg);
        if needle.len > 0 {
            for p, i in doc.pages {
                locate(doc.text_pool[p.text_off..p.text_off+p.text_len], needle, str("\"page\":", i, ",")[..], hits, locations);
            }
        }
    } else {
        var book = opc::Book { .. };
        if !open_package(kind, data, book) { return false; }
        if kind == "docx" {
            var doc = writer::WriterDocument { .. };
            if !read_word(book, doc) { return false; }
            format(result, "\"paragraphs\":", doc.blocks.len);
            if needle.len > 0 {
                for p, i in doc.blocks {
                    locate(doc.text_pool[p.text_off..p.text_off+p.text_len], needle, str("\"paragraph\":", i, ",")[..], hits, locations);
                }
            }
        } else if kind == "pptx" {
            var deck = pptx::PresentationDeck { .. };
            if !slide_import::load(book, deck) || !slide_notes::load(book, deck) { return false; }
            format(result, "\"slides\":", deck.slides.len);
            if needle.len > 0 {
                for e, i in deck.elements {
                    let where = str("\"slide\":", e.slide_index, ",\"element\":", i, ",");
                    locate(e.text[..], needle, where[..], hits, locations);
                }
            }
        } else {
            var calc = formula::Workbook { .. };
            var sheets = ooxml::SheetList { .. };
            if !session_sheets::load(book, sheets, calc) { return false; }
            format(result, "\"sheets\":", calc.sheet_count, ",\"cells\":", calc.cells.len);
            if needle.len > 0 {
                var text: u8[>..] = [];
                for c in calc.cells {
                    text.clear();
                    formula::format_val(c.cached, text);
                    let where = str("\"sheet\":", c.sheet, ",\"row\":", c.row, ",\"col\":", c.col, ",");
                    locate(text[..], needle, where[..], hits, locations);
                }
            }
        }
    }
    if needle.len > 0 {
        format(result, ",\"matches\":", hits, ",\"locations\":[", locations[..], "],\"truncated\":", hits > MAX_LOCATIONS);
    }
    return true;
}

fn validate(kind: const u8[:], data: const u8[:]) -> bool {
    var result: u8[>..] = [];
    return analyze(kind, data, "", result);
}

fn report(kind: const u8[:], data: const u8[:], needle: const u8[:]) -> u8[>..] {
    var info: u8[>..] = [];
    if !analyze(kind, data, needle, info) { return []; }
    return str("{\"ok\":true,\"kind\":\"", kind, "\",\"bytes\":", data.len, ",", info[..], "}");
}

fn inspect_json(kind: const u8[:], data: const u8[:]) -> u8[>..] {
    return report(kind, data, "");
}

fn query_json(kind: const u8[:], data: const u8[:], query: const u8[:]) -> u8[>..] {
    if query.len == 0 || query.len > MAX_QUERY || contains(query, 0) || !unicode::valid_utf8(query) { return []; }
    return report(kind, data, query);
}

// Edits address the same top-level paragraphs as query(). Also scan nested
// paragraphs so a second occurrence inside a table cannot be overlooked.
fn unique_match(book: const opc::Book&, doc: const writer::WriterDocument&, needle: const u8[:],
        para: i64&, pos: i64&) -> bool {
    if needle.len == 0 || needle.len > 16384 || !docx_search::valid_text(needle) { return false; }
    let src = opc::read(book, "word/document.xml");
    var parser = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    var start = -1;
    var paragraph = 0;
    var selected = -1;
    var offset = -1;
    var text: u8[>..] = [];
    loop {
        let before = parser.pos;
        let tok = xml::next_token(parser);
        if !xml_dom::step_nest(nest,src,tok) { return false; }
        if tok.kind == xml::TOK_EOF { break; }
        if xml_dom::local_name(src[tok.name_start..tok.name_start+tok.name_len]) != "p" { continue; }
        if tok.kind == xml::TOK_SELF_CLOSE {
            if nest.names.len == 2 { paragraph++; }
        } else if tok.kind == xml::TOK_START_ELEM {
            if start >= 0 { return false; }
            start = before;
        } else if tok.kind == xml::TOK_END_ELEM {
            if start < 0 || !xml_dom::extract_t_text(src[start..parser.pos],text) { return false; }
            start = -1;
            let at = find(text[..],needle);
            if at >= 0 {
                // Include overlapping occurrences, for example "aa" in "aaa".
                if selected >= 0 || nest.names.len != 2 || find(text[at+1..],needle) >= 0 { return false; }
                selected = paragraph;
                offset = at;
                var stops: i64[>..] = [];
                grapheme::offsets(text[..],stops);
                var left = false;
                var right = false;
                for stop in stops {
                    if stop == at { left = true; }
                    if stop == at+needle.len { right = true; }
                }
                if !left || !right { return false; }
            }
            if nest.names.len == 2 { paragraph++; }
        }
    }
    if selected < 0 || paragraph != doc.blocks.len { return false; }
    para = selected+1;
    pos = offset;
    return true;
}

// Room splices carry a one-based paragraph and a zero-based UTF-8 offset.
// The identity splice checks fields and tracked changes without rewriting.
fn unique_location(data: const u8[:], needle: const u8[:], paragraph: i64&, offset: i64&) -> bool {
    var book = opc::Book { .. };
    var doc = writer::WriterDocument { .. };
    var para = 0;
    var pos = 0;
    if !open_package("docx",data,book) || !read_word(book,doc) ||
        !unique_match(book,doc,needle,para,pos) || !docx_splice::apply(book,para,pos,needle.len,needle) {
        return false;
    }
    paragraph = para;
    offset = pos;
    return true;
}

fn replace_unique(book: opc::Book&, doc: writer::WriterDocument&, needle: const u8[:],
        replacement: const u8[:], out: u8[>..]&) -> bool {
    var para = 0;
    var offset = 0;
    if !unique_match(book,doc,needle,para,offset) { return false; }
    let count = doc.blocks.len;
    let before = doc.blocks[para-1];
    let expected = str(doc.text_pool[before.text_off..before.text_off+offset],replacement,
        doc.text_pool[before.text_off+offset+needle.len..before.text_off+before.text_len]);
    if !docx_splice::apply(book,para,offset,needle.len,replacement) || !opc::save_book(book,out) {
        return false;
    }
    var checked = opc::Book { .. };
    if !open_package("docx",out[..],checked) || !read_word(checked,doc) || doc.blocks.len != count { return false; }
    let p = doc.blocks[para-1];
    return doc.text_pool[p.text_off..p.text_off+p.text_len] == expected[..];
}

fn edit_package(kind: const u8[:], data: const u8[:], cmd: const Command&, out: u8[>..]&) -> bool {
    var book = opc::Book { .. };
    if !open_package(kind, data, book) { return false; }
    if kind == "xlsx" {
        return session_sheets::edit(book, cmd.sheet, cmd.row, cmd.col, cmd.text[..], out, cmd.action[..]);
    }
    var check = opc::Book { .. };
    if kind == "docx" {
        var doc = writer::WriterDocument { .. };
        if !read_word(book, doc) { return false; }
        let n = doc.blocks.len;
        if cmd.action[..] == "replace_text" {
            return replace_unique(book, doc, cmd.needle[..], cmd.text[..], out);
        }
        var path: u8[>..] = [];
        var node: u8[>..] = [];
        if !ooxml_edit::add_paragraph(book, cmd.text[..], path, node) || !opc::save_book(book, out) ||
            !open_package(kind, out[..], check) || !read_word(check, doc) || doc.blocks.len != n+1 { return false; }
        let last = doc.blocks[n];
        return doc.text_pool[last.text_off..last.text_off+last.text_len] == cmd.text[..];
    }
    var deck = pptx::PresentationDeck { .. };
    if !slide_import::load(book, deck) || !slide_notes::load(book, deck) { return false; }
    let n = deck.slides.len;
    if !slide_save::apply(book, true, n, cmd.text[..]) || !opc::save_book(book, out) ||
        !open_package(kind, out[..], check) || !slide_import::load(check, deck) ||
        !slide_notes::load(check, deck) || deck.slides.len != n+1 { return false; }
    for elem in deck.elements {
        if elem.slide_index == n && elem.text[..] == cmd.text[..] { return true; }
    }
    return false;
}

// No session mutation is published until the serialized result has been
// decoded and the target operation verified against its semantic model.
fn edit(kind: const u8[:], data: const u8[:], command: const u8[:]) -> u8[>..] {
    var cmd = Command { .. };
    if data.len > MAX_INPUT || !decode(kind, command, cmd) { return []; }
    var out: u8[>..] = [];
    if kind == "md" {
        if !validate(kind, data) { return []; }
        if cmd.action[..] == "format_markdown" {
            let a = grapheme::utf16_to_byte_offset(data,cmd.start);
            let b = grapheme::utf16_to_byte_offset(data,cmd.end);
            if a < 0 || b < a || data[a..b] != cmd.needle[..] { return []; }
            let _,_,ok = markdown::apply_editor_command(data,cmd.start,cmd.end,markdown::MODE_SOURCE,
                cmd.format_name[..],cmd.text[..],cmd.label[..],out);
            if !ok { return []; }
        } else {
            out.append(data);
            if data.len > 0 && data[data.len-1] != '\n' { out.push('\n'); }
            out.append(cmd.text[..]);
            out.push('\n');
        }
        if !validate(kind, out[..]) { return []; }
    } else if kind == "pdf" {
        var doc = pdf::PdfDocument { .. };
        if !pdf::open_bytes(data, doc) || !pdf::rotate_page(doc, cmd.page, cmd.delta) { return []; }
        let rotation = doc.pages[cmd.page].rotation_deg;
        let count = doc.pages.len;
        if !pdf::export_organized_pdf(doc, out) || out.len > MAX_INPUT || !pdf::open_bytes(out[..], doc) ||
            doc.pages.len != count || doc.pages[cmd.page].rotation_deg != rotation { return []; }
    } else if !edit_package(kind, data, cmd, out) { return []; }
    if out[..] == data { return []; }
    return out;
}

// Shared by local proposals and authenticated room replay. Return only the
// final, verified bytes. No prefix survives any failed operation.
fn edit_batch(kind: const u8[:], source: const u8[:], batch: const u8[:], minimum: i64 = 1) -> u8[>..] {
    if batch.len == 0 || batch.len > 1048576 { return []; }
    var reader = json::reader(batch);
    var starts: i64[>..] = [];
    var ends: i64[>..] = [];
    json::each_element(reader) {
        if starts.len >= 32 { return []; }
        starts.push(reader.pos);
        json::skip(reader);
        ends.push(reader.pos);
    }
    if starts.len < minimum || !json::finish(reader) { return []; }
    var staged: u8[>..] = [];
    staged.append(source);
    for i in starts.len {
        let change = batch[starts[i]..ends[i]];
        let result = edit(kind,staged[..],change);
        if result.len == 0 { return []; }
        staged.clear();
        staged.append(result[..]);
    }
    return staged;
}
