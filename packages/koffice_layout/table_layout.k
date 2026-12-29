// Pure-K Table Grid Layout & Cross-Page Repeating Header Solver (Layer 1 Pure).
// Computes column widths (fixed + proportional), merged cell spans (colSpan/rowSpan),
// vertical alignment, and cross-page row splitting for Word/PPTX tables.
namespace layout;
import std;
import math;

const MAX_TABLE_COLS: i64 = 64;
const MAX_TABLE_ROWS: i64 = 10000;

const VALIGN_TOP: i64 = 0;
const VALIGN_MIDDLE: i64 = 1;
const VALIGN_BOTTOM: i64 = 2;

struct TableColumnSpec {
    fixed_width: f64 = 0.0, // > 0 means explicit fixed width
    min_width: f64 = 16.0,
    weight: f64 = 1.0,      // used for auto-sized columns
}

struct TableCellInput {
    row: i64 = 0,
    col: i64 = 0,
    col_span: i64 = 1,
    row_span: i64 = 1,
    content_height: f64 = 0.0,
    valign: i64 = VALIGN_TOP,
}

struct TableCellBox {
    row: i64 = 0,
    col: i64 = 0,
    col_span: i64 = 1,
    row_span: i64 = 1,
    page_index: i64 = 0,
    x: f64 = 0.0,
    y: f64 = 0.0,
    width: f64 = 0.0,
    height: f64 = 0.0,
    content_y_offset: f64 = 0.0,
    repeated_header: bool = false,
}

root struct TableLayoutResult {
    col_widths: f64[>..] = [],
    page_count: i64 = 0,
    boxes: TableCellBox[>..] = [],
}

// Provably bounded column count guard for tables (1..64 columns).
fn table_col_count_ok(cols: i64) -> bool
    ensures bounded: result == (cols >= 1 && cols <= 64)
{
    return cols >= 1 && cols <= MAX_TABLE_COLS;
}

// Provably safe column span guard preventing out-of-grid or overflowing cell spans.
fn table_span_ok(col: i64, col_span: i64, total_cols: i64) -> bool
    ensures valid: !result || (total_cols >= 1 && total_cols <= 64 && col >= 0 && col < total_cols && col_span >= 1 && col_span <= total_cols - col)
    ensures rejects: total_cols < 1 || total_cols > 64 || col < 0 || col >= total_cols || col_span < 1 || col_span > total_cols - col || result
{
    return total_cols >= 1 && total_cols <= MAX_TABLE_COLS && col >= 0 && col < total_cols && col_span >= 1 && col_span <= total_cols - col;
}

// Provably non-negative vertical alignment offset inside a cell box.
fn cell_valign_offset(box_h: i64, content_h: i64, valign: i64) -> i64
    requires valid: box_h >= 0 && content_h >= 0 && box_h <= 100000 && content_h <= 100000 && valign >= 0 && valign <= 2
    ensures non_negative: result >= 0
    ensures fits_box: content_h > box_h || result + content_h <= box_h
    ensures top_zero: valign != 0 || result == 0
    ensures overflow_zero: content_h <= box_h || result == 0
{
    if content_h >= box_h || valign == VALIGN_TOP { return 0; }
    let slack = box_h - content_h;
    if valign == VALIGN_MIDDLE { return slack / 2; }
    return slack;
}

// Solve table column widths so fixed columns are honored and auto columns split remaining width.
fn solve_column_widths(total_width: f64, cols: const TableColumnSpec[:], out: f64[>..]&) -> bool {
    out.clear();
    if !is_finite(total_width) || total_width <= 0.0 || !table_col_count_ok(cols.len) { return false; }

    var fixed_sum: f64 = 0.0;
    var auto_weight_sum: f64 = 0.0;
    var auto_count: i64 = 0;
    for c in cols {
        if !is_finite(c.fixed_width) || c.fixed_width < 0.0 || !is_finite(c.min_width) || c.min_width < 0.0 ||
           !is_finite(c.weight) || c.weight < 0.0 { return false; }
        if c.fixed_width > 0.0 {
            fixed_sum += c.fixed_width;
        } else {
            auto_count++;
            auto_weight_sum += if c.weight > 0.0 { c.weight } else { 1.0 };
        }
    }

    if auto_count == 0 {
        // All fixed: scale proportionally if total differs from fixed_sum when fixed_sum > total_width
        let scale = if fixed_sum > total_width && fixed_sum > 0.0 { total_width / fixed_sum } else { 1.0 };
        for c in cols { out.push(c.fixed_width * scale); }
        return true;
    }

    if fixed_sum >= total_width {
        // Compress fixed + reserve minimum for auto columns proportionally
        var raw_sum = fixed_sum;
        for c in cols {
            if c.fixed_width == 0.0 { raw_sum += max(1.0, c.min_width); }
        }
        let scale = total_width / max(1.0, raw_sum);
        for c in cols {
            let base = if c.fixed_width > 0.0 { c.fixed_width } else { max(1.0, c.min_width) };
            out.push(base * scale);
        }
        return true;
    }

    let remaining = total_width - fixed_sum;
    for c in cols {
        if c.fixed_width > 0.0 {
            out.push(c.fixed_width);
        } else {
            let w = if c.weight > 0.0 { c.weight } else { 1.0 };
            out.push(remaining * w / auto_weight_sum);
        }
    }
    return true;
}

