// Physical paths index cells in XML order. The logical grid is computed
// separately because merged rows may omit covered cells.
namespace ooxml;
import std;
import koffice_xml;
import koffice_opc;
import .slide_tables_grid;
import .slide_tables_nodes;

const SLIDE_TABLE_WIDTH: i64 = 8229600;

fn slide_column_width(columns: i64, index: i64) -> i64 {
    if columns < 1 || index < 0 || index >= columns { return 0; }
    return SLIDE_TABLE_WIDTH/columns + (if index+1 == columns { SLIDE_TABLE_WIDTH%columns } else { 0 });
}

struct SlideTablePath {
    slide: i64 = 0,
    table: i64 = 0,
    row: i64 = 0,
    cell: i64 = 0,
    col: i64 = 0,
}

fn slide_table_ordinal(segment: const u8[:], prefix: const u8[:]) -> i64 {
    let value = parse_one_based_index(segment,prefix);
    if value < 1 || segment != str(prefix,value,"]")[..] { return 0; }
    return value;
}

fn slide_table_path(path: const u8[:], item: SlideTablePath&) -> bool {
    if !starts_with(path,"/slide[") { return false; }
    var value = SlideTablePath { .. };
    var depth = 0;
    for segment in split(path[1..],'/') {
        depth++;
        if depth == 1 { value.slide = slide_table_ordinal(segment,"slide["); }
        else if depth == 2 { value.table = slide_table_ordinal(segment,"table["); }
        else if depth == 3 {
            value.row = slide_table_ordinal(segment,"tr[");
            value.col = slide_table_ordinal(segment,"col[");
            if value.row == 0 && value.col == 0 { return false; }
        } else if depth == 4 && value.row > 0 {
            value.cell = slide_table_ordinal(segment,"tc[");
            if value.cell == 0 { return false; }
        } else { return false; }
    }
    if value.slide == 0 || value.table == 0 || ends_with(path,"/") { return false; }
    item = value;
    return true;
}

fn slide_frame_table(frame: const u8[:]) -> const u8[:] {
    let data = view_first(view_first(frame,"graphic"),"graphicData");
    return view_first(data,"tbl");
}

fn slide_table_frames(src: const u8[:], frames: xml_dom::Span[>..]&) -> bool {
    frames.clear();
    var all: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"graphicFrame",4,all) { return false; }
    for span in all {
        if slide_frame_table(src[span.start..span.end]).len > 0 { frames.push(span); }
    }
    return true;
}
