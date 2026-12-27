// Spreadsheet tables retain their own column identities and filter offsets.
// Insert only the missing column metadata and corresponding header cells.
namespace xlsx_ops;
import std;
import koffice_docx;
import koffice_opc;
import koffice_xml;
import koffice_formula;
import .structure_refs;
import .structure_xml;
import .structure_grid;
import .tables;
import .tables_formula;
import .tables_refs;
import .delimited;
import .sheet_io;
import .sheet_reference;

fn protect_table_edges(table: const ooxml::Table&, edit: AxisShift) -> const u8[:] {
    if edit.insert { return ""; }
    let first = edit.start-1;
    let after = first+edit.count;
    let rect = table.rect;
    if edit.rows {
        if table.header_row && first <= rect.top && after > rect.top {
            return "use.office.spreadsheet_table_header_deleted";
        }
        if table.totals_row && first <= rect.bottom && after > rect.bottom {
            return "use.office.spreadsheet_table_totals_deleted";
        }
        let top = rect.top+(if table.header_row { 1 } else { 0 });
        let bottom = rect.bottom-(if table.totals_row { 1 } else { 0 });
        if first <= top && after > bottom { return "use.office.spreadsheet_table_deleted"; }
    } else if first <= rect.left && after > rect.right { return "use.office.spreadsheet_table_deleted"; }
    return "";
}

fn inserted_table_columns(table: const ooxml::Table&, count: i64, prefix: const u8[:],
                          headers: ImportTable&, out: u8[>..]&) -> bool {
    var maximum = 0;
    var names: u8[>..] = [0];
    for column,i in table.columns {
        let id,valid = parse_int(table.pool[column.id_start..column.end]);
        if !valid || id < 1 || id > 4294967295 { return false; }
        maximum = max(maximum,id);
        names.append(formula::lower_ascii(ooxml::table_column(table,i))[..]);
        names.push(0);
    }
    var suffix = maximum;
    for i in count {
        let id = maximum+i+1;
        if id > 4294967295 { return false; }
        suffix++;
        while find(names[..],str("\x00column",suffix,"\x00")[..]) >= 0 { suffix++; }
        let start = headers.bytes.len;
        format(headers.bytes,"Column",suffix);
        headers.fields.push(ImportField { start:start, end:headers.bytes.len, .. });
        format(out,"<",prefix,"tableColumn id=\"",id,"\" name=\"Column",suffix,"\"/>");
    }
    headers.width = count;
    headers.ends.push(count);
    return true;
}

// An explicit structured reference to a removed column must not silently
// acquire the identity of its former neighbor.
fn reject_removed_column_refs(stage: const opc::Book&, sheets: const ooxml::SheetList&, sheet: i64,
                              part: const u8[:], table: const ooxml::Table&, first: i64, after: i64) -> const u8[:] {
    var input = TableEdit { sheet_id:sheet, .. };
    input.part.append(ooxml::sheet_part(sheets,sheet));
    input.sheet.append(ooxml::sheet_name(sheets,sheet));
    input.table_part.append(part);
    var plan = TableRefPlan { .. };
    var retained = ooxml::Table { .. };
    retained.name.append(table.name[..]);
    retained.display_name.append(table.display_name[..]);
    retained.rect = table.rect;
    retained.header_row = table.header_row;
    retained.totals_row = table.totals_row;
    for i in table.columns.len {
        let name = if i >= first && i < after { "" } else { ooxml::table_column(table,i) };
        ooxml::append_table_column(retained,name);
    }
    if !prepare_table_refs(table,retained,plan) { return ""; }
    retained.columns.clear();
    var check = opc::Book { .. };
    opc::clone_book(stage,check);
    for item,i in stage.parts {
        if item.deleted { continue; }
        let key = opc::name(stage,i);
        let kind = sheet_formula_part(key);
        if kind == 0 { continue; }
        let issue = rewrite_table_part(check,key,kind,input,table.rect,retained,plan);
        if issue.len > 0 { return issue; }
    }
    return "";
}

fn shift_table_columns(stage: opc::Book&, sheets: const ooxml::SheetList&, sheet: i64, part: const u8[:],
                       table: const ooxml::Table&, edit: AxisShift, src: const u8[:], out: u8[>..]&) -> const u8[:] {
    let left = table.rect.left+1;
    let width = table.columns.len;
    let offset = edit.start-left;
    let first = max(0,offset);
    let after = min(width,offset+edit.count);
    if edit.rows || (edit.insert && (offset <= 0 || offset >= width)) || (!edit.insert && after <= first) {
        out.append(src);
        return "";
    }
    var groups: xml_dom::Span[>..] = [];
    var columns: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"tableColumns",2,groups) || groups.len != 1 ||
       !xml_dom::find_spans_at_depth(src,"tableColumn",3,columns) || columns.len != width { return TABLE_INVALID; }
    let group = groups[0];
    if columns[0].start < group.inner_start || columns[width-1].end > group.inner_end { return TABLE_INVALID; }
    let count = if edit.insert { width+edit.count } else { width-(after-first) };
    if count <= 0 { return "use.office.spreadsheet_table_deleted"; }
    var opening = str(src[group.start..group.inner_start]);
    structure_field(opening,"count",str(count)[..]);
    out.append(src[..group.start]);
    out.append(opening[..]);
    if edit.insert {
        let at = columns[first].start;
        out.append(src[group.inner_start..at]);
        var headers = ImportTable { text_only:true, .. };
        let ns = xml_dom::tag_prefix(src[group.start..]);
        if !inserted_table_columns(table,edit.count,ns,headers,out) { return TABLE_INVALID; }
        out.append(src[at..]);
        if table.header_row {
            let owner = ooxml::sheet_part(sheets,sheet);
            var area: u8[>..] = [];
            let issue = write_table(stage,owner,table.rect.top,edit.start-1,false,headers,area);
            if issue.len > 0 { return issue; }
        }
    } else {
        let error = reject_removed_column_refs(stage,sheets,sheet,part,table,first,after);
        if error.len > 0 { return error; }
        var cursor = group.inner_start;
        for i in first..after {
            out.append(src[cursor..columns[i].start]);
            cursor = columns[i].end;
        }
        out.append(src[cursor..]);
    }
    return "";
}

fn shift_table_part(book: const opc::Book&, stage: opc::Book&, sheets: const ooxml::SheetList&, selected: i64,
                    path: const u8[:], own: bool, edit: AxisShift) -> const u8[:] {
    let src = opc::read(book,path);
    var table = ooxml::Table { .. };
    var filter = ooxml::AutoFilter { .. };
    if own {
        if !ooxml::read_table(src,table,filter) { return TABLE_INVALID; }
        let guard_error = protect_table_edges(table,edit);
        if guard_error.len > 0 { return guard_error; }
    }
    var shifted: u8[>..] = [];
    let problem = shift_xml(src,ooxml::sheet_name(sheets,selected),edit,TABLE_LIST_PART,own,selected,shifted);
    if problem.len > 0 { return problem; }
    var out: u8[>..] = [];
    if own {
        let issue = shift_table_columns(stage,sheets,selected,path,table,edit,shifted[..],out);
        if issue.len > 0 { return issue; }
        var updated = ooxml::Table { .. };
        var criteria = ooxml::AutoFilter { .. };
        if !ooxml::read_table(out[..],updated,criteria) { return TABLE_INVALID; }
        if criteria.refs.len > 0 && ooxml::validate_filter(criteria).len > 0 { return TABLE_INVALID; }
    } else { out.append(shifted[..]); }
    if out[..] != src && !opc::set_part(stage,path,out[..]) { return TABLE_INVALID; }
    return "";
}
