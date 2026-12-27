namespace xlsx_ops;
import std;
import encoding.xml;
import koffice_xml;
import koffice_docx;
import koffice_formula;
import .sort;
import .delimited;
import .sheet_io;
import .recalculate_spill;

// The cell reader and patcher address children by local name. Reject any
// look-alike that they could mistake for a worksheet, row, formula or value.
fn valid_cache_grid(src: const u8[:]) -> bool {
    var parser = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    var row = -1;
    var col = -1;
    var data_seen = false;
    var formula_seen = false;
    var value_seen = false;
    loop {
        let token = xml::next_token(parser);
        let depth = nest.names.len;
        if token.kind == xml::TOK_START_ELEM || token.kind == xml::TOK_SELF_CLOSE {
            let name = xml_dom::local_name(src[token.name_start..token.name_start+token.name_len]);
            let attrs = src[token.data_start..token.data_start+token.data_len];
            let data = depth == 1 && name == "sheetData";
            let record = depth == 2 && name == "row";
            let cell = depth == 3 && name == "c";
            let payload = depth == 4 && (name == "f" || name == "v" || name == "is");
            if depth == 0 || data || record || cell || payload || (depth == 1 && name == "dimension") {
                if !ooxml_edit::sheet_element(src,token,nest.names[..],"") { return false; }
            }
            if depth == 0 && name != "worksheet" { return false; }
            if data {
                if data_seen { return false; }
                data_seen = true;
            }
            if record || cell || payload {
                let parent = nest.names[depth-1];
                let tag = xml_dom::local_name(src[parent.name_start..parent.name_start+parent.name_len]);
                if record {
                    if tag != "sheetData" { return false; }
                    let n,ok = parse_int(xml_dom::get_attr(attrs,"r")[..]);
                    if !ok || n <= row+1 || n > formula::MAX_ROWS { return false; }
                    row = n-1;
                    col = -1;
                } else if cell {
                    if tag != "row" { return false; }
                    let r,c,ok = formula::parse_a1(xml_dom::get_attr(attrs,"r")[..]);
                    if !ok || r != row || c <= col { return false; }
                    col = c;
                    formula_seen = false;
                    value_seen = false;
                } else {
                    if tag != "c" { return false; }
                    if name == "f" {
                        if formula_seen || value_seen { return false; }
                        formula_seen = true;
                    } else {
                        if value_seen || (formula_seen && name == "is") { return false; }
                        value_seen = true;
                    }
                }
            }
        }
        if !xml_dom::step_nest(nest,src,token) { return false; }
        if token.kind == xml::TOK_EOF { return true; }
    }
    return false;
}

const STORAGE_INVALID: const u8[:] = "use.office.spreadsheet_formula_storage_invalid";
const SPILL_READ_ONLY: const u8[:] = "use.office.spreadsheet_formula_spill_cell_read_only";

fn array_area(cell: const u8[:], strict: bool, range: ooxml::CellRect&, active: bool&) -> const u8[:] {
    return ooxml::array_area(cell,strict,range,active);
}

// Clear previous values in the private grid before evaluating references.
// Mark their XML records for removal if the resulting array shrinks.
fn read_array_owners(src: const u8[:], wb: formula::Workbook&, sheet: i64) -> const u8[:] {
    var cells: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"c",4,cells) { return STORAGE_INVALID; }
    var visited = 0;
    for sp in cells {
        var area = ooxml::CellRect { .. };
        var active = false;
        let issue = array_area(src[sp.start..sp.end],true,area,active);
        if issue.len > 0 { return issue; }
        if !active { continue; }
        let rows = area.bottom-area.top+1;
        let cols = area.right-area.left+1;
        visited += rows*cols-1;
        if visited > formula::MAX_SPILL_CELLS { return formula::SPILL_LIMIT; }
        for k in rows*cols {
            if k == 0 { continue; }
            let r = area.top+k/cols;
            let c = area.left+k%cols;
            var idx = formula::find_cell(wb,sheet,r,c);
            if idx < 0 {
                if !formula::set_cell_value(wb,sheet,r,c,formula::val_blank()) { return STORAGE_INVALID; }
                idx = formula::find_cell(wb,sheet,r,c);
                if idx < 0 { return STORAGE_INVALID; }
            }
            if wb.cells[idx].has_formula || wb.cells[idx].is_spill_child { return STORAGE_INVALID; }
            wb.cells[idx].is_spill_child = true;
            wb.cells[idx].spill_owner_row = area.top;
            wb.cells[idx].spill_owner_col = area.left;
            wb.cells[idx].cached = formula::val_blank();
        }
    }
    return "";
}

