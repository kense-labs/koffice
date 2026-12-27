// Visible bands are shared by the desktop grid, selection and host hit tests.
namespace koffice_surface;
import std;
import kgpui;
import koffice_xlsx;
import koffice_formula;
import .spreadsheet_surface;

struct GridBand {
    index: i64,
    pos: i64,
    size: i64,
}

struct SheetOrigin {
    row: i64 = -1,
    col: i64 = -1,
    through_col: i64 = -1,
}

struct GridAxis {
    sheet: i64,
    limit: i64,
    pitch: i64,
    zoom: i64,
    frozen: i64,
    first: i64,
    start: i64,
    end: i64,
}

fn sheet_axes(lo: kgpui_layout::ChromeLayout, model: const xlsx::SpreadsheetModel&, zoom: i64,
    origin: SheetOrigin) -> GridAxis, GridAxis {
    let sheet = model.active_sheet;
    var pane = xlsx::GridPane { .. };
    if sheet >= 0 && sheet < model.grid_panes.len { pane = model.grid_panes[sheet]; }
    let y = GridAxis { sheet:sheet, limit:formula::MAX_ROWS, pitch:CELL_HEIGHT, zoom:zoom, frozen:pane.rows,
        first:if origin.row < 0 { pane.first_row } else { max(pane.rows,origin.row) },
        start:grid_first_row(lo), end:lo.status_bar.y-SHEET_BAR_HEIGHT };
    let x = GridAxis { sheet:sheet, limit:formula::MAX_COLS, pitch:CELL_WIDTH, zoom:zoom, frozen:pane.cols,
        first:if origin.col < 0 { pane.first_col } else { max(pane.cols,origin.col) },
        start:GRID_LEFT, end:lo.viewport.w };
    return y,x;
}

// Jump directly across hidden intervals. The caller never walks from the
// beginning of a worksheet to reach a distant selection.
fn visible_band(axis: GridAxis, rules: const xlsx::SheetDimension[:], from: i64, direction: i64) -> i64, i64 {
    var index = from;
    while index >= 0 && index < axis.limit {
        var low = 0;
        var high = rules.len;
        while low < high {
            let mid = (low+high)/2;
            let rule = rules[mid];
            if rule.sheet < axis.sheet || (rule.sheet == axis.sheet && rule.after <= index) { low = mid+1; }
            else { high = mid; }
        }
        var pitch = axis.pitch;
        if low < rules.len && rules[low].sheet == axis.sheet && rules[low].first <= index {
            let rule = rules[low];
            if rule.pitch == 0 {
                index = if direction > 0 { rule.after } else { rule.first-1 };
                continue;
            }
            pitch = rule.pitch;
        }
        return index,max(1,(pitch*axis.zoom+50)/100);
    }
    return -1,0;
}

// A direct address may intentionally refer to a hidden cell. On the next
// arrow, normalize both axes, including the coordinate that did not move.
fn navigation_index(axis: GridAxis, rules: const xlsx::SheetDimension[:], current: i64, step: i64) -> i64 {
    let direction = if step < 0 { -1 } else { 1 };
    let hit,_ = visible_band(axis,rules,current+step,direction);
    if hit >= 0 { return hit; }
    let previous,_ = visible_band(axis,rules,current,-direction);
    return previous;
}

fn initial_grid_index(axis: GridAxis, rules: const xlsx::SheetDimension[:]) -> i64 {
    let hit,_ = visible_band(axis,rules,0,1);
    if hit >= axis.frozen && hit < axis.first {
        let next,_ = visible_band(axis,rules,axis.first,1);
        return next;
    }
    return hit;
}

fn grid_axis(axis: GridAxis, rules: const xlsx::SheetDimension[:], bands: GridBand[>..]&) {
    bands.clear();
    var pos = axis.start;
    var index = 0;
    while pos < axis.end {
        let hit,size = visible_band(axis,rules,index,1);
        if hit < 0 { break; }
        if hit >= axis.frozen && hit < axis.first { index = axis.first; continue; }
        bands.push(GridBand { index:hit,pos:pos,size:size });
        index = hit+1;
        pos += size;
    }
}

