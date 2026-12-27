namespace xlsx_ops;
import std;
import encoding.xml;
import koffice_xml;
import koffice_opc;
import koffice_formula;
import koffice_docx;
import koffice_policy;
import .ops;
import .sheet_io;
import .sort_scope;
import .shared_strings;

type SortKey = ooxml::SortKey;
type SortPlan = ooxml::SortPlan;

fn parse_sort_range(s: const u8[:], plan: SortPlan&) -> bool {
    return ooxml::parse_sort_range(s,plan);
}

fn sort_ref(plan: const SortPlan&, col: i64 = -1) -> u8[>..] {
    var out: u8[>..] = [];
    let start = plan.top + (if col >= 0 && plan.header { 1 } else { 0 });
    make_a1(start, if col >= 0 { col } else { plan.left }, out);
    if start == plan.bottom && (col >= 0 || plan.left == plan.right) { return out; }
    out.push(':');
    make_a1(plan.bottom, if col >= 0 { col } else { plan.right }, out);
    return out;
}

fn sort_rank(v: const formula::Value&) -> i64 {
    if v.kind == formula::VAL_NUMBER || v.kind == formula::VAL_BOOL { return 0; }
    if v.text.len > 0 { return 1; }
    return 2;
}

fn row_less(calc: const formula::Workbook&, plan: const SortPlan&, a: i64, b: i64) -> bool {
    for key in plan.keys {
        let ai = formula::find_cell(calc,0,a,key.col);
        let bi = formula::find_cell(calc,0,b,key.col);
        let ar = if ai < 0 { 2 } else { sort_rank(calc.cells[ai].cached) };
        let br = if bi < 0 { 2 } else { sort_rank(calc.cells[bi].cached) };
        if ar != br { return ar < br; }
        if ar == 2 { continue; }
        let x = calc.cells[ai].cached;
        let y = calc.cells[bi].cached;
        if ar == 0 {
            let n = if x.flag { 1.0 } else { x.num };
            let m = if y.flag { 1.0 } else { y.num };
            if n != m { return (n < m) == key.asc; }
        } else {
            let cmp = compare(x.text[..],y.text[..]);
            if cmp != 0 { return (cmp < 0) == key.asc; }
        }
    }
    return false;
}

struct SortRow {
    start: i64 = 0,
    end: i64 = 0,
    first: i64 = 0,
    last: i64 = 0,
    begin_cell: i64 = 0,
    end_cell: i64 = 0,
}

struct SortCell {
    start: i64,
    end: i64,
    col: i64,
}

// Only the reference attribute changes. Keep styles and rich string runs intact.
fn replace_reference(cell: const u8[:], field: const u8[:], address: const u8[:], out: u8[>..]&) -> bool {
    var parser = xml::parser_new(cell);
    let tok = xml::next_token(parser);
    let attrs = cell[tok.data_start..tok.data_start+tok.data_len];
    var pos = 0;
    var key: u8[>..] = [];
    var value: u8[>..] = [];
    while xml::next_attr(attrs,pos,key,value) {
        if key[..] != field { continue; }
        let end = tok.data_start + pos - 1;
        var begin = end;
        while begin > tok.data_start && cell[begin-1] != cell[end] { begin--; }
        if begin <= tok.data_start { return false; }
        out.append(cell[..begin]);
        out.append(address);
        out.append(cell[end..]);
        return true;
    }
    return false;
}

