// Typed frozen panes and delimited imports use the same ordered view edit.
namespace xlsx_ops;
import std;
import koffice_docx;
import koffice_formula;
import koffice_opc;
import koffice_xml;
import .ops;
import .sheet_io;

fn freeze(book: opc::Book&, sheet: const u8[:], rows: i64, cols: i64, top: const u8[:], remove: bool,
          path: u8[>..]&) -> const u8[:] {
    if opc::detect_kind(book) != opc::KIND_SPREADSHEET { return "use.office.mutation_type_unsupported"; }
    if sheet.len < 2 || sheet[0] != '/' || find(sheet[1..],"/") >= 0 { return "use.office.mutation_path_unsupported"; }
    var part: u8[>..] = [];
    let index = find_sheet_part(book,sheet,part);
    if index < 0 { return "use.office.node_not_found"; }
    var sheets = ooxml::SheetList { .. };
    if !ooxml::list_sheets(book,sheets) { return ooxml::FREEZE_INVALID; }
    var normalized: u8[>..] = [];
    if !remove {
        if rows == 0 && cols == 0 { return "use.office.spreadsheet_freeze_empty"; }
        if rows < 0 || rows >= 1048576 { return "use.office.spreadsheet_freeze_row_limit"; }
        if cols < 0 || cols >= 16384 { return "use.office.spreadsheet_freeze_column_limit"; }
        let row,col,ok = formula::parse_a1(top);
        if !ok { return "use.office.spreadsheet_freeze_cell_invalid"; }
        if row < rows || col < cols { return "use.office.spreadsheet_freeze_geometry_invalid"; }
        make_a1(row,col,normalized);
    }
    var out: u8[>..] = [];
    let issue = edit_frozen_view(opc::read(book,part[..]),rows,cols,normalized[..],remove,out);
    if issue.len > 0 { return issue; }
    if !xml_dom::validate(out[..]) || !opc::set_part(book,part[..],out[..]) { return ooxml::FREEZE_INVALID; }
    format(path,"/",ooxml::sheet_name(sheets,index),"/freeze");
    return "";
}

fn edit_frozen_view(src: const u8[:], rows: i64, cols: i64, cell: const u8[:], remove: bool, out: u8[>..]&) -> const u8[:] {
    var view = ooxml::SheetView { .. };
    let issue = ooxml::sheet_view(src,view);
    if issue.len > 0 { return issue; }
    if remove {
        if view.pane.end == 0 { return "use.office.node_not_found"; }
        xml_dom::replace_span(src,view.pane,"",out);
        return "";
    }
    let ns = xml_dom::tag_prefix(src[view.root.start..view.root.end]);
    let active = if cols == 0 { "bottomLeft" } else if rows == 0 { "topRight" } else { "bottomRight" };
    var pane = str("<",ns,"pane");
    if cols > 0 { format(pane," xSplit=\"",cols,"\""); }
    if rows > 0 { format(pane," ySplit=\"",rows,"\""); }
    format(pane," topLeftCell=\"",cell,"\" activePane=\"",active,"\" state=\"frozen\"/>");
    if view.pane.end > 0 {
        xml_dom::replace_span(src,view.pane,pane[..],out);
    } else if view.active.end > 0 {
        xlsx_io::insert_child(src,view.active,view.active.inner_start,pane[..],out);
    } else {
        let item = str("<",ns,"sheetView workbookViewId=\"0\">",pane[..],"</",ns,"sheetView>");
        if view.views.end > 0 {
            xlsx_io::insert_child(src,view.views,view.views.inner_end,item[..],out);
        } else {
            var spans: xml_dom::Span[>..] = [];
            if !xml_dom::find_spans_at_depth(src,"sheetData",2,spans) || spans.len != 1 { return ooxml::FREEZE_INVALID; }
            var pos = spans[0].start;
            for tag in split("sheetFormatPr cols",' ') {
                if !xml_dom::find_spans_at_depth(src,tag,2,spans) { return ooxml::FREEZE_INVALID; }
                if spans.len > 0 { pos = min(pos,spans[0].start); }
            }
            format(out,src[..pos],"<",ns,"sheetViews>",item[..],"</",ns,"sheetViews>",src[pos..]);
        }
    }
    return "";
}