// Lay out a table across pages with repeating header rows, merged spans, and vertical alignment.
fn layout_table(
    total_width: f64,
    page_avail_h: f64,
    start_y: f64,
    repeat_header_rows: i64,
    cols: const TableColumnSpec[:],
    row_heights: const f64[:],
    cells: const TableCellInput[:],
    out: TableLayoutResult&
) -> bool {
    out.col_widths.clear();
    out.boxes.clear();
    out.page_count = 0;
    if !is_finite(page_avail_h) || page_avail_h <= 0.0 || !is_finite(start_y) || start_y < 0.0 { return false; }
    if row_heights.len == 0 || row_heights.len > MAX_TABLE_ROWS { return false; }
    if repeat_header_rows < 0 || repeat_header_rows >= row_heights.len { return false; }
    if !solve_column_widths(total_width, cols, out.col_widths) { return false; }

    var col_x: f64[>..] = [];
    var acc_x: f64 = 0.0;
    for w in out.col_widths {
        col_x.push(acc_x);
        acc_x += w;
    }

    for rh in row_heights {
        if !is_finite(rh) || rh < 0.0 { return false; }
    }

    var header_h: f64 = 0.0;
    for r in repeat_header_rows { header_h += row_heights[r]; }

    // Assign each row to a page and y-offset, duplicating header rows at the top of continuation pages
    var row_page: i64[>..] = [];
    var row_y: f64[>..] = [];
    var cur_page: i64 = 0;
    var cur_y: f64 = start_y;
    var cont_pages: i64[>..] = [];

    for r in row_heights.len {
        let rh = row_heights[r];
        if cur_y + rh > page_avail_h && (cur_y > 0.0) {
            cur_page++;
            cur_y = 0.0;
            if repeat_header_rows > 0 && r >= repeat_header_rows && header_h < page_avail_h {
                cont_pages.push(cur_page);
                cur_y = header_h;
            }
        }
        row_page.push(cur_page);
        row_y.push(cur_y);
        cur_y += rh;
    }
    out.page_count = cur_page + 1;

    // Emit placed original cells first (preserving 1:1 index order with input cells)
    for cell in cells {
        if !table_span_ok(cell.col, cell.col_span, cols.len) { return false; }
        if cell.row < 0 || cell.row_span < 1 || cell.row + cell.row_span > row_heights.len { return false; }
        if !is_finite(cell.content_height) || cell.content_height < 0.0 { return false; }
        let valign = if cell.valign >= 0 && cell.valign <= 2 { cell.valign } else { VALIGN_TOP };

        var bw: f64 = 0.0;
        for c in cell.col..cell.col + cell.col_span { bw += out.col_widths[c]; }
        var bh: f64 = 0.0;
        let p0 = row_page[cell.row];
        for r in cell.row..cell.row + cell.row_span {
            if row_page[r] == p0 { bh += row_heights[r]; }
        }
        let voff = cell_valign_offset(bh as i64, cell.content_height as i64, valign) as f64;
        out.boxes.push(TableCellBox {
            row: cell.row,
            col: cell.col,
            col_span: cell.col_span,
            row_span: cell.row_span,
            page_index: p0,
            x: col_x[cell.col],
            y: row_y[cell.row],
            width: bw,
            height: bh,
            content_y_offset: voff,
            repeated_header: false,
        });
    }

    // Duplicate repeating header cells on every continuation page
    for cell in cells {
        if cell.row < repeat_header_rows && cell.row + cell.row_span <= repeat_header_rows {
            let valign = if cell.valign >= 0 && cell.valign <= 2 { cell.valign } else { VALIGN_TOP };
            var bw: f64 = 0.0;
            for c in cell.col..cell.col + cell.col_span { bw += out.col_widths[c]; }
            var hy: f64 = 0.0;
            for r in cell.row { hy += row_heights[r]; }
            var hbh: f64 = 0.0;
            for r in cell.row..cell.row + cell.row_span { hbh += row_heights[r]; }
            let hvoff = cell_valign_offset(hbh as i64, cell.content_height as i64, valign) as f64;
            for cp in cont_pages {
                out.boxes.push(TableCellBox {
                    row: cell.row,
                    col: cell.col,
                    col_span: cell.col_span,
                    row_span: cell.row_span,
                    page_index: cp,
                    x: col_x[cell.col],
                    y: hy,
                    width: bw,
                    height: hbh,
                    content_y_offset: hvoff,
                    repeated_header: true,
                });
            }
        }
    }
    return true;
}
