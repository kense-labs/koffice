// Table and AutoFilter ranges stay fixed during a row permutation. Only the
// complete data rectangle can move, with the header excluded exactly once.
namespace xlsx_ops;
import std;
import encoding.xml;
import koffice_opc;
import koffice_docx;
import koffice_xml;
import .sort;
import .tables;

fn covers_sort_data(requested: ooxml::CellRect, header: bool, area: ooxml::CellRect, has_header: bool) -> bool {
    if header == has_header && ooxml::same_rect(requested,area) { return true; }
    if header || !has_header { return false; }
    var data = area;
    data.top++;
    return ooxml::same_rect(requested,data);
}

fn sort_geometry(book: const opc::Book&, part: const u8[:], plan: const SortPlan&, insert: i64&) -> const u8[:] {
    let area = ooxml::CellRect { top:plan.top,left:plan.left,bottom:plan.bottom,right:plan.right };
    var parts = ooxml::TableParts { .. };
    if !ooxml::read_table_parts(book,part,parts) { return TABLE_INVALID; }
    for i in parts.items.len {
        var table = ooxml::Table { .. };
        var embedded = ooxml::AutoFilter { .. };
        if !ooxml::read_table(opc::read(book,ooxml::table_part(parts,i)),table,embedded) { return TABLE_INVALID; }
        if !ooxml::overlaps(area,table.rect) { continue; }
        if !table.mutable || table.unknown { return "use.office.spreadsheet_sort_table_unsupported"; }
        if table.totals_row { return "use.office.spreadsheet_sort_table_totals_unsupported"; }
        if !covers_sort_data(area,plan.header,table.rect,table.header_row) {
            return "use.office.spreadsheet_sort_table_partial";
        }
    }
    let src = opc::read(book,part);
    var filter = ooxml::AutoFilter { .. };
    if !ooxml::read_filter(src,filter) { return ooxml::FILTER_INVALID; }
    if filter.refs.len > 0 {
        var refs = ooxml::CellRect { .. };
        if !ooxml::parse_rect(filter.refs[..],refs) { return ooxml::FILTER_INVALID; }
        if ooxml::overlaps(area,refs) {
            if !filter.mutable || filter.unknown { return "use.office.spreadsheet_sort_filter_unsupported"; }
            if !covers_sort_data(area,plan.header,refs,true) { return "use.office.spreadsheet_sort_filter_partial"; }
        }
        insert = filter.span.end;
    }
    var merges: ooxml::CellRect[>..] = [];
    if !ooxml::read_merges(src,merges) { return SORT_INVALID; }
    for rect in merges {
        if ooxml::overlaps(area,rect) { return "use.office.spreadsheet_sort_merge_overlap"; }
    }
    return "";
}

// Check formula-bearing table parts as well as cell formulas. Permuting a
// different worksheet can invalidate their references, even across sheets.
fn sort_formula_boundary(book: const opc::Book&) -> const u8[:] {
    for entry,i in book.parts {
        if entry.deleted { continue; }
        let name = opc::name(book,i);
        if !ends_with(name,".xml") || !(starts_with(name,"xl/worksheets/") || starts_with(name,"xl/tables/")) { continue; }
        let src = opc::read(book,name);
        var parser = xml::parser_new(src);
        loop {
            let token = xml::next_token(parser);
            if token.kind == xml::TOK_ERR { return SORT_INVALID; }
            if token.kind == xml::TOK_EOF { break; }
            if token.kind != xml::TOK_START_ELEM && token.kind != xml::TOK_SELF_CLOSE { continue; }
            let tag = xml_dom::local_name(src[token.name_start..token.name_start+token.name_len]);
            if tag == "f" || tag == "calculatedColumnFormula" || tag == "totalsRowFormula" {
                return "use.office.spreadsheet_sort_formula_unsupported";
            }
        }
    }
    return "";
}
