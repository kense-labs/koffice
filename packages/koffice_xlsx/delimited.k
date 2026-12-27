// CSV and TSV imports share one parser and one ordered worksheet merge.
namespace xlsx_ops;
import std;
import binary;
import math;
import encoding.xml;
import text.unicode;
import koffice_xml;
import koffice_opc;
import koffice_formula;
import koffice_grapheme;
import .ops;
import .frozen_pane;
import .workbook;
import .sheet_io;
import .sort;
import .cell_formats;

const FORMULA_INVALID: const u8[:] = "use.office.spreadsheet_formula_invalid";
const IMPORT_FAILED: const u8[:] = "use.office.import_failed";
const INVALID_DELIMITED: const u8[:] = "use.office.spreadsheet_import_delimited_invalid";
const IMPORT_COUNT_LIMIT: const u8[:] = "use.office.spreadsheet_import_cell_count_limit";

struct ImportField {
    start: i64,
    end: i64,
    expression: bool = false,
    style: i64 = -1,
    date: bool = false,
    serial: f64 = 0.0,
    numeric: bool = false,
}

root struct ImportTable {
    bytes: u8[>..] = [],
    fields: ImportField[>..] = [],
    ends: i64[>..] = [],
    width: i64 = 0,
    column: i64 = 1,
    date_style: i64 = -1,
    delimited: bool = false,
    text_only: bool = false,
    style_only: bool = false,
    ordered_style: bool = false,
    issue: formula::Syntax = formula::Syntax { .. },
}

fn import_date(value: const u8[:], date1904: bool) -> i64, bool {
    if value.len != 10 || value[4] != '-' || value[7] != '-' { return 0,false; }
    for ch,i in value {
        if i != 4 && i != 7 && (ch < '0' || ch > '9') { return 0,false; }
    }
    let y,oy = parse_int(value[..4]);
    let m,om = parse_int(value[5..7]);
    let d,od = parse_int(value[8..]);
    if !oy || !om || !od || y < 100 || m < 1 || m > 12 || d < 1 || d > formula::days_in_month_cal(y,m) { return 0,false; }
    var serial = xlsx::ymd_to_serial(y,m,d,xlsx::DATE_1900);
    if serial <= 0 { serial++; }
    if date1904 { serial -= 1462; }
    return serial,true;
}

// Import follows the native reader's Unicode whitespace rules. Keep the
// original bytes when a candidate does not parse as a finite number.
fn import_trim(text: const u8[:]) -> const u8[:] {
    let value = trim(text);
    if value.len == 0 || (value[0] < 128 && value[value.len-1] < 128) { return value; }
    var begin = -1;
    var end = 0;
    var pos = 0;
    each_utf8(value) { cp =>
        let next = pos + (if cp < 0x80 { 1 } else if cp < 0x800 { 2 } else if cp < 0x10000 { 3 } else { 4 });
        let space = (cp >= 9 && cp <= 13) || cp == 32 || cp == 0x85 || cp == 0xa0 || cp == 0x1680 ||
            (cp >= 0x2000 && cp <= 0x200a) || cp == 0x2028 || cp == 0x2029 || cp == 0x202f || cp == 0x205f || cp == 0x3000;
        if !space {
            if begin < 0 { begin = pos; }
            end = next;
        }
        pos = next;
    }
    if begin < 0 { return ""; }
    return value[begin..end];
}

// Plain numbers retain their spelling, including leading zeros, precision,
// and exponents. Only decorated numbers need a new decimal representation.
fn import_number(text: const u8[:], normalized: u8[>..]&) -> bool {
    if text.len == 0 { return false; }
    let raw,direct = parse_flt(text);
    if direct && is_finite(raw) && text[0] != '+' { return true; }
    let trimmed = import_trim(text);
    let negate = starts_with(trimmed,"(") && ends_with(trimmed,")");
    let inner = if negate { import_trim(trimmed[1..trimmed.len-1]) } else { trimmed };
    let candidate = if starts_with(inner,"$") { inner[1..] } else { inner };
    var clean: u8[>..] = [];
    if find(candidate,",") >= 0 {
        for b in candidate { if b != ',' { clean.push(b); } }
    }
    let n,ok = parse_flt(if clean.len > 0 { clean[..] } else { candidate });
    if !ok || !is_finite(n) { return false; }
    let value = if negate { -n } else { n };
    if value == 0.0 && (binary::bits_of_f64(value) >> 63) != 0 { normalized.push('-'); }
    formula::native_number(value,normalized);
    return true;
}

