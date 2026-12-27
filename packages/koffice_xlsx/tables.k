// A table edit spans the worksheet, its related table part and dependent formulas.
// Prepare those edits together and publish them only after all checks succeed.
namespace xlsx_ops;
import std;
import koffice_docx;
import koffice_opc;
import koffice_xml;
import .ops;
import .delimited;
import .validation_rules;
import .tables_opc;
import .tables_xml;
import .tables_formula;

const TABLE_INVALID: const u8[:] = "use.office.spreadsheet_table_invalid";
const TABLE_UNKNOWN: const u8[:] = "use.office.spreadsheet_table_unknown_content";
const TABLE_COLLISION: const u8[:] = "use.office.spreadsheet_table_name_collision";

root struct TableEdit {
    sheet: u8[>..] = [],
    part: u8[>..] = [],
    table_part: u8[>..] = [],
    rid: u8[>..] = [],
    index: i64 = 0,
    sheet_id: i64 = 0,
    add: bool = false,
}

fn table_target(path: const u8[:]) -> i64 {
    if !starts_with(path,"/") { return -1; }
    let slash = find(path[1..],"/")+1;
    if slash <= 1 { return -1; }
    let index = ooxml::table_index(path[slash+1..]);
    return if index > 0 { index } else { -1 };
}

fn open_table(book: const opc::Book&, target: const u8[:], add: bool, edit: TableEdit&, table: ooxml::Table&, filter: ooxml::AutoFilter&) -> const u8[:] {
    if opc::detect_kind(book) != opc::KIND_SPREADSHEET { return "use.office.mutation_type_unsupported"; }
    if !starts_with(target,"/") || target.len <= 1 { return "use.office.path_invalid"; }
    let index = if add { 0 } else { table_target(target) };
    if index < 0 || (add && find(target[1..],"/") >= 0) { return "use.office.mutation_path_unsupported"; }
    let sheet = if add { target } else { target[..find(target[1..],"/")+1] };
    edit.sheet_id = find_sheet_part(book,sheet,edit.part);
    if edit.sheet_id < 0 { return "use.office.node_not_found"; }
    var sheets = ooxml::SheetList { .. };
    if !ooxml::list_sheets(book,sheets) { return TABLE_INVALID; }
    edit.sheet.append(ooxml::sheet_name(sheets,edit.sheet_id));
    let src = opc::read(book,edit.part[..]);
    if find(src,"dataValidations") >= 0 {
        var groups: xml_dom::Span[>..] = [];
        var rules: xml_dom::Span[>..] = [];
        if !ooxml::validation_spans(src,groups,rules) { return VALIDATION_INVALID; }
        for span in rules {
            var rule = ooxml::ValidationRule { .. };
            if !ooxml::read_validation(src[span.start..span.end],rule) { return VALIDATION_INVALID; }
        }
    }
    var parts = ooxml::TableParts { .. };
    if !ooxml::read_table_parts(book,edit.part[..],parts) { return TABLE_INVALID; }
    edit.add = add;
    edit.index = if add { parts.items.len+1 } else { index };
    if add { return ""; }
    if index > parts.items.len { return "use.office.node_not_found"; }
    edit.table_part.append(ooxml::table_part(parts,index-1));
    edit.rid.append(ooxml::table_rid(parts,index-1));
    if !ooxml::read_table(opc::read(book,edit.table_part[..]),table,filter) { return TABLE_INVALID; }
    return "";
}

fn table_identity(table: const ooxml::Table&, name: const u8[:]) -> bool {
    return ooxml::sheet_equal(table.name[..],name) || ooxml::sheet_equal(table.display_name[..],name);
}