fn reveal_band(axis: GridAxis, rules: const xlsx::SheetDimension[:], target: i64) -> i64 {
    if target < axis.frozen { return axis.first; }
    let dest,size = visible_band(axis,rules,target,1);
    if dest != target { return axis.first; }
    if dest <= axis.first { return dest; }
    var room = axis.end-axis.start-size;
    var index = 0;
    while index < axis.frozen && room > 0 {
        let hit,pixels = visible_band(axis,rules,index,1);
        if hit < 0 || hit >= axis.frozen { break; }
        room -= pixels;
        index = hit+1;
    }
    // Backfill only the viewport, without moving a cell that's already visible.
    var first = dest;
    while first > axis.first && room > 0 {
        let prev,pixels = visible_band(axis,rules,first-1,-1);
        if prev < axis.first { return axis.first; }
        if pixels > room { break; }
        room -= pixels;
        first = prev;
    }
    return first;
}

fn scroll_bands(axis: GridAxis, rules: const xlsx::SheetDimension[:], delta: i64) -> i64 {
    let direction = if delta < 0 { 1 } else { -1 };
    var remaining = abs(clamp(delta,-4096,4096));
    let start,_ = visible_band(axis,rules,axis.first,1);
    if start < 0 { return axis.first; }
    var first = start;
    while remaining > 0 {
        let hit,pixels = visible_band(axis,rules,first+direction,direction);
        if hit < axis.frozen { break; }
        first = hit;
        remaining -= pixels;
    }
    // Don't scroll the final visible cell past the far edge of the viewport.
    if direction > 0 {
        let end,_ = visible_band(axis,rules,axis.limit-1,-1);
        if end >= axis.frozen { first = min(first,reveal_band(axis,rules,end)); }
    }
    return first;
}

fn grid_layout_at(lo: kgpui_layout::ChromeLayout, model: const xlsx::SpreadsheetModel&, calc: const formula::Workbook&,
    zoom: i64, origin: SheetOrigin, rows: GridBand[>..]&, cols: GridBand[>..]&) {
    let y,x = sheet_axes(lo,model,zoom,origin);
    let sheet = model.active_sheet;
    var extent = max(GRID_MIN_COLS,origin.through_col+1);
    if sheet >= 0 && sheet < model.used_columns.len { extent = max(extent,model.used_columns[sheet]); }
    for i in min(model.measured_cells,calc.cells.len)..calc.cells.len {
        if calc.cells[i].sheet == sheet { extent = max(extent,calc.cells[i].col+1); }
    }
    var horizontal = x;
    if x.first == x.frozen { horizontal.limit = min(x.limit,max(extent,x.frozen+1)); }
    grid_axis(y,model.row_dimensions[..],rows);
    grid_axis(horizontal,model.column_dimensions[..],cols);
}

fn grid_layout(lo: kgpui_layout::ChromeLayout, model: const xlsx::SpreadsheetModel&, calc: const formula::Workbook&,
    zoom: i64, rows: GridBand[>..]&, cols: GridBand[>..]&) {
    grid_layout_at(lo,model,calc,zoom,SheetOrigin { .. },rows,cols);
}

fn grid_band_at(bands: const GridBand[:], index: i64) -> i64 {
    var left = 0;
    var right = bands.len;
    while left < right {
        let mid = (left+right)/2;
        if bands[mid].index < index { left = mid+1; }
        else { right = mid; }
    }
    return left;
}

fn grid_span(bands: const GridBand[:], first: i64, last: i64, origin: i64) -> i64, i64 {
    let begin = grid_band_at(bands,first);
    let end = grid_band_at(bands,last+1);
    if begin == bands.len {
        if begin == 0 { return origin,0; }
        let prev = bands[begin-1];
        return prev.pos+prev.size,0;
    }
    let pos = bands[begin].pos;
    if end <= begin { return pos,0; }
    return pos,bands[end-1].pos+bands[end-1].size-pos;
}

fn grid_pick(bands: const GridBand[:], pos: i64) -> i64 {
    for band in bands {
        if pos < band.pos { break; }
        if pos < band.pos+band.size { return band.index; }
    }
    return -1;
}

fn grid_hit(lo: kgpui_layout::ChromeLayout, x: i64, y: i64, rows: const GridBand[:], cols: const GridBand[:]) -> i64, i64 {
    if x >= lo.viewport.w || y >= lo.status_bar.y-SHEET_BAR_HEIGHT { return -1,-1; }
    let col = grid_pick(cols,x);
    let row = grid_pick(rows,y);
    if row < 0 || col < 0 { return -1,-1; }
    return row,col;
}