// Keep date-only parsing separate because validation operands use that stricter grammar.
fn import_timestamp(text: const u8[:], date1904: bool) -> f64, bool {
    if text.len == 10 {
        let serial,ok = import_date(text,date1904);
        return serial as f64,ok;
    }
    if text.len < 19 || text.len > 24 || (text[10] != ' ' && text[10] != 'T') { return 0.0,false; }
    let end = if ends_with(text,"Z") { text.len-1 } else { text.len };
    if (end != 19 && end != 23) || text[13] != ':' || text[16] != ':' || (end == 23 && text[19] != '.') {
        return 0.0,false;
    }
    let serial,ok = import_date(text[..10],false);
    if !ok { return 0.0,false; }
    for i in 11..end {
        if i != 13 && i != 16 && i != 19 && (text[i] < '0' || text[i] > '9') { return 0.0,false; }
    }
    let h,_ = parse_int(text[11..13]);
    let m,_ = parse_int(text[14..16]);
    let s,_ = parse_int(text[17..19]);
    if h >= 24 || m >= 60 || s >= 60 { return 0.0,false; }
    var value = serial as f64 + (h*3600+m*60+s) / 86400.0;
    if end == 23 {
        let millis,_ = parse_int(text[20..23]);
        value += millis / 86400000.0;
    }
    if date1904 { value -= 1462.0; }
    return value,true;
}

fn parse_import(raw: const u8[:], delim: u8, r: i64, c: i64, date1904: bool, table: ImportTable&) -> const u8[:] {
    table.delimited = true;
    if raw.len > 8388608 { return "use.office.spreadsheet_import_input_too_large"; }
    if !unicode::valid_utf8(raw) { return "use.office.spreadsheet_import_input_invalid"; }
    var i = if raw.len >= 3 && raw[0] == 239 && raw[1] == 187 && raw[2] == 191 { 3 } else { 0 };
    var quoted = false;
    var closed = false;
    var start = 0;
    while i <= raw.len {
        let eof = i == raw.len;
        let ch: u8 = if eof { '\n' } else { raw[i] };
        i++;
        if ch < 32 && ch != '\n' && ch != '\r' && ch != '\t' { return "use.office.spreadsheet_import_cell_invalid"; }
        if quoted {
            if eof { return INVALID_DELIMITED; }
            if ch == '"' {
                if i < raw.len && raw[i] == '"' { table.bytes.push(ch); i++; }
                else { quoted = false; closed = true; }
            } else { table.bytes.push(ch); }
            continue;
        }
        if ch != delim && ch != '\r' && ch != '\n' {
            if closed { return INVALID_DELIMITED; }
            if ch == '"' {
                if table.bytes.len != start { return INVALID_DELIMITED; }
                quoted = true;
            } else { table.bytes.push(ch); }
            continue;
        }
        if eof && !closed && table.bytes.len == start && table.column == 1 { break; }
        if ch == '\r' && i < raw.len && raw[i] == '\n' { i++; }
        if r < 0 || r+table.ends.len >= 1048576 { return "use.office.spreadsheet_import_row_limit"; }
        if c < 0 || c+table.column > 16384 { return "use.office.spreadsheet_import_column_limit"; }
        table.width = max(table.width,table.column);
        if table.width*(table.ends.len+1) > 100000 { return IMPORT_COUNT_LIMIT; }
        let field = table.bytes[start..];
        if grapheme::utf16_len(field) > 32767 { return "use.office.spreadsheet_import_cell_limit"; }
        var forbidden = false;
        each_utf8(field) { cp => if cp == 65534 || cp == 65535 { forbidden = true; } }
        if forbidden { return "use.office.spreadsheet_import_cell_invalid"; }
        let expression = starts_with(field,"=");
        if expression {
            // Import consumes the field marker, then the optional formula-bar prefix.
            start += if starts_with(field,"==") { 2 } else { 1 };
            var syntax = formula::Syntax { .. };
            if !formula::check_syntax(table.bytes[start..],syntax) {
                table.issue = syntax;
                return FORMULA_INVALID;
            }
        }
        var normalized: u8[>..] = [];
        let numeric = !expression && import_number(field,normalized);
        let serial,date = import_timestamp(field,date1904);
        if date { table.date_style = 0; }
        if normalized.len > 0 {
            table.bytes.resize(start,0);
            table.bytes.append(normalized[..]);
        }
        if numeric && table.bytes.len-start > 128 { return "use.office.spreadsheet_number_invalid"; }
        table.fields.push(ImportField { start: start, end: table.bytes.len, expression: expression,
                                       numeric: numeric, date: date, serial: serial });
        start = table.bytes.len;
        if ch == delim { table.column++; }
        else { table.ends.push(table.fields.len); table.column = 1; }
        closed = false;
    }
    return "";
}

