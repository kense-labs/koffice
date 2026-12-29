// Pure-K DOCX direct table cell hit-testing and Tab/Shift+Tab navigation.
namespace koffice_surface;
import std;
import koffice_raster;
import koffice_docx;
import koffice_layout;
import .document_surface;

// Provably bounded table cell Tab / Shift+Tab navigation within [0..rows-1] x [0..cols-1].
fn table_cell_next_row(row: i64, col: i64, rows: i64, cols: i64, forward: bool) -> i64
    requires valid: rows >= 1 && rows <= 1024 && cols >= 1 && cols <= 64 && row >= 0 && row < rows && col >= 0 && col < cols
    ensures in_range: result >= 0 && result < rows
{
    if forward {
        if col + 1 < cols { return row; }
        if row + 1 < rows { return row + 1; }
        return row;
    }
    if col > 0 { return row; }
    if row > 0 { return row - 1; }
    return row;
}

fn table_cell_next_col(row: i64, col: i64, rows: i64, cols: i64, forward: bool) -> i64
    requires valid: rows >= 1 && rows <= 1024 && cols >= 1 && cols <= 64 && row >= 0 && row < rows && col >= 0 && col < cols
    ensures in_range: result >= 0 && result < cols
{
    if forward {
        if col + 1 < cols { return col + 1; }
        if row + 1 < rows { return 0; }
        return col;
    }
    if col > 0 { return col - 1; }
    if row > 0 { return cols - 1; }
    return col;
}

fn table_cell_step(row: i64, col: i64, rows: i64, cols: i64, forward: bool) -> i64, i64 {
    return table_cell_next_row(row, col, rows, cols, forward), table_cell_next_col(row, col, rows, cols, forward);
}

// Hit-test a pointer click against rendered <w:tbl> cells; returns (table_id, row, col) or (-1, -1, -1).
fn document_table_cell_hit(c: const raster::Canvas&, spec: DocumentSurfaceSpec,
                           doc: const writer::WriterDocument&, x: i64, y: i64) -> i64, i64, i64 {
    if doc.tables.len == 0 || x < 0 || x >= spec.width || y < 0 || y >= spec.height { return -1, -1, -1; }
    var result = layout::LayoutResult { .. };
    var lines: DocumentLine[>..] = [];
    if !document_text_layout(c, spec, doc, lines, result) { return -1, -1, -1; }
    let g = document_geometry(spec, doc, max(1, result.pages.len));
    if x < g.left || x >= g.right || y < g.top || y >= g.bottom { return -1, -1, -1; }
    let tw = max(1, g.right - g.left);
    for pl in result.placements {
        if pl.page_index < g.first { continue; }
        let line = lines[pl.block_id];
        let b = doc.blocks[line.block_idx];
        if b.kind != writer::BLK_TABLE || b.table_id < 0 || b.table_id >= doc.tables.len { continue; }
        let by, bh, _ = document_line(g, pl, doc.section.margin_top, b, true);
        if y < by || y >= by + bh { continue; }
        let meta = doc.tables[b.table_id];
        let rows_n = max(1, meta.rows);
        let cols_n = max(1, meta.cols);
        let row_h = max(20, bh / rows_n);
        let cw = max(1, tw / cols_n);
        let r = clamp((y - by) / row_h, 0, rows_n - 1);
        let col = clamp((x - g.left) / cw, 0, cols_n - 1);
        return b.table_id, r, col;
    }
    return -1, -1, -1;
}
