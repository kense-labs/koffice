// A local ODS grid retains the source archive and byte offsets in content.xml.
// Repeated rows, formulas and rich cells cannot be edited with a single span.
namespace ods;
import std;
import encoding.xml;
import koffice_xml;
import koffice_opc;
import koffice_formula;
import koffice_xlsx;
import .text_files;

const MIME: const u8[:] = "application/vnd.oasis.opendocument.spreadsheet";
const PART: const u8[:] = "content.xml";

fn load(raw: const u8[:], fields: text_files::Field[>..]&, sheet: xlsx::SpreadsheetModel&,
    calc: formula::Workbook&) -> bool {
    var book = opc::Book { .. };
    if !opc::open_archive(raw,book,text_files::LIMIT,opc::MAX_INFLATED) || opc::read(book,"mimetype") != MIME ||
       !xml_dom::validate(opc::read(book,"META-INF/manifest.xml")) { return false; }
    for _,i in book.parts {
        let key = opc::name(book,i);
        if starts_with(key,"META-INF/") && key != "META-INF/manifest.xml" { return false; }
    }
    let src = opc::read(book,PART);
    if src.len > text_files::LIMIT || !xml_dom::validate(src) { return false; }
    fields.clear();
    xlsx::model_init(sheet,calc);
    calc.hash_keys.clear();
    calc.hash_vals.clear();
    calc.named_ranges.clear();
    var parser = xml::parser_new(src);
    var depth: i64 = 0;
    var body = false;
    var seen_body = false;
    var spreadsheet = false;
    var table = false;
    var row: i64 = -1;
    var col: i64 = 0;
    loop {
        let start = parser.pos;
        let tok = xml::next_token(parser);
        if tok.kind == xml::TOK_EOF { return table && fields.len > 0; }
        if tok.kind == xml::TOK_END_ELEM {
            depth--;
            if depth == 1 { body = false; }
            continue;
        }
        if tok.kind == xml::TOK_TEXT {
            if body && trim(src[start..parser.pos]).len > 0 { return false; }
            continue;
        }
        if tok.kind == xml::TOK_COMMENT || (tok.kind == xml::TOK_PI && depth == 0) { continue; }
        if tok.kind != xml::TOK_START_ELEM && tok.kind != xml::TOK_SELF_CLOSE { return false; }
        let tag = src[tok.name_start..tok.name_start+tok.name_len];
        let attrs = src[tok.data_start..tok.data_start+tok.data_len];
        if depth == 0 {
            if tag != "office:document-content" ||
                xml_dom::get_attr(attrs,"xmlns:office")[..] != "urn:oasis:names:tc:opendocument:xmlns:office:1.0" ||
                xml_dom::get_attr(attrs,"xmlns:table")[..] != "urn:oasis:names:tc:opendocument:xmlns:table:1.0" ||
                xml_dom::get_attr(attrs,"xmlns:text")[..] != "urn:oasis:names:tc:opendocument:xmlns:text:1.0" { return false; }
        } else if depth == 1 && tag == "office:body" {
            if seen_body { return false; }
            body = true;
            seen_body = true;
        } else if body {
            if find(attrs,"xmlns:") >= 0 || find(attrs,"table:protection-key") >= 0 { return false; }
            if depth == 2 && tag == "office:spreadsheet" && !spreadsheet {
                spreadsheet = true;
            } else if depth == 3 && tag == "table:table" && !table {
                let name = xml_dom::get_attr(attrs,"table:name");
                if !xlsx::is_valid_sheet_name(name[..]) || contains(name[..],'\n') ||
                    xml_dom::get_attr(attrs,"table:protected","false")[..] != "false" { return false; }
                calc.sheet_names.clear();
                calc.sheet_names.append(name[..]);
                table = true;
            } else if depth == 4 && tag == "table:table-column" && tok.kind == xml::TOK_SELF_CLOSE {
                continue;
            } else if depth == 4 && tag == "table:table-row" {
                if find(attrs,"table:number-rows-repeated") >= 0 || row >= formula::MAX_CELLS-1 { return false; }
                row++;
                col = 0;
            } else if depth == 5 && tag == "table:table-cell" {
                if fields.len >= formula::MAX_CELLS || !read_cell(parser,tok,attrs,row,col,calc) { return false; }
                fields.push(text_files::Field { row: row, col: col, start: start, end: parser.pos });
                col++;
                continue;
            } else { return false; }
        }
        if tok.kind == xml::TOK_START_ELEM { depth++; }
    }
}

