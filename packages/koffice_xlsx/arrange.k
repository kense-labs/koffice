// Worksheet order, dense row order and cell clearing are distinct operations.
// Commit one complete package after the selected edit and its dependencies.
namespace xlsx_arrange;
import std;
import koffice_opc;
import koffice_docx;
import koffice_xml;
import .sheet_actions;
import .sheet_reference;
import .ops;
import .arrange_rows;
import .arrange_cells;
import .arrange_sheet_remove;

const MISSING: const u8[:] = "use.office.node_not_found";
const INVALID: const u8[:] = "use.office.spreadsheet_sheet_invalid";
const UNSUPPORTED: const u8[:] = "use.office.mutation_type_unsupported";
const PATH: const u8[:] = "use.office.mutation_path_unsupported";
const PARENT: const u8[:] = "use.office.mutation_parent_unsupported";
const BOOK: const u8[:] = "xl/workbook.xml";

fn row_number(path: const u8[:]) -> i64 {
    let at = rfind(path,"/row[");
    if at < 2 || contains(path[1..at],'/') { return 0; }
    let n = ooxml::parse_one_based_index(path[at..],"/row[");
    return if n > 0 && n <= 1048576 { n } else { 0 };
}

fn sheet_swap(stage: opc::Book&, sheets: const ooxml::SheetList&, first: i64, other: const u8[:],
              result: u8[>..]&, second: u8[>..]&, changed: bool&) -> const u8[:] {
    if other.len < 2 || other[0] != '/' || contains(other[1..],'/') { return PATH; }
    var part: u8[>..] = [];
    let next = xlsx_ops::find_sheet_part(stage,other,part);
    if next < 0 { return MISSING; }
    format(result,"/",ooxml::sheet_name(sheets,first));
    format(second,"/",ooxml::sheet_name(sheets,next));
    if first == next { return ""; }
    let moved = if first < next { next-1 } else { next+1 };
    if !xlsx_ops::reorder_sheet(stage,sheets.items.len,first,next) ||
       !xlsx_ops::reorder_sheet(stage,sheets.items.len,moved,first) { return INVALID; }
    changed = true;
    return "";
}

fn edit(book: opc::Book&, op: const u8[:], source: const u8[:], parent: const u8[:],
        placement: ooxml_rich::BlockPosition, other: const u8[:], result: u8[>..]&,
        second: u8[>..]&, changed: bool&) -> const u8[:] {
    changed = false;
    result.clear();
    second.clear();
    if opc::detect_kind(book) != opc::KIND_SPREADSHEET { return UNSUPPORTED; }
    if source.len < 2 || source[0] != '/' { return PATH; }
    let slash = find(source[1..],"/")+1;
    let row = row_number(source);
    if op == "swap" && (row > 0) != (row_number(other) > 0) { return UNSUPPORTED; }
    if row == 0 && slash > 0 && op != "remove" { return PATH; }
    let owner = if slash > 0 { source[..slash] } else { source };
    var sheets = ooxml::SheetList { .. };
    var part: u8[>..] = [];
    if !ooxml::list_sheets(book,sheets) { return INVALID; }
    let index = xlsx_ops::find_sheet_part(book,owner,part);
    if index < 0 { return MISSING; }
    var stage = opc::Book { .. };
    opc::clone_book(book,stage);
    if op == "swap" && row == 0 {
        let error = sheet_swap(stage,sheets,index,other,result,second,changed);
        if error.len > 0 { return error; }
    } else if row > 0 && op != "remove" {
        let name = str("/",ooxml::sheet_name(sheets,index));
        let issue = arrange_rows(book,stage,part[..],name[..],op,row,parent,placement,other,result,second,changed);
        if issue.len > 0 { changed = false; return issue; }
    } else if op == "remove" && slash > 0 {
        let issue = remove_cells(book,stage,part[..],ooxml::sheet_name(sheets,index),source[slash+1..]);
        if issue.len > 0 { return issue; }
        result.append(source);
        changed = true;
    } else if op == "remove" {
        let issue = remove_sheet(book,stage,sheets,index);
        if issue.len > 0 { return issue; }
        result.append(source);
        changed = true;
    } else { return UNSUPPORTED; }
    if changed { opc::clone_book(stage,book); }
    return "";
}
