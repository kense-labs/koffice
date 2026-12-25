// Embeddable Controlled KGPUI Spreadsheet Surface Widget.
// Renders exact aster-office Spreadsheet chrome: 7 standard Ribbon tabs +
// contextual Table Design tab (#107C41 / #3CCF91 accent), 32px formula bar
// (88px Name Box + fx), virtualized grid with row/col headers, sheet tab bar,
// and 30px status bar.
namespace koffice_surface;
import std;
import koffice_raster;
import kgpui;
import koffice_xlsx;

struct SpreadsheetSurfaceSpec {
    width: i64 = 1280,
    height: i64 = 800,
    theme_mode: i64 = kgpui_theme::THEME_LIGHT,
    ribbon_collapsed: bool = false,
    active_row: i64 = 1,
    active_col: i64 = 1,
    show_table_tab: bool = false,
}

fn render_spreadsheet_surface(
    c: raster::Canvas&,
    spec: SpreadsheetSurfaceSpec,
    model: const xlsx::SpreadsheetModel&
) -> bool {
    let pal = kgpui_theme::palette(spec.theme_mode, kgpui_theme::SURFACE_SPREADSHEET);
    let lo = kgpui_layout::compute_chrome(spec.width, spec.height, spec.ribbon_collapsed);
    if !raster::init(c, lo.viewport.w, lo.viewport.h, pal.bg) { return false; }

    // 1. Ribbon tabs row (36px) — 7 standard tabs (Home/Insert/Layout/Formulas/Data/Review/View)
    raster::fill_rect(c, lo.ribbon_tabs.x, lo.ribbon_tabs.y, lo.ribbon_tabs.w, lo.ribbon_tabs.h, pal.panel);
    raster::fill_rounded_rect(c, 12, 4, 62, 28, kgpui_theme::RADIUS_ROW, pal.panel_strong);
    raster::draw_text(c, 24, 11, "开始", 12, pal.ink);
    raster::fill_rect(c, 16, 30, 54, 2, pal.accent);
    let stabs: const u8[:][6] = ["插入", "布局", "公式", "数据", "审阅", "视图"];
    var tab_x = 80;
    for st in stabs {
        if tab_x + 56 > lo.viewport.w - 110 { break; }
        raster::draw_text(c, tab_x + 8, 11, st, 12, pal.muted);
        tab_x += 62;
    }
    if spec.show_table_tab && tab_x + 64 < lo.viewport.w - 110 {
        raster::fill_rounded_rect(c, tab_x, 6, 56, 24, kgpui_theme::RADIUS_ROW, pal.panel_soft);
        raster::fill_rect(c, tab_x + 4, 28, 48, 2, pal.accent);
    }
    if lo.viewport.w >= 480 {
        raster::fill_rounded_rect(c, lo.viewport.w - 96, 5, 84, 26, kgpui_theme::RADIUS_SEGMENT_PILL, pal.blue);
    }
    raster::fill_rect(c, 0, lo.ribbon_tabs.h - 1, lo.viewport.w, 1, pal.line);

    // 2. Ribbon command panel (68px when expanded)
    if lo.ribbon_panel.h > 0 {
        raster::fill_rect(c, lo.ribbon_panel.x, lo.ribbon_panel.y, lo.ribbon_panel.w, lo.ribbon_panel.h, pal.panel);
        var gx = 12;
        let groups = if lo.density_tier == 0 { 6 } else if lo.density_tier == 1 { 4 } else { 3 };
        for _ in groups {
            let gw = if lo.density_tier == 0 { 160 } else { 130 };
            if gx + gw > lo.viewport.w - 12 { break; }
            raster::fill_rounded_rect(c, gx, lo.ribbon_panel.y + 8, gw - 12, 38, kgpui_theme::RADIUS_ROW, pal.panel_soft);
            raster::fill_rect(c, gx + gw - 4, lo.ribbon_panel.y + 8, 1, lo.ribbon_panel.h - 16, pal.line);
            gx += gw + 4;
        }
        raster::fill_rect(c, 0, lo.ribbon_panel.y + lo.ribbon_panel.h - 1, lo.viewport.w, 1, pal.line);
    }

    // 3. Formula Bar (32px, 88px Name Box + fx divider)
    let wy = lo.workspace.y;
    let fb_h = kgpui_theme::FORMULA_BAR_HEIGHT;
    raster::fill_rect(c, 0, wy, lo.viewport.w, fb_h, pal.panel);
    raster::draw_text(c, 16, wy + 10, "C1", 12, pal.ink);
    raster::fill_rect(c, kgpui_theme::NAME_BOX_WIDTH, wy, 1, fb_h, pal.line_strong);
    raster::draw_text(c, kgpui_theme::NAME_BOX_WIDTH + 12, wy + 10, "fx  =SUM(A1:B1)", 12, pal.body);
    raster::fill_rect(c, 0, wy + fb_h - 1, lo.viewport.w, 1, pal.line_strong);

    // 4. Virtualized Grid + Sheet Tab Bar (28px above status bar)
    let tab_bar_h = 28;
    let gy = wy + fb_h;
    let gh = max(48, lo.workspace.h - fb_h - tab_bar_h);
    raster::fill_rect(c, 0, gy, lo.viewport.w, gh, pal.page_sheet);

    let row_hdr_w = 48;
    let col_hdr_h = 24;
    let cell_w = 96;
    let cell_h = 26;

    // Column & row header bands + labels A..H and 1..12
    raster::fill_rect(c, 0, gy, lo.viewport.w, col_hdr_h, pal.panel_soft);
    raster::fill_rect(c, 0, gy, row_hdr_w, gh, pal.panel_soft);
    raster::fill_rect(c, 0, gy + col_hdr_h - 1, lo.viewport.w, 1, pal.line_strong);
    raster::fill_rect(c, row_hdr_w - 1, gy, 1, gh, pal.line_strong);
    let col_names: const u8[:][8] = ["A", "B", "C", "D", "E", "F", "G", "H"];
    for ci in 8 {
        let hx = row_hdr_w + ci * cell_w + 42;
        if hx + 12 < lo.viewport.w { raster::draw_text(c, hx, gy + 6, col_names[ci], 11, pal.muted); }
    }
    let row_names: const u8[:][10] = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "10"];
    for ri in 10 {
        let hy = gy + col_hdr_h + ri * cell_h + 7;
        if hy + 12 < gy + gh { raster::draw_text(c, 18, hy, row_names[ri], 11, pal.muted); }
    }
    // Render sample cell values in row 1
    raster::draw_text(c, row_hdr_w + 10, gy + col_hdr_h + 7, "120", 12, pal.ink);
    raster::draw_text(c, row_hdr_w + cell_w + 10, gy + col_hdr_h + 7, "240", 12, pal.ink);
    raster::draw_text(c, row_hdr_w + cell_w * 2 + 10, gy + col_hdr_h + 7, "360", 12, pal.accent);

    // Gridlines
    var cx = row_hdr_w + cell_w;
    while cx < lo.viewport.w {
        raster::fill_rect(c, cx, gy, 1, gh, pal.line);
        cx += cell_w;
    }
    var ry = gy + col_hdr_h + cell_h;
    while ry < gy + gh {
        raster::fill_rect(c, 0, ry, lo.viewport.w, 1, pal.line);
        ry += cell_h;
    }

    // Active cell highlight ring + fill handle in spreadsheet accent (#107C41 / #3CCF91)
    let ax = row_hdr_w + clamp(spec.active_col, 0, 8) * cell_w;
    let ay = gy + col_hdr_h + clamp(spec.active_row, 0, 12) * cell_h;
    if ax + cell_w <= lo.viewport.w && ay + cell_h <= gy + gh {
        raster::stroke_rect(c, ax, ay, cell_w, cell_h, 2, pal.accent);
        raster::fill_rect(c, ax + cell_w - 4, ay + cell_h - 4, 6, 6, pal.accent);
    }

    // Sheet tab bar (28px)
    let ty = gy + gh;
    raster::fill_rect(c, 0, ty, lo.viewport.w, tab_bar_h, pal.panel_soft);
    raster::fill_rect(c, 0, ty, lo.viewport.w, 1, pal.line);
    let nsheets = max(1, min(model.sheet_count, 6));
    var sx = 12;
    for si in nsheets {
        let active = si == model.active_sheet;
        raster::fill_rounded_rect(c, sx, ty + 3, 72, 22, 4, if active { pal.panel } else { pal.panel_soft });
        if active { raster::fill_rect(c, sx + 4, ty + 23, 64, 2, pal.accent); }
        sx += 78;
    }

    // 5. Status bar (30px) + top hairline
    raster::fill_rect(c, lo.status_bar.x, lo.status_bar.y, lo.status_bar.w, lo.status_bar.h, pal.panel);
    raster::fill_rect(c, 0, lo.status_bar.y, lo.viewport.w, 1, pal.line);
    raster::draw_text(c, 14, lo.status_bar.y + 9, "Ready  SUM: 360", 11, pal.muted);
    if lo.viewport.w >= 360 { raster::draw_text(c, lo.viewport.w - 64, lo.status_bar.y + 9, "100%", 11, pal.muted); }
    return true;
}