// Copy unrelated attributes exactly, including namespace declarations.
fn copy_import_attrs(src: const u8[:], omit: const u8[:], out: u8[>..]&) {
    var parser = xml::parser_new(src);
    let tok = xml::next_token(parser);
    let attrs = src[tok.data_start..tok.data_start+tok.data_len];
    var key: u8[>..] = [];
    var val: u8[>..] = [];
    var before = 0;
    var pos = 0;
    while xml::next_attr(attrs,pos,key,val) {
        if find(omit,str(" ",key[..]," ")[..]) < 0 {
            out.push(' ');
            out.append(trim(attrs[before..pos]));
        }
        before = pos;
    }
}

// A replacement owns only the formula, scalar and inline string payloads.
// Keep extension children, and refuse to split a shared or array formula.
fn retain_import_children(old: const u8[:], p: const u8[:], out: u8[>..]&) -> bool {
    var parser = xml::parser_new(old);
    var depth = 0;
    var keep = -1;
    loop {
        let before = parser.pos;
        let tok = xml::next_token(parser);
        if tok.kind == xml::TOK_ERR { return false; }
        if tok.kind == xml::TOK_EOF { break; }
        if tok.kind == xml::TOK_START_ELEM || tok.kind == xml::TOK_SELF_CLOSE {
            if depth == 1 {
                let name = old[tok.name_start..tok.name_start+tok.name_len];
                let local = xml_dom::local_name(name);
                if name[..name.len-local.len] != p || (local != "f" && local != "v" && local != "is") {
                    keep = xml_dom::find_tag_open(old,before,tok.name_start);
                } else if local == "f" && xml_dom::get_attr(old[tok.data_start..tok.data_start+tok.data_len],"t").len > 0 {
                    return false;
                }
            }
            if tok.kind == xml::TOK_START_ELEM { depth++; }
        } else if tok.kind == xml::TOK_END_ELEM { depth--; }
        if keep >= 0 && depth == 1 {
            out.append(old[keep..parser.pos]);
            keep = -1;
        }
    }
    return true;
}

