// Single cell and rectangular updates use one ordered pass over sheetData.
// The caller persists the package only after the entire edit and readback succeed.
namespace xlsx_ops;
import std;
import koffice_opc;
import koffice_xml;
import koffice_formula;
import koffice_docx;
import .ops;
import .delimited;
import .alignment;
import .merges;
import .spill_edits;

const KEEP_VALUE: i64 = 0;
const TEXT_VALUE: i64 = 1;
const NUMBER_VALUE: i64 = 2;
const BOOL_VALUE: i64 = 3;
const FORMULA_VALUE: i64 = 4;
const SET_FAILED: const u8[:] = "use.office.set_failed";

root struct CellEditResult {
    changed: bool = false,
    requested: ooxml::CellRect = ooxml::CellRect { .. },
    conflicts: ooxml::CellRect[>..] = [],
    syntax: formula::Syntax = formula::Syntax { .. },
}

fn set_cells(book: opc::Book&, path: const u8[:], patch: const CellFormat&, kind: i64, raw: const u8[:],
             merge: i64, result: CellEditResult&, node: u8[>..]&) -> const u8[:] {
    let slash = if starts_with(path,"/") { find(path[1..],"/")+1 } else { 0 };
    if slash <= 1 { return "use.office.path_invalid"; }
    var area = ooxml::CellRect { .. };
    if !ooxml::parse_rect(path[slash+1..],area) { return "use.office.spreadsheet_cell_reference_invalid"; }
    var part: u8[>..] = [];
    if find_sheet_part(book,path[..slash],part) < 0 { return "use.office.node_not_found"; }
    var cleared: u8[>..] = [];
    if kind != KEEP_VALUE {
        let issue = prepare_spill_edit(opc::read(book,part[..]),area,false,cleared);
        if issue.len > 0 { return issue; }
    }
    if cleared.len == 0 { return apply_cells(book,path,part[..],area,patch,kind,raw,merge,result,node); }
    var staged = opc::Book { .. };
    opc::clone_book(book,staged);
    if !opc::set_part(staged,part[..],cleared[..]) { return SET_FAILED; }
    let issue = apply_cells(staged,path,part[..],area,patch,kind,raw,merge,result,node);
    if issue.len == 0 { opc::clone_book(staged,book); }
    return issue;
}

fn apply_cells(book: opc::Book&, path: const u8[:], part: const u8[:], area: ooxml::CellRect,
               patch: const CellFormat&, kind: i64, raw: const u8[:], merge: i64, result: CellEditResult&, node: u8[>..]&) -> const u8[:] {
    let formatted = cell_options(patch) || patch.horizontal.len > 0;
    result.requested = area;
    result.changed = false;
    result.conflicts.clear();
    if merge >= 0 {
        var xml: u8[>..] = [];
        let issue = edit_merge(book,part[..],area,merge == 1,xml,result.conflicts);
        if issue.len > 0 { return issue; }
        if xml.len > 0 {
            if !xml_dom::validate(xml[..]) || !opc::set_part(book,part[..],xml[..]) { return SET_FAILED; }
            result.changed = true;
        }
    }
    if kind != KEEP_VALUE || formatted {
        let width = area.right-area.left+1;
        let height = area.bottom-area.top+1;
        let count = width*height;
        if count > 100000 || raw.len > opc::MAX_INFLATED/count {
            return "use.office.spreadsheet_range_too_large";
        }
        let value = if kind == FORMULA_VALUE && starts_with(raw,"=") { raw[1..] } else { raw };
        if kind == FORMULA_VALUE && (!xml_dom::valid_text(value) || !formula::check_syntax(value,result.syntax)) { return FORMULA_INVALID; }
        if kind == NUMBER_VALUE {
            let _,valid = formula::parse_f64_strict(value);
            if !valid || value.len > 128 { return "use.office.spreadsheet_number_invalid"; }
        }
        if kind == TEXT_VALUE && !xml_dom::valid_text(value) { return "use.cli.invalid_usage"; }
        var table = ImportTable { width: width, text_only: kind == TEXT_VALUE, style_only: kind == KEEP_VALUE, .. };
        table.bytes.append(value);
        table.fields.resize(count,ImportField { start: 0, end: value.len, expression: kind == FORMULA_VALUE, .. });
        for i in height { table.ends.push((i+1)*width); }
        if formatted && !prepare_formats(book,part[..],area,patch,table) { return SET_FAILED; }
        if kind == KEEP_VALUE {
            var sheet: u8[>..] = [];
            if !merge_import(opc::read(book,part[..]),table,area.top,area.left,sheet) ||
               !xml_dom::validate(sheet[..]) || !opc::set_part(book,part[..],sheet[..]) { return SET_FAILED; }
        } else {
            var address: u8[>..] = [];
            if write_table(book,part[..],area.top,area.left,false,table,address).len > 0 { return SET_FAILED; }
        }
        result.changed = true;
    }
    if !ooxml::get_node_json(book,path,0,node) { return SET_FAILED; }
    return "";
}

fn format_cell(book: opc::Book&, path: const u8[:], patch: const CellFormat&, node: u8[>..]&) -> const u8[:] {
    var result = CellEditResult { .. };
    return set_cells(book,path,patch,KEEP_VALUE,"",-1,result,node);
}
