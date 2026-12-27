// Resolve dependent parts against the actual worksheet order. Reject a
// structural edit when a mutable part is owned by two different sheets.
namespace xlsx_ops;
import std;
import koffice_docx;
import koffice_opc;
import koffice_xml;
import .structure_drawings;
import .structure_tables;
import .structure_xml;
import .structure_refs;
import .tables_formula;

const RELATION_INVALID: const u8[:] = "use.office.relationships_invalid";

fn shift_owned_parts(book: const opc::Book&, stage: opc::Book&, sheets: const ooxml::SheetList&,
                     selected: i64, edit: AxisShift) -> const u8[:] {
    var owners: i64[>..] = [];
    owners.resize(book.parts.len,-1);
    var tables: bool[>..] = [];
    tables.resize(book.parts.len,false);
    var spans: xml_dom::Span[>..] = [];
    let target = ooxml::sheet_name(sheets,selected);
    for i in sheets.items.len {
        let sheet = ooxml::sheet_part(sheets,i);
        let key = ooxml::table_rel_part(sheet);
        if opc::index(book,key[..]) < 0 { continue; }
        let src = opc::read(book,key[..]);
        if !xml_dom::find_spans_at_depth(src,"Relationship",2,spans) { return RELATION_INVALID; }
        for span in spans {
            let attrs = ooxml::validation_attrs(src[span.start..span.end]);
            let uri = xml_dom::get_attr(attrs,"Type");
            let role = uri[rfind(uri[..],"/")+1..];
            if role == "hyperlink" || role == "image" { continue; }
            if i == selected && role == "pivotTable" { return "use.office.spreadsheet_pivot_structure_unsupported"; }
            if role != "table" && role != "comments" && role != "drawing" && role != "vmlDrawing" {
                if i == selected { return STRUCTURE_UNSUPPORTED; }
                continue;
            }
            if xml_dom::get_attr(attrs,"TargetMode","Internal")[..] != "Internal" { return RELATION_INVALID; }
            let path = ooxml::table_rel_target(sheet,xml_dom::get_attr(attrs,"Target")[..]);
            let index = opc::index(book,path[..]);
            if index < 0 || owners[index] != -1 { return RELATION_INVALID; }
            owners[index] = i;
            if role == "table" { tables[index] = true; continue; }
            if i != selected { continue; }
            let old = opc::read(book,path[..]);
            var result: u8[>..] = [];
            let error = if role == "comments" { shift_xml(old,target,edit,STRUCTURE_COMMENTS,true,selected,result) }
                        else if role == "drawing" { shift_drawing(old,edit,result) }
                        else { shift_vml(old,edit,result) };
            if error.len > 0 { return error; }
            if result[..] != old && (!xml_dom::validate(result[..]) || !opc::set_part(stage,path[..],result[..])) {
                return RELATION_INVALID;
            }
        }
    }
    for item,i in book.parts {
        if item.deleted { continue; }
        let path = opc::name(book,i);
        if tables[i] {
            let issue = shift_table_part(book,stage,sheets,selected,path,owners[i] == selected,edit);
            if issue.len > 0 { return issue; }
            continue;
        }
        if !starts_with(path,"xl/charts/") || !ends_with(path,".xml") { continue; }
        let src = opc::read(book,path);
        var root: u8[>..] = [];
        var ns: u8[>..] = [];
        if !xml_dom::root_info(src,root,ns) { return RELATION_INVALID; }
        if root[..] != "chartSpace" { continue; }
        var chart: u8[>..] = [];
        let issue = shift_xml(src,target,edit,TABLE_CHART_PART,false,selected,chart);
        if issue.len > 0 { return issue; }
        if chart[..] != src && (!opc::set_part(stage,path,chart[..]) || !clear_table_caches(stage,path,true)) {
            return RELATION_INVALID;
        }
    }
    if !edit.insert {
        let owner = ooxml::sheet_part(sheets,selected);
        var links = ooxml::SheetLinks { .. };
        if !ooxml::read_sheet_links(opc::read(book,owner),links) { return RELATION_INVALID; }
        for link in links.items {
            if link.end == link.rid { continue; }
            let from = if edit.rows { link.rect.top } else { link.rect.left };
            let to = if edit.rows { link.rect.bottom } else { link.rect.right };
            if from+1 < edit.start || to+1 >= edit.start+edit.count { continue; }
            let issue = ooxml::remove_hyperlink_rel(stage,owner,links.ids[link.rid..link.end]);
            if issue.len > 0 { return issue; }
        }
    }
    return "";
}
