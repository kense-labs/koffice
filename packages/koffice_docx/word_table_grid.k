// Word paths count physical cells. Logical positions include skipped columns
// and horizontal spans. Vertical continuations must join the preceding row.
namespace ooxml;
import std;
import koffice_xml;
import .word_inline;

const WORD_GRID_LIMIT: i64 = 1000000;
const WORD_GRID_ERROR: const u8[:] = "use.office.word_table_grid_invalid";

struct WordCell {
    offset: i64, row: i64, ordinal: i64, column: i64, width: i64,
    height: i64 = 1, anchor: i64 = -1, vertical: bool = false,
}

fn word_grid_number(props: const u8[:], tag: const u8[:], span: bool) -> i64 {
    let entry = view_first(props,tag);
    if entry.len == 0 { return if span { 1 } else { 0 }; }
    let raw = view_attr(entry,"val",if span { "1" } else { "" });
    let n,ok = parse_int(raw[..]);
    if !ok || n < 0 || n > WORD_GRID_LIMIT || (span && n == 0) { return -1; }
    return n;
}

fn read_word_grid(table: const u8[:], attrs: u8[>..]&, cells: WordCell[>..]&) -> bool {
    var spans: xml_dom::Span[>..] = [];
    let grid = view_first(table,"tblGrid");
    if grid.len > 0 {
        let local = inherit_word_attrs(attrs,grid);
        if !word_children(grid,attrs[..],"gridCol",spans) { return false; }
        restore_word_attrs(attrs,local);
    }
    let columns = if spans.len == 0 { WORD_GRID_LIMIT } else { spans.len };
    if columns > WORD_GRID_LIMIT { return false; }
    var rows: xml_dom::Span[>..] = [];
    if !word_children(table,attrs[..],"tr",rows) { return false; }
    var previous = cells.len;
    for frame,r in rows {
        let row = table[frame.start..frame.end];
        let local = inherit_word_attrs(attrs,row);
        if !word_children(row,attrs[..],"tc",spans) || cells.len+spans.len > WORD_GRID_LIMIT { return false; }
        let props = view_first(row,"trPr");
        let before = word_grid_number(props,"gridBefore",false);
        let after = word_grid_number(props,"gridAfter",false);
        if before < 0 || after < 0 { return false; }
        var column = before+1;
        let first = cells.len;
        for sp,c in spans {
            let tc = view_first(row[sp.start..sp.end],"tcPr");
            let width = word_grid_number(tc,"gridSpan",true);
            if width <= 0 || column+width-1 > columns { return false; }
            var cell = WordCell { offset:frame.start+sp.start,row:r+1,ordinal:c+1,column:column,width:width,.. };
            let merge = view_first(tc,"vMerge");
            if merge.len > 0 {
                let value = view_attr(merge,"val","continue");
                cell.vertical = true;
                if value[..] == "continue" {
                    while previous < first && cells[previous].column < column { previous++; }
                    if previous >= first || !cells[previous].vertical ||
                       cells[previous].column != column || cells[previous].width != width { return false; }
                    cell.anchor = if cells[previous].anchor >= 0 { cells[previous].anchor } else { previous };
                    cells[cell.anchor].height++;
                } else if value[..] != "restart" { return false; }
            }
            cells.push(cell);
            column += width;
        }
        if column-1+after > columns { return false; }
        restore_word_attrs(attrs,local);
        previous = first;
    }
    return true;
}

fn word_cell_format(cells: const WordCell[:], index: i64, path: const u8[:], info: u8[>..]&) {
    var fields = ViewProperties { .. };
    word_cell_fields(cells,index,path,fields);
    for item in fields.fields { format_property(info,item.key[..],field_value(fields,item)); }
    info.push('}');
}

fn word_cell_fields(cells: const WordCell[:], index: i64, path: const u8[:], fields: ViewProperties&) {
    let cell = cells[index];
    view_property(fields,"row",str(cell.row)[..]);
    view_property(fields,"column",str(cell.column)[..]);
    view_property(fields,"rowSpan",str(cell.height)[..]);
    view_property(fields,"columnSpan",str(cell.width)[..]);
    view_property(fields,"mergeAnchor",str(cell.anchor < 0)[..]);
    if cell.anchor >= 0 {
        let origin = cells[cell.anchor];
        let table = path[..rfind(path,"/tr[")];
        view_property(fields,"mergeAnchorPath",str(table,"/tr[",origin.row,"]/tc[",origin.ordinal,"]")[..]);
    }
}