fn permute_rows(src: const u8[:], data: xml_dom::Span, calc: const formula::Workbook&, plan: const SortPlan&, out: u8[>..]&) -> bool {
    let first = plan.top + (if plan.header { 1 } else { 0 });
    var order: i64[>..] = [];
    var slots: SortRow[>..] = [];
    for i in (plan.bottom-first+1) {
        order.push(first+i);
        slots.push(SortRow { .. });
    }
    stable_sort(order[..]) { a,b => row_less(calc,plan,a,b) }
    var rows: xml_dom::Span[>..] = [];
    var cells: xml_dom::Span[>..] = [];
    var selected: SortCell[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"row",3,rows) { return false; }
    var prev = -1;
    var from = data.inner_start;
    var until = data.inner_end;
    for span in rows {
        if span.start < data.inner_start || span.end > data.inner_end { return false; }
        let row = src[span.start..span.end];
        let num,ok = parse_int(xlsx_io::attr(row,"r")[..]);
        if !ok || num <= prev+1 || num > 1048576 { return false; }
        prev = num-1;
        if prev < first { from = span.end; continue; }
        if prev > plan.bottom { until = span.start; break; }
        if span.inner_start == span.end || !xml_dom::find_spans_at_depth(row,"c",2,cells) { return false; }
        var slot = SortRow { start: span.start, end: span.end, first: span.inner_start, last: span.inner_start,
            begin_cell: selected.len, end_cell: selected.len };
        var last_col = -1;
        var cursor = span.inner_start;
        for sp in cells {
            let start = span.start+sp.start;
            let end = span.start+sp.end;
            if trim(src[cursor..start]).len > 0 { return false; }
            cursor = end;
            let addr = xlsx_io::attr(src[start..end],"r");
            let r,c,valid = formula::parse_a1(addr[..]);
            if !valid || r != prev || c <= last_col { return false; }
            last_col = c;
            if c < plan.left { slot.first = end; slot.last = end; }
            else if c <= plan.right {
                selected.push(SortCell { start: start, end: end, col: c });
                slot.end_cell++; slot.last = end;
            }
        }
        slots[prev-first] = slot;
    }
    let ns = xlsx_io::prefix(src[data.start..data.end]);
    out.append(src[..from]);
    var address: u8[>..] = [];
    for source,i in order {
        let dst = slots[i];
        let origin = slots[source-first];
        if dst.end > 0 {
            if trim(src[from..dst.start]).len > 0 { return false; }
            out.append(src[from..dst.first]);
            from = dst.end;
        } else {
            if origin.begin_cell == origin.end_cell { continue; }
            format(out,"<",ns,"row r=\"",first+i+1,"\">");
        }
        for cell in selected[origin.begin_cell..origin.end_cell] {
            address.clear();
            make_a1(first+i,cell.col,address);
            if !replace_reference(src[cell.start..cell.end],"r",address[..],out) { return false; }
        }
        if dst.end > 0 { out.append(src[dst.last..dst.end]); }
        else { format(out,"</",ns,"row>"); }
    }
    if trim(src[from..until]).len > 0 { return false; }
    out.append(src[from..data.end]);
    return true;
}

fn sort_state_node(book: opc::Book&, sheet: const u8[:], plan: SortPlan&, remove: bool) -> bool {
    var part: u8[>..] = [];
    if sheet.len < 2 || find_sheet_part(book,sheet,part) < 0 { return false; }
    let src = opc::read(book,part[..]);
    var states: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"sortState",2,states) || states.len != 1 { return false; }
    let sp = states[0];
    if !ooxml::read_sort_state(src[sp.start..sp.end],plan) { return false; }
    if !remove { return true; }
    var out: u8[>..] = [];
    xml_dom::replace_span(src,sp,"",out);
    return opc::set_part(book,part[..],out[..]);
}

const SORT_INVALID: const u8[:] = "use.office.spreadsheet_sort_invalid";
const SORT_UNKNOWN: const u8[:] = "use.office.spreadsheet_sort_unknown_content";

fn sort_bounds(src: const u8[:], cells: const xml_dom::Span[:], plan: SortPlan&) -> bool {
    if cells.len == 0 {
        plan.top = 0; plan.bottom = 0; plan.left = 0; plan.right = 0;
    }
    for sp in cells {
        let addr = xlsx_io::attr(src[sp.start..sp.end],"r");
        let r,c,ok = formula::parse_a1(addr[..]);
        if !ok { return false; }
        plan.top = min(plan.top,r); plan.left = min(plan.left,c);
        plan.bottom = max(plan.bottom,r); plan.right = max(plan.right,c);
    }
    return true;
}

