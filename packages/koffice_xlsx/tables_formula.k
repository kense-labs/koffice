// Structured references also appear outside cells, including defined names,
// validation and formatting formulas, chart series and other ListObjects.
namespace xlsx_ops;
import std;
import encoding.xml;
import koffice_docx;
import koffice_formula;
import koffice_opc;
import koffice_xml;
import .tables_refs;
import .delimited;

const TABLE_BOOK_PART: i64 = 1;
const TABLE_SHEET_PART: i64 = 2;
const TABLE_CHART_PART: i64 = 3;
const TABLE_LIST_PART: i64 = 4;

fn table_formula_carrier(local: const u8[:], kind: i64) -> bool {
    if kind == TABLE_BOOK_PART { return local == "definedName"; }
    return local == "f" || local == "formula" || local == "formula1" || local == "formula2" ||
           local == "calculatedColumnFormula" || local == "totalsRowFormula";
}

fn table_formula_scope(src: const u8[:], stack: const xml_dom::Nest&, local: const u8[:], kind: i64, owner: bool,
                       area: ooxml::CellRect, sheet_id: i64) -> i64 {
    if kind == TABLE_CHART_PART { return TABLE_UNCERTAIN; }
    if kind == TABLE_BOOK_PART {
        let t = stack.names[stack.names.len-1];
        let scope = xml_dom::get_attr(src[t.data_start..t.data_start+t.data_len],"localSheetId");
        if scope.len == 0 { return TABLE_UNCERTAIN; }
        let n,ok = parse_int(scope[..]);
        return if ok && n == sheet_id { TABLE_UNCERTAIN } else { TABLE_OUTSIDE };
    }
    if !owner { return TABLE_OUTSIDE; }
    if kind == TABLE_LIST_PART { return TABLE_LOCAL; }
    if local != "f" || stack.names.len < 2 { return TABLE_UNCERTAIN; }
    let parent = stack.names[stack.names.len-2];
    if xml_dom::local_name(src[parent.name_start..parent.name_start+parent.name_len]) != "c" { return TABLE_UNCERTAIN; }
    let ref = xml_dom::get_attr(src[parent.data_start..parent.data_start+parent.data_len],"r");
    let row,col,ok = formula::parse_a1(ref[..]);
    if !ok { return -2; }
    return if ooxml::contains_cell(area,row,col) { TABLE_LOCAL } else { TABLE_OUTSIDE };
}

fn rewrite_table_part(book: opc::Book&, key: const u8[:], kind: i64, edit: const TableEdit&, area: ooxml::CellRect,
                      table: const ooxml::Table&, plan: TableRefPlan&) -> const u8[:] {
    let owner = key == edit.part[..] || key == edit.table_part[..];
    let src = opc::read(book,key);
    if !contains(src,'[') && find(src,"&#") < 0 { return ""; }
    var parser = xml::parser_new(src);
    var stack = xml_dom::Nest { .. };
    var output: u8[>..] = [];
    var last = 0;
    loop {
        let t = xml::next_token(parser);
        if !xml_dom::step_nest(stack,src,t) { return FORMULA_INVALID; }
        if t.kind == xml::TOK_EOF { break; }
        if t.kind != xml::TOK_START_ELEM { continue; }
        let local = xml_dom::local_name(src[t.name_start..t.name_start+t.name_len]);
        if !table_formula_carrier(local,kind) { continue; }
        let start = parser.pos;
        let close = find(src[start..],"<");
        if close < 0 || !starts_with(src[start+close..],"</") { return FORMULA_INVALID; }
        let raw = src[start..start+close];
        if !contains(raw,'[') && find(raw,"&#") < 0 { continue; }
        var decoded: u8[>..] = [];
        if !xml::unescape(raw,decoded) { return FORMULA_INVALID; }
        let scope = table_formula_scope(src,stack,local,kind,owner,area,edit.sheet_id);
        if scope < TABLE_UNCERTAIN { return FORMULA_INVALID; }
        var result: u8[>..] = [];
        let issue = table_formula(decoded[..],edit.sheet[..],scope,table,plan,result);
        if issue.len > 0 { return issue; }
        if result[..] == decoded[..] { continue; }
        output.append(src[last..start]);
        xml::escape_text(result[..],output);
        last = start+close;
    }
    if last > 0 {
        output.append(src[last..]);
        if !opc::set_part(book,key,output[..]) { return TABLE_INVALID; }
    }
    return "";
}

