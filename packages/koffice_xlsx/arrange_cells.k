// Clearing cells keeps row layout, styles on surviving cells and all formulas
// outside the selection. Only wholly contained hyperlinks can be removed.
namespace xlsx_arrange;
import std;
import koffice_opc;
import koffice_docx;
import koffice_formula;
import koffice_xml;
import .arrange;
import .arrange_rows;
import .recalculate_cache;
import .hyperlinks;

fn remove_notes(book: const opc::Book&, stage: opc::Book&, key: const u8[:], sheet: const u8[:],
                area: ooxml::CellRect) -> const u8[:] {
    var notes: u8[>..] = [];
    var rid: u8[>..] = [];
    if !ooxml::annotation_part(book,key,"comments",notes,rid) { return ooxml::ANNOTATION_LINK; }
    if notes.len == 0 { return ""; }
    let src = opc::read(book,notes[..]);
    var records: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"comment",3,records) { return ooxml::ANNOTATION_INVALID; }
    for record in records {
        let addr = ooxml::element_attr(src[record.start..record.end],"ref");
        let row,col,valid = formula::parse_a1(addr[..]);
        if !valid { return ooxml::ANNOTATION_INVALID; }
        if !ooxml::contains_cell(area,row,col) { continue; }
        let target = str("/",sheet,"/",addr[..],"/comment");
        var path: u8[>..] = [];
        let edit = ooxml::CommentEdit { .. };
        let issue = ooxml::edit_comment(stage,"remove",target[..],edit,path);
        if issue.len > 0 { return issue; }
    }
    return "";
}

fn remove_cells(book: const opc::Book&, stage: opc::Book&, key: const u8[:], sheet: const u8[:],
                ref: const u8[:]) -> const u8[:] {
    var area = ooxml::CellRect { .. };
    if !ooxml::parse_rect(ref,area) { return "use.office.spreadsheet_cell_reference_invalid"; }
    if (area.bottom-area.top+1)*(area.right-area.left+1) > 100000 { return "use.office.spreadsheet_range_too_large"; }
    let src = opc::read(book,key);
    if !xlsx_ops::valid_cache_grid(src) { return INVALID; }
    var cells: ooxml::SheetCellRef[>..] = [];
    if !ooxml::sheet_cells(src,cells) { return INVALID; }
    var last = 0;
    var out: u8[>..] = [];
    for cell in cells {
        if !ooxml::contains_cell(area,cell.row,cell.col) { continue; }
        let formula = ooxml::view_first(src[cell.start..cell.end],"f");
        if formula.len > 0 && (ooxml::view_attr(formula,"t","normal")[..] != "normal" ||
           ooxml::view_attr(formula,"ref").len > 0) { return "use.office.spreadsheet_formula_spill_cell_read_only"; }
        out.append(src[last..cell.start]);
        last = cell.end;
    }
    if last == 0 { return MISSING; }
    out.append(src[last..]);
    let issue = commit_grid(stage,key,out);
    if issue.len > 0 { return issue; }
    var links = ooxml::SheetLinks { .. };
    if !ooxml::read_sheet_links(src,links) { return INVALID; }
    for link in links.items {
        let rect = link.rect;
        if !ooxml::overlaps(area,rect) { continue; }
        if !ooxml::contains_cell(area,rect.top,rect.left) || !ooxml::contains_cell(area,rect.bottom,rect.right) {
            return "use.office.hyperlink_range_conflict";
        }
        var path: u8[>..] = [];
        let edit = ooxml::Hyperlink { .. };
        let failure = xlsx_ops::edit_sheet_link(stage,key,sheet,rect,edit,true,path);
        if failure.len > 0 { return failure; }
    }
    return remove_notes(book,stage,key,sheet,area);
}