fn sort_range(book: opc::Book&, sheet: const u8[:], plan: SortPlan&) -> const u8[:] {
    var part: u8[>..] = [];
    if plan.keys.len == 0 { return SORT_INVALID; }
    if sheet.len == 0 || sheet == "/" || find_sheet_part(book,sheet,part) < 0 { return "use.office.path_not_found"; }
    var spans: xml_dom::Span[>..] = [];
    let src = opc::read(book,part[..]);
    var parser = xml::parser_new(src);
    loop {
        let tok = xml::next_token(parser);
        if tok.kind == xml::TOK_ERR { return SORT_INVALID; }
        if tok.kind == xml::TOK_EOF { break; }
        if tok.kind != xml::TOK_START_ELEM && tok.kind != xml::TOK_SELF_CLOSE { continue; }
        let tag = xml_dom::local_name(src[tok.name_start..tok.name_start+tok.name_len]);
        if tag == "drawing" || tag == "legacyDrawing" || tag == "hyperlinks" || tag == "conditionalFormatting" ||
           tag == "dataValidations" || tag == "sheetProtection" || tag == "extLst" { return SORT_UNKNOWN; }
    }
    if !xml_dom::find_spans_at_depth(src,"sheetData",2,spans) || spans.len != 1 { return SORT_INVALID; }
    let data = spans[0];
    if !xml_dom::find_spans_at_depth(src,"c",4,spans) { return SORT_INVALID; }
    if spans.len > 100000 { return "use.office.spreadsheet_sort_range_limit"; }
    if plan.bottom < 0 && !sort_bounds(src,spans[..],plan) { return SORT_INVALID; }
    if (plan.bottom-plan.top+1)*(plan.right-plan.left+1) > 100000 { return "use.office.spreadsheet_sort_range_limit"; }
    for key,i in plan.keys {
        if key.col < plan.left || key.col > plan.right { return "use.office.spreadsheet_sort_column_outside_range"; }
        for prior in plan.keys[..i] { if prior.col == key.col { return "use.office.spreadsheet_sort_column_duplicate"; } }
    }
    if plan.header && plan.top == plan.bottom { return "use.office.spreadsheet_sort_range_empty"; }
    var insert = data.end;
    let geometry = sort_geometry(book,part[..],plan,insert);
    if geometry.len > 0 { return geometry; }
    if !xml_dom::find_spans_at_depth(src,"sortState",2,spans) || spans.len > 1 || insert < data.end { return SORT_INVALID; }
    var old = SortPlan { .. };
    if spans.len == 1 && (spans[0].start < insert || !ooxml::read_sort_state(src[spans[0].start..spans[0].end],old)) { return SORT_UNKNOWN; }
    let formulas = sort_formula_boundary(book);
    if formulas.len > 0 { return formulas; }
    var calc = formula::Workbook { .. };
    let _ = formula::add_sheet(calc,"Sheet");
    var sst = SharedStringTable { .. };
    let _ = sst_parse(book,sst);
    if !xlsx_io::read_cells(src,calc,0,sst,true) { return SORT_INVALID; }
    if !plan.sensitive {
        for i in calc.cells.len { to_lower(calc.cells[i].cached.text[..]); }
    }
    var out: u8[>..] = [];
    if data.inner_start == data.end { out.append(src[..data.end]); }
    else if !permute_rows(src,data,calc,plan,out) { return "use.office.spreadsheet_sort_rows_unsupported"; }
    if spans.len == 1 { insert = spans[0].start; }
    else if native_template::matches(book) {
        while insert < src.len && contains(" \t\r\n",src[insert]) { insert++; }
    }
    out.append(src[data.end..insert]);
    let ns = xlsx_io::prefix(src[data.start..data.end]);
    format(out,"<",ns,"sortState ref=\"",sort_ref(plan)[..],"\"");
    if plan.sensitive { out.append(" caseSensitive=\"1\""); }
    out.push('>');
    for key in plan.keys {
        format(out,"<",ns,"sortCondition ref=\"",sort_ref(plan,key.col)[..],"\"");
        if !key.asc { out.append(" descending=\"1\""); }
        out.append("/>");
    }
    format(out,"</",ns,"sortState>");
    if spans.len == 1 { insert = spans[0].end; }
    out.append(src[insert..]);
    if !xml_dom::find_spans_at_depth(out[..],"dimension",2,spans) || spans.len > 1 { return SORT_INVALID; }
    if spans.len == 1 {
        let dim = spans[0];
        var bounds = SortPlan { .. };
        if !xml_dom::find_spans_at_depth(out[..],"c",4,spans) || !sort_bounds(out[..],spans[..],bounds) { return SORT_INVALID; }
        var updated: u8[>..] = [];
        updated.append(out[..dim.start]);
        if !replace_reference(out[dim.start..dim.end],"ref",sort_ref(bounds)[..],updated) { return SORT_INVALID; }
        updated.append(out[dim.end..]);
        if !opc::set_part(book,part[..],updated[..]) { return SORT_INVALID; }
    } else if !opc::set_part(book,part[..],out[..]) { return SORT_INVALID; }
    return "";
}

fn sort_sheet_rows(book: opc::Book&, sheet_sel: const u8[:], key_col0: i64, ascending: bool, has_header: bool) -> bool {
    if !policy::sort_key_valid(key_col0) { return false; }
    var plan = SortPlan { header: has_header, .. };
    plan.keys.push(SortKey { col: key_col0, asc: ascending });
    return sort_range(book,sheet_sel,plan).len == 0;
}
