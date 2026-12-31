// Local text files retain their original bytes outside the edited field.
namespace text_files;
import std;
import path;
import encoding.xml;
import koffice_xml;
import text.unicode;
import koffice_docx;
import koffice_formula;
import koffice_xlsx;

const LIMIT: i64 = 8388608;
const PLAIN: i64 = 1;
const CSV: i64 = 2;
const TSV: i64 = 3;
const HTML: i64 = 4;
const ODS: i64 = 5;
const XLS: i64 = 6;
const ODT: i64 = 7;
const ODP: i64 = 8;
const RTF: i64 = 9;

fn kind(name: const u8[:]) -> i64 {
    var ext = str(path::ext(name));
    to_lower(ext[..]);
    if ext[..] == ".html" || ext[..] == ".htm" { return HTML; }
    if ext[..] == ".xls" { return XLS; }
    if ext[..] == ".ods" { return ODS; }
    if ext[..] == ".odt" { return ODT; }
    if ext[..] == ".odp" { return ODP; }
    if ext[..] == ".rtf" { return RTF; }
    if ext[..] == ".txt" { return PLAIN; }
    if ext[..] == ".csv" { return CSV; }
    if ext[..] == ".tsv" { return TSV; }
    return 0;
}

struct Field {
    row: i64,
    col: i64,
    start: i64,
    end: i64,
}

fn separator(fmt: i64) -> u8 {
    if fmt == TSV { return '\t'; }
    return ',';
}

fn load(fmt: i64, raw: const u8[:], fields: Field[>..]&, doc: writer::WriterDocument&,
    sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&) -> bool {
    if raw.len > LIMIT || contains(raw,0) || !unicode::valid_utf8(raw) { return false; }
    fields.clear();
    var pos: i64 = if starts_with(raw,"\xEF\xBB\xBF") { 3 } else { 0 };
    if fmt == HTML { return load_html(raw,pos,fields,doc); }
    if fmt == PLAIN {
        writer::doc_init(doc,"","");
    } else {
        xlsx::model_init(sheet,calc);
        calc.hash_keys.clear();
        calc.hash_vals.clear();
        calc.named_ranges.clear();
    }
    var row: i64 = 0;
    var col: i64 = 0;
    var value: u8[>..] = [];
    let sep = separator(fmt);
    while pos < raw.len || col > 0 {
        if fields.len >= formula::MAX_CELLS { return false; }
        let start = pos;
        value.clear();
        if fmt != PLAIN && pos < raw.len && raw[pos] == '"' {
            pos++;
            while true {
                if pos == raw.len { return false; }
                let ch = raw[pos];
                pos++;
                if ch == '"' {
                    if pos == raw.len || raw[pos] != '"' { break; }
                    pos++;
                }
                value.push(ch);
            }
        } else {
            while pos < raw.len && raw[pos] != '\r' && raw[pos] != '\n' {
                if fmt != PLAIN && raw[pos] == sep { break; }
                if fmt != PLAIN && raw[pos] == '"' { return false; }
                pos++;
            }
            value.append(raw[start..pos]);
        }
        if fmt == PLAIN {
            writer::add_paragraph(doc,value[..],24);
        } else if !formula::set_cell_value(calc,0,row,col,formula::val_text(value[..])) { return false; }
        fields.push(Field { row: row, col: col, start: start, end: pos });
        if pos == raw.len { break; }
        if raw[pos] == sep {
            col++;
        } else {
            if raw[pos] == '\r' && pos+1 < raw.len && raw[pos+1] == '\n' { pos++; }
            if raw[pos] != '\n' { return false; }
            row++;
            col = 0;
        }
        pos++;
    }
    return true;
}

