// DrawingML permits either explicit hMerge/vMerge continuation cells or
// compact rows that omit covered positions. Both share one bounded grid.
namespace ooxml;
import std;
import koffice_xml;

const SLIDE_GRID_LIMIT: i64 = 1000000;

struct SlideGridCell {
    start: i64 = 0,
    end: i64 = 0,
    row: i64 = 0,
    ordinal: i64 = 0,
    column: i64 = 0,
    width: i64 = 1,
    height: i64 = 1,
    horizontal: bool = false,
    vertical: bool = false,
    anchor: i64 = -1,
}

struct SlideGridRow {
    first: i64 = 0,
    count: i64 = 0,
    explicit_cells: bool = false,
}

root struct SlideGrid {
    columns: i64 = 0,
    rows: SlideGridRow[>..] = [],
    cells: SlideGridCell[>..] = [],
    widths: u8[>..] = [],
}

fn grid_flag(raw: const u8[:], flag: bool&) -> bool {
    flag = raw == "1" || raw == "true" || raw == "on";
    return flag || raw == "0" || raw == "false" || raw == "off";
}

fn read_slide_grid(table: const u8[:], grid: SlideGrid&) -> bool {
    let columns = view_first(table,"tblGrid");
    var spans: xml_dom::Span[>..] = [];
    if columns.len > 0 {
        if !xml_dom::find_spans_at_depth(columns,"gridCol",2,spans) || spans.len > SLIDE_GRID_LIMIT { return false; }
        for span,i in spans {
            if i > 0 { grid.widths.push(','); }
            grid.widths.append(view_attr(columns[span.start..span.end],"w","0")[..]);
        }
        grid.columns = spans.len;
    }
    let infer = grid.columns == 0;
    if !xml_dom::find_spans_at_depth(table,"tr",2,spans) || spans.len > SLIDE_GRID_LIMIT { return false; }
    var cells: xml_dom::Span[>..] = [];
    for span,r in spans {
        let row = table[span.start..span.end];
        if !xml_dom::find_spans_at_depth(row,"tc",2,cells) || grid.cells.len+cells.len > SLIDE_GRID_LIMIT { return false; }
        var info = SlideGridRow { first:grid.cells.len, count:cells.len, .. };
        var compact = 0;
        var explicit_width = 0;
        for child,j in cells {
            let cell = row[child.start..child.end];
            let width,w = parse_int(view_attr(cell,"gridSpan","1")[..]);
            let height,h = parse_int(view_attr(cell,"rowSpan","1")[..]);
            if !w || !h || width < 1 || width > SLIDE_GRID_LIMIT || height < 1 || height > spans.len-r { return false; }
            var value = SlideGridCell { start:span.start+child.start,end:span.start+child.end,
                                        row:r+1,ordinal:j+1,width:width,height:height,.. };
            if !grid_flag(view_attr(cell,"hMerge","0")[..],value.horizontal) ||
               !grid_flag(view_attr(cell,"vMerge","0")[..],value.vertical) { return false; }
            if value.horizontal || value.vertical {
                if width != 1 || height != 1 { return false; }
                info.explicit_cells = true;
            }
            grid.cells.push(value);
            compact += width;
            if explicit_width < j+width { explicit_width = j+width; }
        }
        let needed = if info.explicit_cells { explicit_width } else { compact };
        if infer && needed > grid.columns { grid.columns = needed; }
        grid.rows.push(info);
    }
    if grid.columns > SLIDE_GRID_LIMIT || grid.columns*grid.rows.len > SLIDE_GRID_LIMIT { return false; }
    var occupied: i64[>..] = [];
    for i in grid.columns*grid.rows.len { occupied.push(-1); }
    for row,r in grid.rows {
        var column = 0;
        for j in row.count {
            let index = row.first+j;
            let item = grid.cells[index];
            let offset = r*grid.columns;
            if row.explicit_cells { column = j; }
            else {
                while column < grid.columns && occupied[offset+column] >= 0 { column++; }
            }
            if column+item.width > grid.columns { return false; }
            grid.cells[index].column = column+1;
            if item.horizontal || item.vertical {
                let anchor = occupied[offset+column];
                if anchor < 0 { return false; }
                let origin = grid.cells[anchor];
                if item.horizontal != (column+1 > origin.column) || item.vertical != (r+1 > origin.row) { return false; }
                grid.cells[index].anchor = anchor;
            } else {
                for dy in item.height {
                    for dx in item.width {
                        let slot = offset+dy*grid.columns+column+dx;
                        if occupied[slot] >= 0 { return false; }
                        occupied[slot] = index;
                    }
                }
            }
            column += item.width;
        }
    }
    return true;
}
