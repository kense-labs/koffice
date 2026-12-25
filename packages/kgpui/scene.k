// KGPUI Scene renderer: renders canonical Office chrome shells onto a
// deterministic RGBA frame buffer (for visual-parity verification and
// GPU texture upload) and bridges to K's built-in SDL3 GPU (`gfx`).
namespace kgpui_scene;
import std;
import koffice_raster;
import .theme;
import .layout;

fn render_shell_frame(c: raster::Canvas&, width: i64, height: i64, mode: i64, surface: i64, ribbon_collapsed: bool) -> bool {
    let pal = kgpui_theme::palette(mode, surface);
    let lo = kgpui_layout::compute_chrome(width, height, ribbon_collapsed);
    if !raster::init(c, lo.viewport.w, lo.viewport.h, pal.bg) { return false; }

    // 1. Ribbon tabs row (36px) + hairline border
    raster::fill_rect(c, lo.ribbon_tabs.x, lo.ribbon_tabs.y, lo.ribbon_tabs.w, lo.ribbon_tabs.h, pal.panel);
    // Selected tab pill (Home)
    raster::fill_rounded_rect(c, 12, 4, 62, 28, kgpui_theme::RADIUS_ROW, pal.panel_strong);
    // Accent indicator under active tab
    raster::fill_rect(c, 16, 30, 54, 2, pal.accent);
    // Unselected tab placeholders
    var tab_x = 80;
    for _ in 5 {
        if tab_x + 56 > lo.viewport.w - 110 { break; }
        raster::fill_rounded_rect(c, tab_x, 12, 42, 12, 4, pal.panel_soft);
        tab_x += 62;
    }
    // AI collaboration trigger pill on right side of tab row
    if lo.viewport.w >= 480 {
        raster::fill_rounded_rect(c, lo.viewport.w - 96, 5, 84, 26, kgpui_theme::RADIUS_SEGMENT_PILL, pal.blue);
    }
    raster::fill_rect(c, 0, lo.ribbon_tabs.h - 1, lo.viewport.w, 1, pal.line);

    // 2. Ribbon command panel (68px when expanded)
    if lo.ribbon_panel.h > 0 {
        raster::fill_rect(c, lo.ribbon_panel.x, lo.ribbon_panel.y, lo.ribbon_panel.w, lo.ribbon_panel.h, pal.panel);
        var gx = 12;
        let groups = if lo.density_tier == 0 { 6 } else if lo.density_tier == 1 { 4 } else { 3 };
        for g in groups {
            let gw = if lo.density_tier == 0 { 160 } else { 130 };
            if gx + gw > lo.viewport.w - 12 { break; }
            raster::fill_rounded_rect(c, gx, lo.ribbon_panel.y + 8, gw - 12, 38, kgpui_theme::RADIUS_ROW, pal.panel_soft);
            raster::fill_rect(c, gx + gw - 4, lo.ribbon_panel.y + 8, 1, lo.ribbon_panel.h - 16, pal.line);
            gx += gw + 4;
        }
        raster::fill_rect(c, 0, lo.ribbon_panel.y + lo.ribbon_panel.h - 1, lo.viewport.w, 1, pal.line);
    }

    // 3. Workspace surface (Document page sheet / Spreadsheet grid / Slide canvas)
    if surface == kgpui_theme::SURFACE_DOCUMENT {
        raster::fill_rect(c, lo.page_sheet.x, lo.page_sheet.y, lo.page_sheet.w, lo.page_sheet.h, pal.page_sheet);
        raster::stroke_rect(c, lo.page_sheet.x, lo.page_sheet.y, lo.page_sheet.w, lo.page_sheet.h, 1, pal.line_strong);
    } else if surface == kgpui_theme::SURFACE_SPREADSHEET {
        // Formula bar (32px) with 88px name box
        raster::fill_rect(c, 0, lo.workspace.y, lo.viewport.w, kgpui_theme::FORMULA_BAR_HEIGHT, pal.panel);
        raster::fill_rect(c, kgpui_theme::NAME_BOX_WIDTH, lo.workspace.y, 1, kgpui_theme::FORMULA_BAR_HEIGHT, pal.line_strong);
        raster::fill_rect(c, 0, lo.workspace.y + kgpui_theme::FORMULA_BAR_HEIGHT - 1, lo.viewport.w, 1, pal.line_strong);
        // Active cell highlight with spreadsheet accent
        raster::stroke_rect(c, 48, lo.workspace.y + 56, 96, 26, 2, pal.accent);
    } else if surface == kgpui_theme::SURFACE_PRESENTATION {
        // Left thumbnail rail + slide canvas
        let rail_w = if lo.density_tier == 2 { 132 } else { 188 };
        raster::fill_rect(c, 0, lo.workspace.y, rail_w, lo.workspace.h, pal.panel);
        raster::fill_rect(c, rail_w - 1, lo.workspace.y, 1, lo.workspace.h, pal.line);
        let cw = min(720, max(240, lo.viewport.w - rail_w - 64));
        let ch = (cw * 9) / 16;
        let cx = rail_w + max(16, (lo.viewport.w - rail_w - cw) / 2);
        let cy = lo.workspace.y + max(16, (lo.workspace.h - ch) / 2);
        raster::fill_rect(c, cx, cy, cw, min(ch, max(1, lo.workspace.h - 32)), pal.page_sheet);
        raster::stroke_rect(c, cx, cy, cw, min(ch, max(1, lo.workspace.h - 32)), 1, pal.line_strong);
    } else if surface == kgpui_theme::SURFACE_MARKDOWN {
        // Split pane with 1px center divider
        raster::fill_rect(c, 0, lo.workspace.y, lo.viewport.w, lo.workspace.h, pal.panel);
        let mid = lo.viewport.w / 2;
        raster::fill_rect(c, mid, lo.workspace.y, 1, lo.workspace.h, pal.line);
    } else if surface == kgpui_theme::SURFACE_PDF {
        // PDF page sheet centered on canvas
        raster::fill_rect(c, lo.page_sheet.x, lo.page_sheet.y, lo.page_sheet.w, lo.page_sheet.h, pal.page_sheet);
    }

    // 4. Status bar (30px) + top hairline
    raster::fill_rect(c, lo.status_bar.x, lo.status_bar.y, lo.status_bar.w, lo.status_bar.h, pal.panel);
    raster::fill_rect(c, 0, lo.status_bar.y, lo.viewport.w, 1, pal.line);
    return true;
}
