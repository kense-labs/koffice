// O(viewport) Virtual Viewport Culling for Enterprise Spreadsheets (100k+ rows)
// & Paginated Documents / PDFs (500+ pages). Guarded by Z3-verified bounds contracts.
namespace koffice_surface;
import std;
import koffice_policy;

struct VirtualGridWindow {
    first_row: i64 = 0,
    last_row: i64 = 0,   // exclusive
    first_col: i64 = 0,
    last_col: i64 = 0,   // exclusive
    offset_y_px: i64 = 0,
    offset_x_px: i64 = 0,
    valid: bool = false,
}

struct VirtualPageWindow {
    first_page: i64 = 0,
    last_page: i64 = 0,  // exclusive
    offset_y_px: i64 = 0,
    valid: bool = false,
}

// Compute exact O(1) visible spreadsheet row & column window with overscan padding.
fn compute_virtual_grid_window(
    scroll_y: i64,
    scroll_x: i64,
    viewport_h: i64,
    viewport_w: i64,
    row_h: i64,
    col_w: i64,
    total_rows: i64,
    total_cols: i64,
    overscan: i64
) -> VirtualGridWindow {
    var w = VirtualGridWindow { .. };
    if row_h <= 0 || col_w <= 0 || viewport_h <= 0 || viewport_w <= 0 || total_rows <= 0 || total_cols <= 0 {
        return w;
    }
    let sy = max(0, scroll_y);
    let sx = max(0, scroll_x);
    let ov = max(0, overscan);

    let raw_r0 = sy / row_h;
    let raw_r1 = (sy + viewport_h + row_h - 1) / row_h;
    let r0 = min(total_rows, max(0, raw_r0 - ov));
    let r1 = min(total_rows, max(r0, raw_r1 + ov));

    let raw_c0 = sx / col_w;
    let raw_c1 = (sx + viewport_w + col_w - 1) / col_w;
    let c0 = min(total_cols, max(0, raw_c0 - ov));
    let c1 = min(total_cols, max(c0, raw_c1 + ov));

    if !policy::viewport_window_valid(r0, r1, total_rows) { return w; }
    if !policy::viewport_window_valid(c0, c1, total_cols) { return w; }
    if !policy::virtual_row_bounds_ok(r0, r1 - r0, total_rows) { return w; }

    w.first_row = r0;
    w.last_row = r1;
    w.first_col = c0;
    w.last_col = c1;
    w.offset_y_px = r0 * row_h - sy;
    w.offset_x_px = c0 * col_w - sx;
    w.valid = true;
    return w;
}

// Compute exact O(1) visible page window [first_page, last_page) for 500+ page documents/PDFs.
fn compute_virtual_page_window(
    scroll_y: i64,
    viewport_h: i64,
    page_h: i64,
    page_gap: i64,
    total_pages: i64,
    overscan: i64
) -> VirtualPageWindow {
    var w = VirtualPageWindow { .. };
    let stride = page_h + max(0, page_gap);
    if stride <= 0 || viewport_h <= 0 || total_pages <= 0 { return w; }
    let sy = max(0, scroll_y);
    let ov = max(0, overscan);

    let raw_p0 = sy / stride;
    let raw_p1 = (sy + viewport_h + stride - 1) / stride;
    let p0 = min(total_pages, max(0, raw_p0 - ov));
    let p1 = min(total_pages, max(p0, raw_p1 + ov));
    if !policy::viewport_window_valid(p0, p1, total_pages) { return w; }

    w.first_page = p0;
    w.last_page = p1;
    w.offset_y_px = p0 * stride - sy;
    w.valid = true;
    return w;
}