// Only leaf paragraphs and headings have an unambiguous editable text span.
// Keep the final body boundary for insertion without rewriting the envelope.
fn load_html(raw: const u8[:], start: i64, fields: Field[>..]&, doc: writer::WriterDocument&) -> bool {
    writer::doc_init(doc,"","");
    var parser = xml::parser_new(raw);
    parser.pos = start;
    if starts_with(raw[start..],"<!DOCTYPE html>") || starts_with(raw[start..],"<!doctype html>") {
        parser.pos += 15;
    }
    var opened = false;
    var head = false;
    var seen_head = false;
    var body = false;
    var ended = false;
    var closed = false;
    var value: u8[>..] = [];
    loop {
        let before = parser.pos;
        let tok = xml::next_token(parser);
        if tok.kind == xml::TOK_EOF { return closed; }
        if tok.kind == xml::TOK_TEXT && trim(raw[before..parser.pos]).len == 0 { continue; }
        if closed { return false; }
        let name = raw[tok.name_start..tok.name_start+tok.name_len];
        if tok.kind == xml::TOK_END_ELEM {
            if head && name == "head" { head = false; }
            else if body && name == "body" {
                fields.push(Field { row: fields.len, col: 0, start: before, end: before });
                body = false;
                ended = true;
            } else if ended && name == "html" { closed = true; }
            else { return false; }
            continue;
        }
        if head && name == "meta" && (tok.kind == xml::TOK_START_ELEM || tok.kind == xml::TOK_SELF_CLOSE) {
            let attrs = raw[tok.data_start..tok.data_start+tok.data_len];
            var charset = xml_dom::get_attr(attrs,"charset");
            to_lower(charset[..]);
            if charset[..] != "utf-8" { return false; }
            continue;
        }
        if tok.kind != xml::TOK_START_ELEM || ended { return false; }
        if !opened && name == "html" { opened = true; continue; }
        if !opened { return false; }
        if !body && !head {
            if name == "head" && !seen_head { head = true; seen_head = true; continue; }
            if name == "body" { body = true; continue; }
            return false;
        }
        let heading = name.len == 2 && name[0] == 'h' && name[1] >= '1' && name[1] <= '6';
        if (head && name != "title") || (body && name != "p" && !heading) { return false; }
        let first = parser.pos;
        var end = first;
        var close = xml::next_token(parser);
        if close.kind == xml::TOK_TEXT {
            end = parser.pos;
            close = xml::next_token(parser);
        }
        if close.kind != xml::TOK_END_ELEM || raw[close.name_start..close.name_start+close.name_len] != name { return false; }
        value.clear();
        if !xml::unescape(raw[first..end],value) { return false; }
        if head { continue; }
        if fields.len >= formula::MAX_CELLS { return false; }
        fields.push(Field { row: fields.len, col: 0, start: first, end: end });
        if heading { writer::add_heading(doc,name[1] as i64 - 48,value[..]); }
        else { writer::add_paragraph(doc,value[..],24); }
    }
}

fn change_html(raw: const u8[:], fields: const Field[:], row: i64, col: i64, count: i64,
    text: const u8[:], out: u8[>..]&) -> bool {
    let f = fields[if row < 0 { fields.len-1 } else { row }];
    out.append(raw[..f.start]);
    if row < 0 {
        out.append("<p>");
        xml::escape_text(text,out);
        out.append("</p>");
    } else {
        var decoded: u8[>..] = [];
        if !xml::unescape(raw[f.start..f.end],decoded) { return false; }
        xml::escape_text(decoded[..col],out);
        xml::escape_text(text,out);
        xml::escape_text(decoded[col+count..],out);
    }
    out.append(raw[f.end..]);
    return true;
}

fn newline(raw: const u8[:]) -> const u8[:] {
    for ch,i in raw {
        if ch == '\n' {
            if i > 0 && raw[i-1] == '\r' { return "\r\n"; }
            break;
        }
    }
    return "\n";
}

fn change(fmt: i64, raw: const u8[:], fields: const Field[:], row: i64, col: i64, count: i64,
    text: const u8[:], out: u8[>..]&) -> bool {
    if fmt == HTML { return change_html(raw,fields,row,col,count,text,out); }
    if fmt == PLAIN {
        if contains(text,'\r') || contains(text,'\n') { return false; }
        if row < 0 {
            out.append(raw);
            let eol = newline(raw);
            if fields.len > 0 && raw[raw.len-1] != '\n' { out.append(eol); }
            out.append(text);
            out.append(eol);
        } else {
            let start = fields[row].start + col;
            out.append(raw[..start]);
            out.append(text);
            out.append(raw[start+count..]);
        }
        return true;
    }
    let sep = separator(fmt);
    var start = raw.len;
    var end = raw.len;
    var last_row: i64 = -1;
    var last_col: i64 = 0;
    for f in fields {
        if f.row > row { break; }
        last_row = f.row;
        last_col = f.col;
        start = f.end;
        end = f.end;
        if f.row == row && f.col == col { start = f.start; break; }
    }
    out.append(raw[..start]);
    if last_row < row {
        let eol = newline(raw);
        for i in row-max(0,last_row) { out.append(eol); }
        last_col = 0;
    }
    for i in col-last_col { out.push(sep); }
    out.push('"');
    for ch in text {
        if ch == '"' { out.push('"'); }
        out.push(ch);
    }
    out.push('"');
    out.append(raw[end..]);
    return true;
}
