// Renaming keeps sheet ids, part names, local scopes and view selection.
// Only publish after every formula part and the workbook can be re-read.
namespace xlsx_ops;
import std;
import koffice_opc;
import koffice_docx;
import koffice_xml;
import .sheet_actions;
import .sheet_reference;
import .sheet_copy_formulas;
import .sheet_copy_graph;

fn rename_sheet_error(book: opc::Book&, source: const u8[:], name: const u8[:]) -> const u8[:] {
    var changed = false;
    return rename_worksheet(book,source,name,changed);
}

fn rename_worksheet(book: opc::Book&, source: const u8[:], name: const u8[:], changed: bool&) -> const u8[:] {
    changed = false;
    let invalid = "use.office.spreadsheet_sheet_invalid";
    if opc::detect_kind(book) != opc::KIND_SPREADSHEET { return "use.office.mutation_type_unsupported"; }
    if !new_sheet_name(name) { return "use.office.spreadsheet_sheet_name_invalid"; }
    let raw = if starts_with(source,"/") { source[1..] } else { source };
    if raw.len == 0 || contains(raw,'/') { return "use.office.node_not_found"; }
    var sheets = ooxml::SheetList { .. };
    if !ooxml::list_sheets(book,sheets) { return invalid; }
    var index = -1;
    var conflict = false;
    for i in sheets.items.len {
        let current = ooxml::sheet_name(sheets,i);
        if ooxml::sheet_equal(current,raw) {
            if index >= 0 { return invalid; }
            index = i;
        }
        if ooxml::sheet_equal(current,name) { conflict = true; }
    }
    if index < 0 { return "use.office.node_not_found"; }
    let old = ooxml::sheet_name(sheets,index);
    if old == name { return ""; }
    if conflict { return "use.office.spreadsheet_sheet_exists"; }
    var refs = SheetReferences { native:native_template::matches(book), .. };
    refs.old.append(old);
    refs.name.append(name);
    var stage = opc::Book { .. };
    opc::clone_book(book,stage);
    for item,i in book.parts {
        if item.deleted { continue; }
        let key = opc::name(book,i);
        let kind = sheet_formula_part(key);
        if kind == 0 { continue; }
        let src = opc::read(book,key);
        var out: u8[>..] = [];
        if !rewrite_sheet_xml(src,refs,out,kind) { return COPY_FORMULA; }
        if out[..] != src && (!xml_dom::validate(out[..]) || !opc::set_part(stage,key,out[..])) { return invalid; }
    }
    var updated = ooxml::SheetList { .. };
    if !ooxml::list_sheets(stage,updated) || updated.items.len != sheets.items.len ||
       ooxml::sheet_name(updated,index) != name { return invalid; }
    for i in sheets.items.len {
        if ooxml::sheet_part(updated,i) != ooxml::sheet_part(sheets,i) ||
           opc::index(stage,ooxml::sheet_part(updated,i)) < 0 { return invalid; }
    }
    opc::clone_book(stage,book);
    changed = true;
    return "";
}