fn import_cell(table: const ImportTable&, idx: i64, old: const u8[:], ns: const u8[:], row: i64, col: i64, out: u8[>..]&) -> bool {
    let f = table.fields[idx];
    let text = table.bytes[f.start..f.end];
    if table.style_only && old.len > 0 {
        let start = out.len;
        if !style_attr(old,"s",f.style,out) { return false; }
        if table.ordered_style { xlsx_io::ordered_attributes(out,start); }
        return true;
    }
    if text.len == 0 && old.len == 0 && !table.style_only && !table.text_only { return true; }
    let p = if old.len > 0 { xlsx_io::prefix(old) } else { ns };
    format(out,"<",p,"c r=\"");
    make_a1(row,col,out);
    out.push('"');
    if old.len > 0 {
        let style = xlsx_io::attr(old,"s");
        if f.date && style.len > 0 && style[..] != "0" && style[..] != str(table.date_style)[..] { return false; }
        copy_import_attrs(old,if f.date || f.style >= 0 { " r t s " } else { " r t " },out);
    }
    if f.style >= 0 { format(out," s=\"",f.style,"\""); }
    if table.style_only { out.append("/>"); return true; }
    if text.len == 0 && !table.text_only { out.push('>'); }
    else if f.expression {
        format(out,"><",p,"f>");
        xml::escape_text(text,out);
        format(out,"</",p,"f>");
    } else if f.date {
        format(out," s=\"",table.date_style,"\"><",p,"v>");
        formula::native_number(f.serial,out);
        format(out,"</",p,"v>");
    } else {
        let lower = formula::lower_ascii(text);
        var numeric = f.numeric;
        if !table.delimited && !table.text_only {
            let _,ok = formula::parse_f64_strict(text);
            numeric = ok;
        }
        if !table.text_only && (lower[..] == "true" || lower[..] == "false") {
            format(out," t=\"b\"><",p,"v>",if lower[..] == "true" { "1" } else { "0" },"</",p,"v>");
        } else if numeric && !table.text_only {
            let value = trim(text);
            if value.len > 128 { return false; }
            format(out,"><",p,"v>",if value[0] == '+' { value[1..] } else { value },"</",p,"v>");
        } else {
            format(out," t=\"inlineStr\"><",p,"is><",p,"t");
            if trim(text).len != text.len { out.append(" xml:space=\"preserve\""); }
            out.push('>');
            xml::escape_text(text,out);
            format(out,"</",p,"t></",p,"is>");
        }
    }
    if old.len > 0 && !retain_import_children(old,p,out) { return false; }
    format(out,"</",p,"c>");
    return true;
}

fn import_row(table: const ImportTable&, offset: i64, row: i64, col: i64, ns: const u8[:],
              old: const u8[:], out: u8[>..]&) -> bool {
    let begin = if offset == 0 { 0 } else { table.ends[offset-1] };
    let end = table.ends[offset];
    let p = if old.len > 0 { xlsx_io::prefix(old) } else { ns };
    var cells: xml_dom::Span[>..] = [];
    var body: u8[>..] = [];
    var cursor = 0;
    var opening = 0;
    var idx = begin;
    var previous = -1;
    if old.len > 0 {
        if !xml_dom::find_spans_at_depth(old,"c",2,cells) { return false; }
        var parser = xml::parser_new(old);
        let tok = xml::next_token(parser);
        if tok.kind == xml::TOK_SELF_CLOSE { cursor = old.len; }
        else { cursor = parser.pos; opening = cursor; }
    }
    for sp in cells {
        let cell = old[sp.start..sp.end];
        let rr,cc,ok = formula::parse_a1(xlsx_io::attr(cell,"r")[..]);
        if !ok || rr != row || cc <= previous { return false; }
        previous = cc;
        body.append(old[cursor..sp.start]);
        cursor = sp.end;
        while idx < end && col+idx-begin < cc {
            if !import_cell(table,idx,"",p,row,col+idx-begin,body) { return false; }
            idx++;
        }
        if idx < end && col+idx-begin == cc {
            if !import_cell(table,idx,cell,p,row,cc,body) { return false; }
            idx++;
        } else { body.append(cell); }
    }
    while idx < end {
        if !import_cell(table,idx,"",p,row,col+idx-begin,body) { return false; }
        idx++;
    }
    if old.len == 0 {
        if body.len > 0 { format(out,"<",p,"row r=\"",row+1,"\">",body[..],"</",p,"row>"); }
    } else if cursor == old.len {
        if body.len == 0 { out.append(old); }
        else { format(out,old[..old.len-2],">",body[..],"</",p,"row>"); }
    } else {
        out.append(old[..opening]);
        out.append(body[..]);
        out.append(old[cursor..]);
    }
    return true;
}

