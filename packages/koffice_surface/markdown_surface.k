// Embeddable Controlled KGPUI Markdown Surface Widget.
// Renders exact aster-office Markdown chrome (3-tab Ribbon, 30px pane labels,
// 8px splitter, 760px reading width preview, 30px status bar).
namespace koffice_surface;
import std;
import koffice_raster;
import kgpui;
import koffice_markdown;

struct MarkdownSurfaceSpec {
    width: i64 = 1280,
    height: i64 = 800,
    theme_mode: i64 = kgpui_theme::THEME_LIGHT,
    edit_mode: i64 = markdown::MODE_SPLIT,
    split_ratio_pct: i64 = 50,
    ribbon_collapsed: bool = false,
}

fn render_markdown_surface(
    c: raster::Canvas&,
    spec: MarkdownSurfaceSpec,
    doc: const markdown::MdDocument&
) -> bool {
    let pal = kgpui_theme::palette(spec.theme_mode, kgpui_theme::SURFACE_MARKDOWN);
    let lo = kgpui_layout::compute_chrome(spec.width, spec.height, spec.ribbon_collapsed);
    if !raster::init(c, lo.viewport.w, lo.viewport.h, pal.bg) { return false; }

    // 1. Ribbon tabs row (36px) — 3 tabs: Home / Insert / View
    raster::fill_rect(c, lo.ribbon_tabs.x, lo.ribbon_tabs.y, lo.ribbon_tabs.w, lo.ribbon_tabs.h, pal.panel);
    raster::fill_rounded_rect(c, 12, 4, 62, 28, kgpui_theme::RADIUS_ROW, pal.panel_strong);
    raster::draw_text(c, 24, 11, "开始", 12, pal.ink);
    raster::fill_rect(c, 16, 30, 54, 2, pal.accent);
    raster::draw_text(c, 86, 11, "插入", 12, pal.muted);
    raster::draw_text(c, 138, 11, "视图", 12, pal.muted);
    if lo.viewport.w >= 480 {
        raster::fill_rounded_rect(c, lo.viewport.w - 96, 5, 84, 26, kgpui_theme::RADIUS_SEGMENT_PILL, pal.blue);
    }
    raster::fill_rect(c, 0, lo.ribbon_tabs.h - 1, lo.viewport.w, 1, pal.line);

    // 2. Ribbon command panel (68px when expanded)
    if lo.ribbon_panel.h > 0 {
        raster::fill_rect(c, lo.ribbon_panel.x, lo.ribbon_panel.y, lo.ribbon_panel.w, lo.ribbon_panel.h, pal.panel);
        var gx = 12;
        let groups = if lo.density_tier == 0 { 5 } else { 3 };
        for _ in groups {
            let gw = if lo.density_tier == 0 { 148 } else { 124 };
            if gx + gw > lo.viewport.w - 12 { break; }
            raster::fill_rounded_rect(c, gx, lo.ribbon_panel.y + 8, gw - 12, 38, kgpui_theme::RADIUS_ROW, pal.panel_soft);
            raster::fill_rect(c, gx + gw - 4, lo.ribbon_panel.y + 8, 1, lo.ribbon_panel.h - 16, pal.line);
            gx += gw + 4;
        }
        raster::fill_rect(c, 0, lo.ribbon_panel.y + lo.ribbon_panel.h - 1, lo.viewport.w, 1, pal.line);
    }

    // 3. Markdown Workspace (Split / Source / Visual)
    let wy = lo.workspace.y;
    let wh = lo.workspace.h;
    raster::fill_rect(c, 0, wy, lo.viewport.w, wh, pal.panel);

    let src_w, prev_w, is_split = markdown::compute_split_panes(lo.viewport.w, spec.split_ratio_pct);
    if spec.edit_mode == markdown::MODE_SPLIT && is_split {
        // 30px pane labels
        raster::fill_rect(c, 0, wy, lo.viewport.w, 30, pal.panel);
        raster::draw_text(c, 16, wy + 9, "Source", 11, pal.muted);
        raster::draw_text(c, src_w + markdown::SPLIT_SPLITTER_W + 16, wy + 9, "Preview", 11, pal.muted);
        raster::fill_rect(c, 0, wy + 29, lo.viewport.w, 1, pal.line);
        // 8px splitter with 1px hairline at center
        let split_x = src_w;
        raster::fill_rect(c, split_x + 3, wy, 1, wh, pal.line_strong);
        // Source pane crisp text lines
        var sy = wy + 44;
        for bi in min(doc.blocks.len, 16) {
            if sy + 14 >= wy + wh - 16 { break; }
            let b = doc.blocks[bi];
            let txt = doc.text_pool[b.text_off..b.text_off + b.text_len];
            raster::draw_text_clipped(c, 24, sy, txt, 12, pal.ink, 20, sy, src_w - 16, sy + 18);
            sy += 24;
        }
        // Preview pane centered reading width (<= 760px)
        let px0 = split_x + markdown::SPLIT_SPLITTER_W;
        let rw = min(markdown::READING_WIDTH_PX, max(120, prev_w - 48));
        let rx = px0 + max(24, (prev_w - rw) / 2);
        var py = wy + 44;
        for bi in min(doc.blocks.len, 16) {
            let b = doc.blocks[bi];
            let txt = doc.text_pool[b.text_off..b.text_off + b.text_len];
            let bh = if b.kind == markdown::BLOCK_HEADING { 22 }
                else if b.kind == markdown::BLOCK_CODE || b.kind == markdown::BLOCK_TABLE { 32 }
                else if b.kind == markdown::BLOCK_HR { 4 }
                else { 16 };
            if py + bh >= wy + wh - 16 { break; }
            if b.kind == markdown::BLOCK_HEADING {
                raster::draw_text_clipped(c, rx, py, txt, 17, pal.ink, rx, py, rx + rw, py + bh);
            } else if b.kind == markdown::BLOCK_HR {
                raster::fill_rect(c, rx, py + 1, rw, 1, pal.line_strong);
            } else {
                raster::draw_text_clipped(c, rx, py, txt, 13, pal.body, rx, py, rx + rw, py + bh);
            }
            py += bh + 12;
        }
    } else {
        // Single-pane Visual or Source view (narrow viewport or explicit visual/source mode)
        let rw = min(markdown::READING_WIDTH_PX, max(160, lo.viewport.w - 48));
        let rx = max(24, (lo.viewport.w - rw) / 2);
        var py = wy + 28;
        for bi in min(doc.blocks.len, 18) {
            let b = doc.blocks[bi];
            let txt = doc.text_pool[b.text_off..b.text_off + b.text_len];
            let bh = if b.kind == markdown::BLOCK_HEADING { 22 } else { 16 };
            if py + bh >= wy + wh - 16 { break; }
            if b.kind == markdown::BLOCK_HEADING {
                raster::draw_text_clipped(c, rx, py, txt, 16, pal.ink, rx, py, rx + rw, py + bh);
            } else {
                raster::draw_text_clipped(c, rx, py, txt, 12, pal.body, rx, py, rx + rw, py + bh);
            }
            py += bh + 12;
        }
    }

    // 4. Status bar (30px) + top hairline
    raster::fill_rect(c, lo.status_bar.x, lo.status_bar.y, lo.status_bar.w, lo.status_bar.h, pal.panel);
    raster::fill_rect(c, 0, lo.status_bar.y, lo.viewport.w, 1, pal.line);
    raster::draw_text(c, 14, lo.status_bar.y + 9, "Split  GFM", 11, pal.muted);
    if lo.viewport.w >= 360 { raster::draw_text(c, lo.viewport.w - 64, lo.status_bar.y + 9, "100%", 11, pal.muted); }
    return true;
}