fn read_cell(parser: xml::Parser&, tok: xml::Token, attrs: const u8[:], row: i64, col: i64,
    calc: formula::Workbook&) -> bool {
    var pos = 0;
    var key: u8[>..] = [];
    var val: u8[>..] = [];
    var kind: u8[>..] = [];
    var number: u8[>..] = [];
    while pos < attrs.len {
        if trim(attrs[pos..]).len == 0 { break; }
        if !xml::next_attr(attrs,pos,key,val) { return false; }
        if key[..] == "office:value-type" { kind.append(val[..]); }
        else if key[..] == "office:value" { number.append(val[..]); }
        else if key[..] != "table:style-name" { return false; }
    }
    var text: u8[>..] = [];
    if tok.kind == xml::TOK_START_ELEM {
        let src = parser.src;
        var child = xml::next_token(parser);
        if child.kind == xml::TOK_START_ELEM && src[child.name_start..child.name_start+child.name_len] == "text:p" {
            if trim(src[child.data_start..child.data_start+child.data_len]).len != 0 { return false; }
            child = xml::next_token(parser);
            if child.kind == xml::TOK_TEXT {
                if !xml::unescape(src[child.data_start..child.data_start+child.data_len],text) { return false; }
                child = xml::next_token(parser);
            }
            if child.kind != xml::TOK_END_ELEM { return false; }
            child = xml::next_token(parser);
        }
        if child.kind != xml::TOK_END_ELEM { return false; }
    }
    if kind[..] == "float" {
        let n,ok = formula::parse_f64_strict(number[..]);
        return ok && formula::set_cell_value(calc,0,row,col,formula::val_num(n));
    }
    return (kind[..] == "string" || (kind.len == 0 && text.len == 0)) && number.len == 0 &&
        formula::set_cell_value(calc,0,row,col,formula::val_text(text[..]));
}

fn change(raw: const u8[:], fields: const text_files::Field[:], row: i64, col: i64,
    text: const u8[:], numeric: bool, out: u8[>..]&) -> bool {
    if text.len > formula::MAX_TEXT_BYTES || trim(text) != text || find(text,"  ") >= 0 { return false; }
    for ch in text { if ch < 32 { return false; } }
    for f in fields {
        if f.row != row || f.col != col { continue; }
        var book = opc::Book { .. };
        if !opc::open_archive(raw,book,text_files::LIMIT,opc::MAX_INFLATED) { return false; }
        let src = opc::read(book,PART);
        var parser = xml::parser_new(src[f.start..f.end]);
        let tok = xml::next_token(parser);
        let style = xml_dom::get_attr(parser.src[tok.data_start..tok.data_start+tok.data_len],"table:style-name");
        var updated: u8[>..] = [];
        updated.append(src[..f.start]);
        updated.append("<table:table-cell");
        if style.len > 0 {
            updated.append(" table:style-name=\"");
            xml::escape_attr(style[..],updated);
            updated.push('"');
        }
        if numeric {
            updated.append(" office:value-type=\"float\" office:value=\"");
            updated.append(text);
            updated.push('"');
        } else { updated.append(" office:value-type=\"string\""); }
        updated.append("><text:p>");
        xml::escape_text(text,updated);
        updated.append("</text:p></table:table-cell>");
        updated.append(src[f.end..]);
        // ODF requires mimetype to be the first, uncompressed ZIP entry.
        let i = opc::index(book,"mimetype");
        let first = book.parts[0];
        book.parts[0] = book.parts[i];
        book.parts[i] = first;
        return opc::set_part(book,PART,updated[..]) && opc::save_book(book,out);
    }
    return false;
}