fn merge_import(src: const u8[:], table: const ImportTable&, r: i64, c: i64, out: u8[>..]&) -> bool {
    var data: xml_dom::Span[>..] = [];
    var rows: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"sheetData",2,data) || data.len != 1 ||
       !xml_dom::find_spans_at_depth(src,"row",3,rows) { return false; }
    let sd = data[0];
    let ns = xlsx_io::prefix(src[sd.start..sd.end]);
    var n = 0;
    var prev = -1;
    var cursor = sd.inner_start;
    var body: u8[>..] = [];
    for sp in rows {
        if sp.start < cursor || sp.end > sd.inner_end { return false; }
        let old = src[sp.start..sp.end];
        let id,ok = parse_int(xlsx_io::attr(old,"r")[..]);
        if !ok || id < 1 || id > 1048576 || id-1 <= prev { return false; }
        prev = id-1;
        body.append(src[cursor..sp.start]);
        cursor = sp.end;
        while n < table.ends.len && r+n < prev {
            if !import_row(table,n,r+n,c,ns,"",body) { return false; }
            n++;
        }
        if n < table.ends.len && r+n == prev {
            if !import_row(table,n,prev,c,ns,old,body) { return false; }
            n++;
        } else { body.append(old); }
    }
    while n < table.ends.len {
        if !import_row(table,n,r+n,c,ns,"",body) { return false; }
        n++;
    }
    if sd.inner_start == sd.end { xlsx_io::insert_child(src,sd,sd.inner_start,body[..],out); }
    else { out.append(src[..sd.inner_start]); out.append(body[..]); out.append(src[cursor..]); }
    return true;
}

fn date_styles(src: const u8[:], table: ImportTable&, out: u8[>..]&) -> bool {
    var formats: xml_dom::Span[>..] = [];
    var groups: xml_dom::Span[>..] = [];
    var items: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"numFmts",2,formats) || formats.len > 1 ||
       !xml_dom::find_spans_at_depth(src,"cellXfs",2,groups) || groups.len != 1 { return false; }
    let xf = groups[0];
    let p = xlsx_io::prefix(src[xf.start..xf.end]);
    var next_id = 164;
    var id = -1;
    var pos = 0;
    if formats.len == 1 {
        let fm = formats[0];
        if fm.end > xf.start || fm.inner_start == fm.end { return false; }
        let list = src[fm.start..fm.end];
        if !xml_dom::find_spans_at_depth(list,"numFmt",2,items) { return false; }
        for span in items {
            let item = list[span.start..span.end];
            let n,ok = parse_int(xlsx_io::attr(item,"numFmtId")[..]);
            if !ok || n < 0 || n >= 65535 { return false; }
            next_id = max(next_id,n+1);
            if xlsx_io::attr(item,"formatCode")[..] == "yyyy-mm-dd" { id = n; }
        }
        if id < 0 {
            id = next_id;
            let ns = xlsx_io::prefix(list);
            out.append(src[..fm.start]);
            if !replace_reference(src[fm.start..fm.inner_start],"count",str(items.len+1)[..],out) { return false; }
            out.append(src[fm.inner_start..fm.inner_end]);
            format(out,"<",ns,"numFmt numFmtId=\"",id,"\" formatCode=\"yyyy-mm-dd\"/>");
            pos = fm.inner_end;
        }
    } else {
        if !xml_dom::find_spans_at_depth(src,"fonts",2,items) || items.len != 1 || items[0].start >= xf.start { return false; }
        id = next_id;
        pos = items[0].start;
        let ns = xlsx_io::prefix(src[pos..items[0].end]);
        format(out,src[..pos],"<",ns,"numFmts count=\"1\"><",ns,"numFmt numFmtId=\"",id,"\" formatCode=\"yyyy-mm-dd\"/></",ns,"numFmts>");
    }
    let list = src[xf.start..xf.end];
    if !xml_dom::find_spans_at_depth(list,"xf",2,items) || items.len == 0 || items.len >= 65535 { return false; }
    for span,i in items {
        let item = list[span.start..span.end];
        if xlsx_io::attr(item,"numFmtId")[..] == str(id)[..] &&
           xlsx_io::attr(item,"fontId")[..] == "0" && xlsx_io::attr(item,"fillId")[..] == "0" &&
           xlsx_io::attr(item,"borderId")[..] == "0" && span.inner_start == span.end {
            table.date_style = i;
            out.append(src[pos..]);
            return true;
        }
    }
    table.date_style = items.len;
    out.append(src[pos..xf.start]);
    if !replace_reference(src[xf.start..xf.inner_start],"count",str(items.len+1)[..],out) { return false; }
    out.append(src[xf.inner_start..xf.inner_end]);
    format(out,"<",p,"xf applyNumberFormat=\"1\" borderId=\"0\" fillId=\"0\" fontId=\"0\" numFmtId=\"",id,"\" xfId=\"0\"/>",src[xf.inner_end..]);
    return true;
}

