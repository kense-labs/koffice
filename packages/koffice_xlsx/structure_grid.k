// Structural XML edits operate on parsed start tags. Keep the original child
// payload and all attributes outside the coordinate being changed.
namespace xlsx_ops;
import std;
import encoding.xml;
import koffice_docx;
import koffice_formula;
import koffice_xml;
import .ops;
import .structure_refs;

struct ShiftGrid {
    data: bool = false,
    row: i64 = 0,
    col: i64 = 0,
    new_row: i64 = 0,
    bounds: ooxml::CellRect = ooxml::CellRect { top:1048576, left:16384, .. },
    merges: i64 = 0,
    validations: i64 = 0,
    filter_from: i64 = 0,
    filter_to: i64 = 0,
    formula: bool = false,
}

fn structure_field(tag: u8[>..]&, name: const u8[:], value: const u8[:]) {
    var parser = xml::parser_new(tag[..]);
    let tok = xml::next_token(parser);
    let attrs = tag[tok.data_start..tok.data_start+tok.data_len];
    var pos = 0;
    var field: u8[>..] = [];
    var prior: u8[>..] = [];
    var begin = tok.name_start+tok.name_len;
    var end = begin;
    while pos < attrs.len {
        let from = pos;
        if !xml::next_attr(attrs,pos,field,prior) { break; }
        if field[..] != name { continue; }
        if prior[..] == value && value.len > 0 { return; }
        begin = tok.data_start+from;
        end = tok.data_start+pos;
        break;
    }
    if begin == end && value.len == 0 { return; }
    var updated = str(tag[..begin]);
    if value.len > 0 {
        format(updated," ",name,"=\"");
        xml::escape_attr(value,updated);
        updated.push('"');
    }
    updated.append(tag[end..]);
    tag.clear();
    tag.append(updated[..]);
}

fn shift_grid_row(attrs: const u8[:], edit: AxisShift, grid: ShiftGrid&, tag: u8[>..]&, remove: bool&) -> const u8[:] {
    let n = ooxml::table_unsigned(attrs,"r",grid.row+1);
    if n <= grid.row || n > formula::MAX_ROWS { return STRUCTURE_SHEET; }
    grid.row = n;
    grid.col = 0;
    grid.new_row = if edit.rows { axis_coordinate(n,edit) } else { n };
    if grid.new_row < 0 { return STRUCTURE_OVERFLOW; }
    if grid.new_row == 0 { remove = true; return ""; }
    structure_field(tag,"r",str(grid.new_row)[..]);
    if !edit.rows { structure_field(tag,"spans",""); }
    return "";
}

fn shift_grid_cell(attrs: const u8[:], edit: AxisShift, grid: ShiftGrid&, tag: u8[>..]&, remove: bool&) -> const u8[:] {
    let addr = xml_dom::get_attr(attrs,"r","\x00");
    var col = grid.col+1;
    if addr[..] != "\x00" {
        let r,c,ok = formula::parse_a1(addr[..]);
        if !ok || r+1 != grid.row { return STRUCTURE_SHEET; }
        col = c+1;
    }
    if col <= grid.col || col > formula::MAX_COLS { return STRUCTURE_SHEET; }
    grid.col = col;
    let x = if edit.rows { col } else { axis_coordinate(col,edit) };
    if x < 0 { return STRUCTURE_OVERFLOW; }
    if x == 0 { remove = true; return ""; }
    grid.bounds.left = min(grid.bounds.left,x-1);
    grid.bounds.right = max(grid.bounds.right,x-1);
    grid.bounds.top = min(grid.bounds.top,grid.new_row-1);
    grid.bounds.bottom = max(grid.bounds.bottom,grid.new_row-1);
    if x != col || grid.new_row != grid.row || addr[..] == "\x00" {
        var updated: u8[>..] = [];
        make_a1(grid.new_row-1,x-1,updated);
        structure_field(tag,"r",updated[..]);
    }
    return "";
}

fn shift_column_definition(attrs: const u8[:], edit: AxisShift, tag: u8[>..]&, remove: bool&) -> const u8[:] {
    let first = ooxml::table_unsigned(attrs,"min",-1);
    let last = ooxml::table_unsigned(attrs,"max",-1);
    if first < 1 || first > last || last > formula::MAX_COLS { return "use.office.spreadsheet_column_definition_invalid"; }
    let low,high = axis_interval(first,last,edit);
    if low < 0 { return STRUCTURE_OVERFLOW; }
    if low == 0 { remove = true; return ""; }
    structure_field(tag,"min",str(low)[..]);
    structure_field(tag,"max",str(high)[..]);
    return "";
}