// After a resize, formulas elsewhere may depend on a changed result indirectly.
// Keep input values and remove only cached formula results and chart series.
fn clear_table_caches(book: opc::Book&, key: const u8[:], chart: bool) -> bool {
    let src = opc::read(book,key);
    var parser = xml::parser_new(src);
    var stack = xml_dom::Nest { .. };
    var out: u8[>..] = [];
    var last = 0;
    var cell_depth = 0;
    var formula_cell = false;
    var cached = xml_dom::Span { .. };
    var skip = 0;
    loop {
        let before = parser.pos;
        let t = xml::next_token(parser);
        if !xml_dom::step_nest(stack,src,t) { return false; }
        if t.kind == xml::TOK_EOF { break; }
        let depth = stack.names.len;
        if skip > 0 {
            if depth < skip {
                if chart { last = parser.pos; }
                else { cached.end = parser.pos; }
                skip = 0;
            }
            continue;
        }
        if t.kind == xml::TOK_END_ELEM && cell_depth > 0 && depth < cell_depth {
            if formula_cell && cached.end > 0 {
                out.append(src[last..cached.start]);
                last = cached.end;
            }
            cell_depth = 0;
            continue;
        }
        if t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE { continue; }
        let name = xml_dom::local_name(src[t.name_start..t.name_start+t.name_len]);
        let self_closed = t.kind == xml::TOK_SELF_CLOSE;
        if chart {
            if name != "numCache" && name != "strCache" && name != "multiLvlStrCache" { continue; }
            out.append(src[last..xml_dom::find_tag_open(src,before,t.name_start)]);
            if self_closed { last = parser.pos; } else { skip = depth; }
        } else if name == "c" && !self_closed {
            cell_depth = depth;
            cached = xml_dom::Span { .. };
            formula_cell = false;
        } else if cell_depth > 0 && depth == cell_depth+(if self_closed { 0 } else { 1 }) {
            if name == "f" { formula_cell = true; }
            if name == "v" {
                cached.start = xml_dom::find_tag_open(src,before,t.name_start);
                if self_closed { cached.end = parser.pos; } else { skip = depth; }
            }
        }
    }
    if last == 0 { return true; }
    out.append(src[last..]);
    return opc::set_part(book,key,out[..]);
}

fn rewrite_table_refs(book: opc::Book&, sheets: const ooxml::SheetList&, edit: const TableEdit&,
                      old: const ooxml::Table&, table: const ooxml::Table&, remove: bool) -> const u8[:] {
    var plan = TableRefPlan { remove: remove, .. };
    if !prepare_table_refs(old,table,plan) { return ""; }
    let issue = rewrite_table_part(book,"xl/workbook.xml",TABLE_BOOK_PART,edit,old.rect,table,plan);
    if issue.len > 0 { return issue; }
    for i in sheets.items.len {
        let key = ooxml::sheet_part(sheets,i);
        let error = rewrite_table_part(book,key,TABLE_SHEET_PART,edit,old.rect,table,plan);
        if error.len > 0 { return error; }
    }
    var charts: i64[>..] = [];
    for i in book.parts.len {
        if book.parts[i].deleted { continue; }
        let path = opc::name(book,i);
        if !ends_with(path,".xml") { continue; }
        let chart = starts_with(path,"xl/charts/");
        if !chart && !starts_with(path,"xl/tables/") { continue; }
        if chart { charts.push(i); }
        let kind = if chart { TABLE_CHART_PART } else { TABLE_LIST_PART };
        let key = str(path);
        let error = rewrite_table_part(book,key[..],kind,edit,old.rect,table,plan);
        if error.len > 0 { return error; }
    }
    if plan.geometry && plan.matched {
        for i in sheets.items.len {
            if !clear_table_caches(book,ooxml::sheet_part(sheets,i),false) { return TABLE_INVALID; }
        }
        for i in charts {
            let key = str(opc::name(book,i));
            if !clear_table_caches(book,key[..],true) { return TABLE_INVALID; }
        }
    }
    return "";
}