fn import_header(original: const u8[:], r: i64, c: i64, area: const u8[:], out: u8[>..]&) -> bool {
    var top: u8[>..] = [];
    make_a1(r+1,c,top);
    var updated: u8[>..] = [];
    if edit_frozen_view(original,r+1,0,top[..],false,updated).len > 0 { return false; }
    let src = updated[..];
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"sheetData",2,spans) || spans.len != 1 { return false; }
    let sd = spans[0];
    let ns = xlsx_io::prefix(src[sd.start..sd.end]);
    if !xml_dom::find_spans_at_depth(src,"autoFilter",2,spans) || spans.len > 1 { return false; }
    if spans.len == 0 {
        format(out,src[..sd.end],"<",ns,"autoFilter ref=\"",area,"\"/>",src[sd.end..]);
    } else {
        let old = spans[0];
        if old.start < sd.end || old.inner_end > old.inner_start { return false; }
        out.append(src[..old.start]);
        if !replace_reference(src[old.start..old.end],"ref",area,out) { return false; }
        out.append(src[old.end..]);
    }
    return true;
}

fn mark_import_recalc(src: const u8[:], out: u8[>..]&) -> bool {
    return set_calculation_flags(src,out,false);
}

fn replay_v1_flags(book: opc::Book&) -> bool {
    let src = opc::read(book,"xl/workbook.xml");
    let flags = ooxml::view_first(src,"calcPr",2);
    if xlsx_io::attr(flags,"calcMode").len == 0 { return true; }
    var out: u8[>..] = [];
    return set_calculation_flags(src,out,false,true) && opc::set_part(book,"xl/workbook.xml",out[..]);
}

fn set_calculation_flags(src: const u8[:], out: u8[>..]&, completed: bool, replay_v1: bool = false) -> bool {
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"calcPr",2,spans) || spans.len > 1 { return false; }
    if spans.len == 1 {
        let sp = spans[0];
        let old = src[sp.start..sp.end];
        if sp.inner_end > sp.inner_start { return false; }
        format(out,src[..sp.start],"<",xlsx_io::prefix(old),"calcPr");
        if completed { out.append(" calcCompleted=\"1\""); }
        copy_import_attrs(old,if completed { " calcMode calcCompleted fullCalcOnLoad forceFullCalc " }
                              else { " calcMode fullCalcOnLoad forceFullCalc " },out);
        out.append(if completed { " calcMode=\"auto\" forceFullCalc=\"0\" fullCalcOnLoad=\"0\"/>" }
                   else if replay_v1 { " calcMode=\"auto\" fullCalcOnLoad=\"1\" forceFullCalc=\"1\"/>" }
                   else { " calcMode=\"auto\" forceFullCalc=\"1\" fullCalcOnLoad=\"1\"/>" });
        out.append(src[sp.end..]);
    } else {
        if !xml_dom::find_spans_at_depth(src,"sheets",2,spans) || spans.len != 1 { return false; }
        let ns = xlsx_io::prefix(src[spans[0].start..spans[0].end]);
        var pos = spans[0].end;
        let after: const u8[:][3] = ["functionGroups","externalReferences","definedNames"];
        for tag in after {
            if !xml_dom::find_spans_at_depth(src,tag,2,spans) { return false; }
            if spans.len > 0 { pos = max(pos,spans[0].end); }
        }
        let flags = if completed { " calcCompleted=\"1\" fullCalcOnLoad=\"0\" forceFullCalc=\"0\"/>" }
                    else { " fullCalcOnLoad=\"1\" forceFullCalc=\"1\"/>" };
        format(out,src[..pos],"<",ns,"calcPr calcId=\"0\" calcMode=\"auto\"",flags,src[pos..]);
    }
    return true;
}

