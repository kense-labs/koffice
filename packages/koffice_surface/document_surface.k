// Embeddable Controlled KGPUI Document (Writer) Surface Widget.
// Renders exact aster-office Document chrome: 6 standard Ribbon tabs + optional
// contextual tab, 24px horizontal ruler, paginated page sheet on #E6E6E6/#101118
// canvas, optional right task pane (Navigation/Review), and 30px status bar.
namespace koffice_surface;
import std;
import koffice_raster;
import kgpui;
import koffice_docx;

struct DocumentSurfaceSpec {
    width: i64 = 1280,
    height: i64 = 800,
    theme_mode: i64 = kgpui_theme::THEME_LIGHT,
    ribbon_collapsed: bool = false,
    show_ruler: bool = true,
    show_review_pane: bool = false,
    contextual_tab: i64 = 0, // 0=none, 1=picture, 2=textbox, 3=connector, 4=tableDesign, 5=tableLayout, 6=headerFooter
}

fn render_document_surface(
    c: raster::Canvas&,
    spec: DocumentSurfaceSpec,
    doc: const writer::WriterDocument&
) -> bool {
    let pal = kgpui_theme::palette(spec.theme_mode, kgpui_theme::SURFACE_DOCUMENT);
    let lo = kgpui_layout::compute_chrome(spec.width, spec.height, spec.ribbon_collapsed);
    if !raster::init(c, lo.viewport.w, lo.viewport.h, pal.bg) { return false; }

    // 1. Ribbon tabs row (36px) — 6 standard tabs (Home/Insert/Layout/References/Review/View)
    raster::fill_rect(c, lo.ribbon_tabs.x, lo.ribbon_tabs.y, lo.ribbon_tabs.w, lo.ribbon_tabs.h, pal.panel);
    raster::fill_rounded_rect(c, 12, 4, 62, 28, kgpui_theme::RADIUS_ROW, pal.panel_strong);
    raster::draw_text(c, 24, 11, "开始", 12, pal.ink);
    raster::fill_rect(c, 16, 30, 54, 2, pal.accent);
    let dtabs: const u8[:][5] = ["插入", "布局", "引用", "审阅", "视图"];
    var tab_x = 80;
    for dt in dtabs {
        if tab_x + 56 > lo.viewport.w - 110 { break; }
        raster::draw_text(c, tab_x + 8, 11, dt, 12, pal.muted);
        tab_x += 62;
    }
    if spec.contextual_tab > 0 && tab_x + 64 < lo.viewport.w - 110 {
        raster::fill_rounded_rect(c, tab_x, 6, 56, 24, kgpui_theme::RADIUS_ROW, pal.panel_soft);
        raster::draw_text(c, tab_x + 8, 11, "表格", 12, pal.blue);
        raster::fill_rect(c, tab_x + 4, 28, 48, 2, pal.blue);
    }
    if lo.viewport.w >= 480 {
        raster::fill_rounded_rect(c, lo.viewport.w - 96, 5, 84, 26, kgpui_theme::RADIUS_SEGMENT_PILL, pal.blue);
        raster::draw_icon(c, raster::ICON_AI_SPARKLE, lo.viewport.w - 90, 11, 14, raster::rgb(255, 255, 255));
        raster::draw_text(c, lo.viewport.w - 72, 11, "AI", 12, raster::rgb(255, 255, 255));
    }
    raster::fill_rect(c, 0, lo.ribbon_tabs.h - 1, lo.viewport.w, 1, pal.line);

    // 2. Ribbon command panel (68px when expanded)
    if lo.ribbon_panel.h > 0 {
        raster::fill_rect(c, lo.ribbon_panel.x, lo.ribbon_panel.y, lo.ribbon_panel.w, lo.ribbon_panel.h, pal.panel);
        let grp_labels: const u8[:][6] = ["Undo", "Font", "Para", "Styles", "Find", "Review"];
        var gx = 12;
        let groups = if lo.density_tier == 0 { 6 } else if lo.density_tier == 1 { 4 } else { 3 };
        for g in groups {
            let gw = if lo.density_tier == 0 { 160 } else { 130 };
            if gx + gw > lo.viewport.w - 12 { break; }
            raster::fill_rounded_rect(c, gx, lo.ribbon_panel.y + 8, gw - 12, 34, kgpui_theme::RADIUS_ROW, pal.panel_soft);
            if g == 0 {
                raster::draw_icon(c, raster::ICON_UNDO, gx + 10, lo.ribbon_panel.y + 18, 14, pal.ink);
                raster::draw_icon(c, raster::ICON_REDO, gx + 34, lo.ribbon_panel.y + 18, 14, pal.ink);
                raster::draw_icon(c, raster::ICON_SAVE, gx + 58, lo.ribbon_panel.y + 18, 14, pal.ink);
            } else if g == 1 {
                raster::draw_icon(c, raster::ICON_BOLD, gx + 10, lo.ribbon_panel.y + 18, 14, pal.ink);
                raster::draw_icon(c, raster::ICON_ITALIC, gx + 32, lo.ribbon_panel.y + 18, 14, pal.ink);
                raster::draw_icon(c, raster::ICON_UNDERLINE, gx + 54, lo.ribbon_panel.y + 18, 14, pal.ink);
            } else if g == 2 {
                raster::draw_icon(c, raster::ICON_TABLE, gx + 10, lo.ribbon_panel.y + 18, 14, pal.ink);
                raster::draw_icon(c, raster::ICON_COMMENT, gx + 36, lo.ribbon_panel.y + 18, 14, pal.ink);
            } else {
                raster::draw_icon(c, raster::ICON_SEARCH, gx + 10, lo.ribbon_panel.y + 18, 14, pal.ink);
            }
            raster::draw_text(c, gx + 12, lo.ribbon_panel.y + 46, grp_labels[g], 10, pal.muted);
            raster::fill_rect(c, gx + gw - 4, lo.ribbon_panel.y + 8, 1, lo.ribbon_panel.h - 16, pal.line);
            gx += gw + 4;
        }
        raster::fill_rect(c, 0, lo.ribbon_panel.y + lo.ribbon_panel.h - 1, lo.viewport.w, 1, pal.line);
    }

    // 3. Workspace: Optional 24px ruler + Centered paginated A4/Letter page sheet + Optional 280px review pane
    var wy = lo.workspace.y;
    var wh = lo.workspace.h;
    let pane_w = if spec.show_review_pane && lo.viewport.w >= 960 { 280 } else { 0 };
    let canvas_w = lo.viewport.w - pane_w;

    if spec.show_ruler && wh > 64 {
        raster::fill_rect(c, 0, wy, canvas_w, 24, pal.panel_soft);
        raster::fill_rect(c, 0, wy + 23, canvas_w, 1, pal.line);
        wy += 24;
        wh -= 24;
    }

    let pw = min(doc.section.width_px, max(240, canvas_w - 48));
    let px = max(16, (canvas_w - pw) / 2);
    let py = wy + 18;
    let ph = max(80, wh - 24);
    raster::fill_rect(c, px, py, pw, ph, pal.page_sheet);
    raster::stroke_rect(c, px, py, pw, ph, 1, pal.line_strong);

    // Draw real content blocks with crisp text inside page margins
    let ml = min(doc.section.margin_left, pw / 4);
    let inner_w = max(80, pw - ml * 2);
    var by = py + min(doc.section.margin_top, 48);
    for bi in min(doc.blocks.len, 18) {
        let b = doc.blocks[bi];
        if b.kind == writer::BLK_PAGE_BREAK { break; }
        let bh = if b.kind == writer::BLK_HEADING { 24 }
            else if b.kind == writer::BLK_TABLE { 38 }
            else { 18 };
        if by + bh >= py + ph - 20 { break; }
        let btxt = doc.text_pool[b.text_off..b.text_off + b.text_len];
        if b.kind == writer::BLK_TABLE {
            raster::fill_rect(c, px + ml, by, inner_w, bh, pal.panel_soft);
            raster::stroke_rect(c, px + ml, by, inner_w, bh, 1, pal.line_strong);
            raster::draw_text_clipped(c, px + ml + 8, by + 10, btxt, 12, pal.ink, px + ml, by, px + ml + inner_w - 8, by + bh);
        } else if b.kind == writer::BLK_HEADING {
            raster::draw_text_clipped(c, px + ml, by, btxt, 18, pal.ink, px + ml, by, px + ml + inner_w, by + bh);
        } else {
            raster::draw_text_clipped(c, px + ml, by, btxt, 13, pal.body, px + ml, by, px + ml + inner_w, by + bh);
        }
        by += bh + 12;
    }

    // Right task pane (Review / Navigation)
    if pane_w > 0 {
        raster::fill_rect(c, canvas_w, lo.workspace.y, pane_w, lo.workspace.h, pal.panel);
        raster::fill_rect(c, canvas_w, lo.workspace.y, 1, lo.workspace.h, pal.line);
        raster::draw_text(c, canvas_w + 14, lo.workspace.y + 12, "Review", 13, pal.ink);
    }

    // 4. Status bar (30px) + top hairline
    raster::fill_rect(c, lo.status_bar.x, lo.status_bar.y, lo.status_bar.w, lo.status_bar.h, pal.panel);
    raster::fill_rect(c, 0, lo.status_bar.y, lo.viewport.w, 1, pal.line);
    raster::draw_text(c, 14, lo.status_bar.y + 9, "Page 1/1  UTF-8", 11, pal.muted);
    if lo.viewport.w >= 360 {
        raster::draw_text(c, lo.viewport.w - 64, lo.status_bar.y + 9, "100%", 11, pal.muted);
    }
    return true;
}
