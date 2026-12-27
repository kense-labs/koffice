// Structural commands use one-based rows and columns at the domain boundary.
namespace xlsx_ops;
import std;
import koffice_opc;
import .ops;
import .sheet_reference;
import .structure_related;
import .structure_refs;
import .structure_xml;
import .tables_formula;
import .delimited;
import koffice_xml;
import koffice_docx;

fn shift_structure(book: opc::Book&, sheet: const u8[:], rows: bool, start: i64, count: i64,
                   insert: bool, path: u8[>..]&) -> const u8[:] {
    if opc::detect_kind(book) != opc::KIND_SPREADSHEET { return "use.office.mutation_type_unsupported"; }
    let limit = if rows { 1048576 } else { 16384 };
    if start < 1 || start > limit || count < 1 || count > 10000 || start+count-1 > limit { return STRUCTURE_INVALID; }
    if sheet.len < 2 || sheet[0] != '/' || contains(sheet[1..],'/') { return "use.office.mutation_path_unsupported"; }
    var part: u8[>..] = [];
    let selected = find_sheet_part(book,sheet,part);
    if selected < 0 { return "use.office.node_not_found"; }
    var sheets = ooxml::SheetList { .. };
    if !ooxml::list_sheets(book,sheets) { return STRUCTURE_SHEET; }
    let target = ooxml::sheet_name(sheets,selected);
    let edit = AxisShift { rows:rows,start:start,count:count,insert:insert };
    var stage = opc::Book { .. };
    opc::clone_book(book,stage);
    if !discard_sheet_chain(stage) { return RELATION_INVALID; }
    for i in sheets.items.len {
        let owner = ooxml::sheet_part(sheets,i);
        let src = opc::read(book,owner);
        var output: u8[>..] = [];
        let error = shift_xml(src,target,edit,TABLE_SHEET_PART,i == selected,selected,output);
        if error.len > 0 { return error; }
        if output[..] != src && (!xml_dom::validate(output[..]) || !opc::set_part(stage,owner,output[..])) { return STRUCTURE_SHEET; }
    }
    let key = "xl/workbook.xml";
    var updated: u8[>..] = [];
    let issue = shift_xml(opc::read(book,key),target,edit,TABLE_BOOK_PART,false,selected,updated);
    if issue.len > 0 { return issue; }
    var workbook: u8[>..] = [];
    if !mark_import_recalc(updated[..],workbook) || !xml_dom::validate(workbook[..]) ||
       !opc::set_part(stage,key,workbook[..]) { return STRUCTURE_SHEET; }
    let related = shift_owned_parts(book,stage,sheets,selected,edit);
    if related.len > 0 { return related; }
    opc::clone_book(stage,book);
    format(path,sheet,if rows { "/row[" } else { "/col[" },start,":",start+count-1,"]");
    return "";
}