fn workbook_date_system(book: const opc::Book&, date1904: bool&) -> bool {
    let wb = opc::read(book,"xl/workbook.xml");
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(wb,"workbookPr",2,spans) || spans.len > 1 { return false; }
    date1904 = false;
    if spans.len == 1 {
        let flag = xlsx_io::attr(wb[spans[0].start..spans[0].end],"date1904");
        date1904 = flag[..] == "true" || flag[..] == "1";
    }
    return true;
}

fn import_table(book: opc::Book&, sheet: const u8[:], raw: const u8[:], tsv: bool, r: i64, c: i64,
                header: bool, table: ImportTable&, area: u8[>..]&) -> const u8[:] {
    var part: u8[>..] = [];
    if opc::detect_kind(book) != opc::KIND_SPREADSHEET { return "use.office.mutation_type_unsupported"; }
    if sheet.len == 0 || sheet == "/" || find_sheet_part(book,sheet,part) < 0 { return "use.office.node_not_found"; }
    var date1904 = false;
    if !workbook_date_system(book,date1904) { return IMPORT_FAILED; }
    let error = parse_import(raw,if tsv { '\t' } else { ',' },r,c,date1904,table);
    if error.len > 0 || table.ends.len == 0 { return error; }
    return write_table(book,part[..],r,c,header,table,area);
}

fn write_formula(book: opc::Book&, sheet: const u8[:], address: const u8[:], raw: const u8[:],
                 issue: formula::Syntax&) -> const u8[:] {
    let r,c,ok = formula::parse_a1(address);
    if !ok { return "use.office.spreadsheet_cell_reference_invalid"; }
    var part: u8[>..] = [];
    if sheet.len == 0 || sheet == "/" || find_sheet_part(book,sheet,part) < 0 { return "use.office.node_not_found"; }
    let src = if starts_with(raw,"=") { raw[1..] } else { raw };
    if !formula::check_syntax(src,issue) { return FORMULA_INVALID; }
    var table = ImportTable { .. };
    table.bytes.append(src);
    table.fields.push(ImportField { start: 0, end: src.len, expression: true, .. });
    table.ends.push(1);
    table.width = 1;
    var area: u8[>..] = [];
    return write_table(book,part[..],r,c,false,table,area);
}

fn set_cell_formula(book: opc::Book&, sheet_sel: const u8[:], a1: const u8[:], expr: const u8[:]) -> bool {
    var issue = formula::Syntax { .. };
    return write_formula(book,sheet_sel,a1,expr,issue).len == 0;
}