fn stale_child(calc: const formula::Workbook&, plan: const formula::Calculation&, index: i64) -> bool {
    let child = calc.cells[index];
    let owner = formula::find_cell(calc,child.sheet,child.spill_owner_row,child.spill_owner_col);
    if owner < 0 || owner >= plan.shapes.len { return true; }
    let shape = plan.shapes[owner];
    return child.row-child.spill_owner_row >= shape.rows || child.col-child.spill_owner_col >= shape.cols;
}

fn spill_reference(cell: const formula::CellEntry&, shape: formula::Shape) -> u8[>..] {
    let range = SortPlan { top: cell.row, left: cell.col, bottom: cell.row+shape.rows-1, right: cell.col+shape.cols-1, .. };
    return sort_ref(range);
}

// Patch the cell type and cached value only. Unknown attributes and extension
// children outside the old value are preserved even on typed cache changes.
fn write_formula_cache(src: const u8[:], cell: const formula::CellEntry&, shape: formula::Shape, out: u8[>..]&) -> bool {
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"f",2,spans) || spans.len != 1 { return false; }
    let f = spans[0];
    let expr = src[f.start..f.end];
    let p = xml_dom::tag_prefix(src);
    var parser = xml::parser_new(src);
    let _ = xml::next_token(parser);
    let v = cell.cached;
    format(out,"<",p,"c");
    copy_import_attrs(src," t ",out);
    if v.kind == formula::VAL_TEXT { out.append(" t=\"str\""); }
    if v.kind == formula::VAL_BOOL { out.append(" t=\"b\""); }
    if v.kind == formula::VAL_ERROR { out.append(" t=\"e\""); }
    out.push('>');
    out.append(src[parser.pos..f.start]);
    let old = formula::lower_ascii(xlsx_io::attr(expr,"t")[..]);
    if shape.rows > 0 || old[..] == "array" {
        var fp = xml::parser_new(expr);
        let _ = xml::next_token(fp);
        format(out,"<",xml_dom::tag_prefix(expr),"f");
        if shape.rows > 0 { format(out," ref=\"",spill_reference(cell,shape)[..],"\" t=\"array\""); }
        copy_import_attrs(expr," t ref ",out);
        out.push('>');
        out.append(expr[fp.pos..]);
    } else {
        out.append(expr);
    }
    if !xml_dom::find_spans_at_depth(src,"v",2,spans) || spans.len > 1 { return false; }
    var end = f.end;
    if spans.len > 0 {
        if spans[0].start < f.end { return false; }
        out.append(src[f.end..spans[0].start]);
        end = spans[0].end;
    }
    format(out,"<",p,"v");
    if spans.len > 0 { copy_import_attrs(src[spans[0].start..end],"",out); }
    out.push('>');
    xlsx_io::write_cached_value(v,true,out);
    format(out,"</",p,"v>",src[end..]);
    return true;
}

fn write_spill_cells(data: u8[>..]&, wb: const formula::Workbook&, plan: const formula::Calculation&, sheet: i64, shrank: bool) -> bool {
    var indices: i64[>..] = [];
    for idx in plan.spill { if wb.cells[idx].sheet == sheet { indices.push(idx); } }
    if indices.len == 0 { return !shrank || update_spill_bounds(data); }
    sort(indices[..]) { a,b =>
        wb.cells[a].row < wb.cells[b].row || (wb.cells[a].row == wb.cells[b].row && wb.cells[a].col < wb.cells[b].col)
    }
    var next: u8[>..] = [];
    if !merge_spill_rows(data[..],wb,indices[..],next) { return false; }
    data.clear();
    data.append(next[..]);
    return update_spill_bounds(data);
}

fn update_spill_bounds(data: u8[>..]&) -> bool {
    var spans: xml_dom::Span[>..] = [];
    var bounds = SortPlan { .. };
    if !xml_dom::find_spans_at_depth(data[..],"c",4,spans) || !sort_bounds(data[..],spans[..],bounds) ||
       !xml_dom::find_spans_at_depth(data[..],"dimension",2,spans) || spans.len > 1 { return false; }
    if spans.len == 0 { return true; }
    let dim = spans[0];
    var out = str(data[..dim.start]);
    if !replace_reference(data[dim.start..dim.end],"ref",sort_ref(bounds)[..],out) { return false; }
    out.append(data[dim.end..]);
    data.clear(); data.append(out[..]);
    return true;
}