fn table_conflicts(book: const opc::Book&, sheets: const ooxml::SheetList&, edit: const TableEdit&, table: const ooxml::Table&) -> const u8[:] {
    var overlap = false;
    for i in sheets.items.len {
        var parts = ooxml::TableParts { .. };
        if !ooxml::read_table_parts(book,ooxml::sheet_part(sheets,i),parts) { return TABLE_INVALID; }
        for j in parts.items.len {
            if !edit.add && i == edit.sheet_id && j+1 == edit.index { continue; }
            var other = ooxml::Table { .. };
            var criteria = ooxml::AutoFilter { .. };
            if !ooxml::read_table(opc::read(book,ooxml::table_part(parts,j)),other,criteria) { return TABLE_INVALID; }
            if table_identity(table,other.name[..]) || table_identity(table,other.display_name[..]) { return TABLE_COLLISION; }
            if i == edit.sheet_id && ooxml::overlaps(table.rect,other.rect) { overlap = true; }
        }
    }
    var names = ooxml::NamedRanges { .. };
    let error = ooxml::read_named_ranges(book,sheets,names);
    if error.len > 0 { return error; }
    for rec in names.items {
        if table_identity(table,names.pool[rec.name_start..rec.ref_start]) { return TABLE_COLLISION; }
    }
    if overlap { return "use.office.spreadsheet_table_overlap"; }
    let src = opc::read(book,edit.part[..]);
    var merges: ooxml::CellRect[>..] = [];
    if !ooxml::read_merges(src,merges) { return TABLE_INVALID; }
    for rect in merges {
        if ooxml::overlaps(rect,table.rect) { return "use.office.spreadsheet_table_merge_overlap"; }
    }
    var filter = ooxml::AutoFilter { .. };
    if !ooxml::read_filter(src,filter) { return TABLE_INVALID; }
    if filter.refs.len > 0 {
        var rect = ooxml::CellRect { .. };
        if !ooxml::parse_rect(filter.refs[..],rect) { return TABLE_INVALID; }
        if ooxml::overlaps(rect,table.rect) { return "use.office.spreadsheet_table_filter_overlap"; }
    }
    return "";
}

fn table_headers(book: opc::Book&, part: const u8[:], table: const ooxml::Table&) -> const u8[:] {
    var header = ImportTable { width: table.columns.len, text_only: true, .. };
    for i in table.columns.len {
        let at = header.bytes.len;
        header.bytes.append(ooxml::table_column(table,i));
        header.fields.push(ImportField { start: at, end: header.bytes.len, .. });
    }
    header.ends.push(table.columns.len);
    var area: u8[>..] = [];
    return write_table(book,part,table.rect.top,table.rect.left,false,header,area);
}

fn save_table(book: opc::Book&, edit: TableEdit&, table: ooxml::Table&, filter: ooxml::AutoFilter&, remove: bool) -> const u8[:] {
    if remove && edit.add { return TABLE_INVALID; }
    var sheets = ooxml::SheetList { .. };
    if !ooxml::list_sheets(book,sheets) { return TABLE_INVALID; }
    var old = ooxml::Table { .. };
    var original = ooxml::AutoFilter { .. };
    if !edit.add {
        if !table_relationships_valid(book,edit) { return "use.office.spreadsheet_table_relationships_unsupported"; }
        if !ooxml::read_table(opc::read(book,edit.table_part[..]),old,original) { return TABLE_INVALID; }
        table.id = old.id;
    }
    if !remove {
        if !old.mutable { return "use.office.spreadsheet_table_semantic_invalid"; }
        if original.unknown { return ooxml::FILTER_UNKNOWN; }
        if old.unknown { return TABLE_UNKNOWN; }
        let invalid = ooxml::validate_table(table,filter);
        if invalid.len > 0 { return invalid; }
        filter.refs.clear();
        if table.header_row {
            filter.refs.append(ooxml::rect_ref(ooxml::table_filter_rect(table))[..]);
            let issue = ooxml::validate_filter(filter);
            if issue.len > 0 { return issue; }
        }
        let conflict = table_conflicts(book,sheets,edit,table);
        if conflict.len > 0 { return conflict; }
    }
    var next = opc::Book { .. };
    opc::clone_book(book,next);
    if !edit.add {
        let issue = rewrite_table_refs(next,sheets,edit,old,table,remove);
        if issue.len > 0 { return issue; }
    }
    if edit.add || remove {
        let issue = change_table_links(next,edit,table,remove);
        if issue.len > 0 { return issue; }
    }
    if !remove {
        var output: u8[>..] = [];
        let error = table_xml(opc::read(next,edit.table_part[..]),table,filter,table_strict(next),output);
        if error.len > 0 { return error; }
        if !xml_dom::validate(output[..]) || !opc::set_part(next,edit.table_part[..],output[..]) { return TABLE_INVALID; }
    }
    if !remove && table.header_row {
        let error = table_headers(next,edit.part[..],table);
        if error.len > 0 { return error; }
    } else {
        var wb: u8[>..] = [];
        if !mark_import_recalc(opc::read(next,"xl/workbook.xml"),wb) ||
           !opc::set_part(next,"xl/workbook.xml",wb[..]) { return TABLE_INVALID; }
    }
    opc::clone_book(next,book);
    return "";
}