fn write_table(book: opc::Book&, part: const u8[:], r: i64, c: i64, header: bool,
               table: ImportTable&, area: u8[>..]&) -> const u8[:] {
    let wb = opc::read(book,"xl/workbook.xml");
    var spans: xml_dom::Span[>..] = [];
    if header && r >= 1048575 { return "use.office.spreadsheet_import_row_limit"; }
    if opc::index(book,"xl/calcChain.xml") >= 0 { return IMPORT_FAILED; }
    make_a1(r,c,area);
    if table.ends.len > 1 || table.width > 1 {
        area.push(':');
        make_a1(r+table.ends.len-1,c+table.width-1,area);
    }
    var styles: u8[>..] = [];
    var rels: u8[>..] = [];
    var types: u8[>..] = [];
    if table.date_style >= 0 {
        if opc::index(book,"xl/styles.xml") < 0 {
            if !add_style_links(book,rels,types) || !date_styles(markup::default_xlsx_styles(native_template::matches(book))[..],table,styles) { return IMPORT_FAILED; }
        } else if !date_styles(opc::read(book,"xl/styles.xml"),table,styles) { return IMPORT_FAILED; }
    }
    var workbook: u8[>..] = [];
    if !mark_import_recalc(wb,workbook) { return IMPORT_FAILED; }
    var merged: u8[>..] = [];
    if !merge_import(opc::read(book,part[..]),table,r,c,merged) { return IMPORT_FAILED; }
    var updated: u8[>..] = [];
    if header && !import_header(merged[..],r,c,area[..],updated) { return IMPORT_FAILED; }
    let src = if header { updated[..] } else { merged[..] };
    if !xml_dom::find_spans_at_depth(src,"c",4,spans) { return IMPORT_FAILED; }
    var bounds = SortPlan { .. };
    if !sort_bounds(src,spans[..],bounds) || !xml_dom::find_spans_at_depth(src,"dimension",2,spans) || spans.len > 1 { return IMPORT_FAILED; }
    var final_sheet: u8[>..] = [];
    let ref = sort_ref(bounds);
    if spans.len == 1 {
        let dim = spans[0];
        final_sheet.append(src[..dim.start]);
        if !replace_reference(src[dim.start..dim.end],"ref",ref[..],final_sheet) { return IMPORT_FAILED; }
        final_sheet.append(src[dim.end..]);
    } else {
        if !xml_dom::find_spans_at_depth(src,"worksheet",1,spans) || spans.len != 1 { return IMPORT_FAILED; }
        let ns = xlsx_io::prefix(src[spans[0].start..spans[0].end]);
        var pos = spans[0].inner_start;
        if !xml_dom::find_spans_at_depth(src,"sheetPr",2,spans) || spans.len > 1 { return IMPORT_FAILED; }
        if spans.len == 1 { pos = spans[0].end; }
        format(final_sheet,src[..pos],"<",ns,"dimension ref=\"",ref[..],"\"/>",src[pos..]);
    }
    if !xml_dom::validate(final_sheet[..]) || !xml_dom::validate(workbook[..]) ||
       (styles.len > 0 && !xml_dom::validate(styles[..])) ||
       (rels.len > 0 && (!xml_dom::validate(rels[..]) || !xml_dom::validate(types[..]) || book.parts.len+1 > opc::MAX_PARTS)) ||
       book.buffer.len+final_sheet.len+styles.len+workbook.len+rels.len+types.len > opc::MAX_INFLATED { return IMPORT_FAILED; }
    if !opc::set_part(book,part[..],final_sheet[..]) || !opc::set_part(book,"xl/workbook.xml",workbook[..]) ||
       (rels.len > 0 && (!opc::set_part(book,"xl/_rels/workbook.xml.rels",rels[..]) ||
                         !opc::set_part(book,"[Content_Types].xml",types[..]))) ||
       (styles.len > 0 && !opc::set_part(book,"xl/styles.xml",styles[..])) { return IMPORT_FAILED; }
    return "";
}

fn import_delimited(book: opc::Book&, sheet_sel: const u8[:], raw: const u8[:], is_tsv: bool, start_row0: i64, start_col0: i64) -> i64, bool {
    var table = ImportTable { .. };
    var area: u8[>..] = [];
    let error = import_table(book,sheet_sel,raw,is_tsv,start_row0,start_col0,false,table,area);
    if error.len > 0 { return 0,false; }
    return table.ends.len,true;
}
