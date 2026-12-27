// The planner emits children in dependency order. Merge them in coordinate
// order instead of reparsing and copying the whole sheet for every child.
namespace xlsx_ops;
import std;
import encoding.xml;
import koffice_xml;
import koffice_formula;
import .sheet_io;
import .delimited;

fn replace_spill_value(old: const u8[:], value: const formula::Value&, out: u8[>..]&) -> bool {
    var parser = xml::parser_new(old);
    let token = xml::next_token(parser);
    let p = xlsx_io::prefix(old);
    format(out,"<",p,"c");
    copy_import_attrs(old," t ",out);
    if value.kind == formula::VAL_TEXT { out.append(" t=\"str\""); }
    if value.kind == formula::VAL_BOOL { out.append(" t=\"b\""); }
    if value.kind == formula::VAL_ERROR { out.append(" t=\"e\""); }
    out.push('>');
    var payload: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(old,"v",2,payload) { return false; }
    let cached = payload.len > 0;
    if payload.len == 0 && !xml_dom::find_spans_at_depth(old,"is",2,payload) { return false; }
    var cursor = parser.pos;
    if payload.len > 0 {
        out.append(old[cursor..payload[0].start]);
        cursor = payload[0].end;
    }
    format(out,"<",p,"v");
    if cached { copy_import_attrs(old[payload[0].start..payload[0].end],"",out); }
    out.push('>');
    xlsx_io::write_cached_value(value,true,out);
    format(out,"</",p,"v>");
    if token.kind != xml::TOK_SELF_CLOSE {
        let end = rfind(old,"</");
        if end < cursor { return false; }
        out.append(old[cursor..end]);
    }
    format(out,"</",p,"c>");
    return true;
}

fn spill_row(wb: const formula::Workbook&, indices: const i64[:], old: const u8[:], ns: const u8[:], out: u8[>..]&) -> bool {
    let row = wb.cells[indices[0]].row;
    let p = if old.len == 0 { ns } else { xlsx_io::prefix(old) };
    var cells: xml_dom::Span[>..] = [];
    var cursor = 0;
    if old.len == 0 {
        format(out,"<",p,"row r=\"",row+1,"\">");
    } else {
        var parser = xml::parser_new(old);
        let t = xml::next_token(parser);
        if t.kind == xml::TOK_SELF_CLOSE { format(out,old[..old.len-2],">"); }
        else {
            if !xml_dom::find_spans_at_depth(old,"c",2,cells) { return false; }
            cursor = parser.pos;
            out.append(old[..cursor]);
        }
    }
    var i = 0;
    for cell in cells {
        if i == indices.len { break; }
        let raw = old[cell.start..cell.end];
        let _,col,ok = formula::parse_a1(xlsx_io::attr(raw,"r")[..]);
        if !ok { return false; }
        while i < indices.len && wb.cells[indices[i]].col < col {
            if !xlsx_io::make_cell("",p,wb,indices[i],false,out) { return false; }
            i++;
        }
        out.append(old[cursor..cell.start]);
        if i < indices.len && wb.cells[indices[i]].col == col {
            if !replace_spill_value(raw,wb.cells[indices[i]].cached,out) { return false; }
            i++;
        } else { out.append(raw); }
        cursor = cell.end;
    }
    while i < indices.len {
        if !xlsx_io::make_cell("",p,wb,indices[i],false,out) { return false; }
        i++;
    }
    if cursor == 0 { format(out,"</",p,"row>"); }
    else { out.append(old[cursor..]); }
    return true;
}

// valid_cache_grid has verified row and cell ordering and ownership.
fn merge_spill_rows(src: const u8[:], wb: const formula::Workbook&, indices: const i64[:], out: u8[>..]&) -> bool {
    var data: xml_dom::Span[>..] = [];
    var rows: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"sheetData",2,data) || data.len != 1 ||
       !xml_dom::find_spans_at_depth(src,"row",3,rows) { return false; }
    let sd = data[0];
    let ns = xlsx_io::prefix(src[sd.start..sd.end]);
    var cursor = 0;
    var i = 0;
    for k in rows.len+1 {
        if i == indices.len { break; }
        let at = if k == rows.len { sd.inner_end } else { rows[k].start };
        var row = formula::MAX_ROWS;
        if k < rows.len {
            let n,ok = parse_int(xlsx_io::attr(src[at..rows[k].end],"r")[..]);
            if !ok { return false; }
            row = n-1;
        }
        while i < indices.len && wb.cells[indices[i]].row <= row {
            let target = wb.cells[indices[i]].row;
            let start = i;
            while i < indices.len && wb.cells[indices[i]].row == target { i++; }
            out.append(src[cursor..at]);
            cursor = if target == row { rows[k].end } else { at };
            if !spill_row(wb,indices[start..i],src[at..cursor],ns,out) { return false; }
        }
    }
    out.append(src[cursor..]);
    return i == indices.len;
}