fn shift_ref_list(raw: const u8[:], edit: AxisShift, result: u8[>..]&) -> bool {
    var i = 0;
    while i < raw.len {
        if raw[i] <= 32 { i++; continue; }
        let start = i;
        while i < raw.len && raw[i] > 32 { i++; }
        var area: u8[>..] = [];
        if !shift_area(raw[start..i],edit,area) { return false; }
        if area[..] == "#REF!" { continue; }
        if result.len > 0 { result.push(' '); }
        result.append(area[..]);
    }
    return true;
}

fn shift_owned_area(name: const u8[:], attrs: const u8[:], edit: AxisShift, grid: ShiftGrid&,
                    tag: u8[>..]&, remove: bool&) -> const u8[:] {
    if name == "filterColumn" && !edit.rows {
        let index = ooxml::table_unsigned(attrs,"colId",-1);
        if index < 0 || index >= formula::MAX_COLS || grid.filter_from == 0 { return STRUCTURE_SHEET; }
        let col = axis_coordinate(grid.filter_from+index,edit);
        if col < 0 { return STRUCTURE_OVERFLOW; }
        if col == 0 { remove = true; return ""; }
        structure_field(tag,"colId",str(col-grid.filter_to)[..]);
        return "";
    }
    let multi = name == "selection" || name == "conditionalFormatting" || name == "dataValidation" ||
                name == "ignoredError" || name == "protectedRange";
    if !multi && name != "mergeCell" && name != "autoFilter" && name != "hyperlink" && name != "sortState" &&
       name != "sortCondition" && name != "comment" && name != "table" { return ""; }
    let field = if multi { "sqref" } else { "ref" };
    let raw = xml_dom::get_attr(attrs,field);
    if raw.len > 0 {
        var edited: u8[>..] = [];
        if !shift_ref_list(raw[..],edit,edited) { return STRUCTURE_FORMULA; }
        if edited.len == 0 { remove = true; return ""; }
        if name == "autoFilter" && !edit.rows {
            var before = ooxml::CellRect { .. };
            var after = ooxml::CellRect { .. };
            if !ooxml::parse_rect(raw[..],before) || !ooxml::parse_rect(edited[..],after) { return STRUCTURE_SHEET; }
            grid.filter_from = before.left+1;
            grid.filter_to = after.left+1;
        }
        if edited[..] != raw[..] { structure_field(tag,field,edited[..]); }
    }
    if name == "selection" {
        let active = xml_dom::get_attr(attrs,"activeCell");
        if active.len > 0 {
            var edited: u8[>..] = [];
            if !shift_ref_list(active[..],edit,edited) { return STRUCTURE_FORMULA; }
            if edited.len == 0 { remove = true; return ""; }
            structure_field(tag,"activeCell",edited[..]);
        }
    }
    if name == "mergeCell" { grid.merges++; }
    if name == "dataValidation" { grid.validations++; }
    return "";
}

// Update the aggregate metadata only after counting surviving cells and rules.
fn finish_shift_grid(src: const u8[:], grid: ShiftGrid, out: u8[>..]&) -> bool {
    let extent = if grid.bounds.top == formula::MAX_ROWS { str("A1") } else { ooxml::rect_ref(grid.bounds) };
    var parser = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    var last = 0;
    var dimension = false;
    loop {
        let t = xml::next_token(parser);
        let depth = nest.names.len;
        if !xml_dom::step_nest(nest,src,t) { return false; }
        if t.kind == xml::TOK_EOF { break; }
        if depth != 1 || (t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE) { continue; }
        if !ooxml_edit::sheet_element(src,t,nest.names[..depth],"") { continue; }
        let tag = xml_dom::local_name(src[t.name_start..t.name_start+t.name_len]);
        let start = t.name_start-1;
        if !dimension && tag != "sheetPr" && tag != "dimension" {
            let root = nest.names[0];
            let prefix = xml_dom::tag_prefix(src[root.name_start-1..]);
            format(out,src[last..start],"<",prefix,"dimension ref=\"",extent[..],"\"/>");
            last = start;
            dimension = true;
        }
        if tag != "dimension" && tag != "mergeCells" && tag != "dataValidations" { continue; }
        var opening = str(src[start..parser.pos]);
        if tag == "dimension" {
            if dimension { return false; }
            dimension = true;
            structure_field(opening,"ref",extent[..]);
        } else {
            let count = if tag == "mergeCells" { grid.merges } else { grid.validations };
            structure_field(opening,"count",str(count)[..]);
        }
        out.append(src[last..start]);
        out.append(opening[..]);
        last = parser.pos;
    }
    out.append(src[last..]);
    return true;
}
