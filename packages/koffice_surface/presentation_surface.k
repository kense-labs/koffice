// Embeddable Controlled KGPUI Presentation Surface Widget.
// Renders exact aster-office Presentation chrome: 8 Ribbon tabs (#C43E1C / #F28B66
// accent), thumbnail rail (188px desktop / 132px compact), 16:9 slide stage with
// elements & snap guides, speaker notes bar, Sorter grid / Slideshow views,
// and 30px status bar.
namespace koffice_surface;
import std;
import koffice_raster;
import kgpui;
import koffice_pptx;

struct PresentationSurfaceSpec {
    width: i64 = 1280,
    height: i64 = 800,
    theme_mode: i64 = kgpui_theme::THEME_LIGHT,
    ribbon_collapsed: bool = false,
    show_notes: bool = true,
}

fn render_presentation_surface(
    c: raster::Canvas&,
    spec: PresentationSurfaceSpec,
    deck: const pptx::PresentationDeck&
) -> bool {
    let pal = kgpui_theme::palette(spec.theme_mode, kgpui_theme::SURFACE_PRESENTATION);
    let lo = kgpui_layout::compute_chrome(spec.width, spec.height, spec.ribbon_collapsed);
    if !raster::init(c, lo.viewport.w, lo.viewport.h, pal.bg) { return false; }

    // 1. Ribbon tabs row (36px) — 8 tabs (Home/Insert/Design/Transitions/Animations/Slideshow/Review/View)
    raster::fill_rect(c, lo.ribbon_tabs.x, lo.ribbon_tabs.y, lo.ribbon_tabs.w, lo.ribbon_tabs.h, pal.panel);
    raster::fill_rounded_rect(c, 12, 4, 62, 28, kgpui_theme::RADIUS_ROW, pal.panel_strong);
    raster::draw_text(c, 24, 11, "开始", 12, pal.ink);
    raster::fill_rect(c, 16, 30, 54, 2, pal.accent);
    let ptabs: const u8[:][7] = ["插入", "设计", "切换", "动画", "放映", "审阅", "视图"];
    var tab_x = 80;
    for pt in ptabs {
        if tab_x + 52 > lo.viewport.w - 110 { break; }
        raster::draw_text(c, tab_x + 6, 11, pt, 12, pal.muted);
        tab_x += 56;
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

    // 3. Workspace: Thumbnail Rail + 16:9 Stage + Notes Bar (or Sorter grid)
    let wy = lo.workspace.y;
    let wh = lo.workspace.h;
    if deck.view_mode == pptx::VIEW_SORTER {
        let cols = if lo.viewport.w >= 960 { 4 } else { 2 };
        let card_w = (lo.viewport.w - (cols + 1) * 20) / cols;
        let card_h = (card_w * 9) / 16;
        for si in min(deck.slides.len, cols * 3) {
            let r = si / cols;
            let col = si % cols;
            let cx = 20 + col * (card_w + 20);
            let cy = wy + 20 + r * (card_h + 24);
            if cy + card_h > wy + wh { break; }
            raster::fill_rect(c, cx, cy, card_w, card_h, pal.page_sheet);
            let border = if si == deck.active_slide { pal.accent } else { pal.line_strong };
            raster::stroke_rect(c, cx, cy, card_w, card_h, if si == deck.active_slide { 2 } else { 1 }, border);
        }
    } else {
        let rail_w = if lo.density_tier == 2 { 132 } else { 188 };
        raster::fill_rect(c, 0, wy, rail_w, wh, pal.panel);
        raster::fill_rect(c, rail_w - 1, wy, 1, wh, pal.line);

        // Slide thumbnails inside rail
        let thumb_w = rail_w - 28;
        let thumb_h = (thumb_w * 9) / 16;
        var ty = wy + 16;
        let nslides = max(1, min(deck.slides.len, 6));
        for si in nslides {
            if ty + thumb_h > wy + wh - 12 { break; }
            raster::fill_rect(c, 14, ty, thumb_w, thumb_h, pal.page_sheet);
            let active = si == deck.active_slide;
            raster::stroke_rect(c, 14, ty, thumb_w, thumb_h, if active { 2 } else { 1 }, if active { pal.accent } else { pal.line_strong });
            ty += thumb_h + 14;
        }

        // Speaker notes strip (68px at bottom of stage pane)
        let notes_h = if spec.show_notes && wh > 260 { 68 } else { 0 };
        let stage_area_w = lo.viewport.w - rail_w;
        let stage_area_h = wh - notes_h;
        let cw = min(768, max(240, stage_area_w - 64));
        let ch = min((cw * 9) / 16, max(120, stage_area_h - 40));
        let cx = rail_w + max(16, (stage_area_w - cw) / 2);
        let cy = wy + max(16, (stage_area_h - ch) / 2);
        raster::fill_rect(c, cx, cy, cw, ch, pal.page_sheet);
        raster::stroke_rect(c, cx, cy, cw, ch, 1, pal.line_strong);

        // Render active slide elements scaled to stage rect
        for el in deck.elements {
            if el.slide_index != deck.active_slide { continue; }
            let ex = cx + ((el.x * cw) / deck.stage_w) as i64;
            let ey = cy + ((el.y * ch) / deck.stage_h) as i64;
            let ew = max(8, ((el.w * cw) / deck.stage_w) as i64);
            let eh = max(6, ((el.h * ch) / deck.stage_h) as i64);
            if ex + ew <= cx + cw && ey + eh <= cy + ch {
                raster::fill_rounded_rect(c, ex, ey, ew, eh, 3, pal.panel_soft);
                raster::stroke_rect(c, ex, ey, ew, eh, 1, pal.line_strong);
                if el.text.len > 0 {
                    raster::draw_text_clipped(c, ex + 8, ey + 8, el.text[..], 14, pal.ink, ex + 4, ey + 4, ex + ew - 4, ey + eh - 4);
                }
            }
        }

        if notes_h > 0 {
            let ny = wy + stage_area_h;
            raster::fill_rect(c, rail_w, ny, stage_area_w, notes_h, pal.panel);
            raster::fill_rect(c, rail_w, ny, stage_area_w, 1, pal.line);
            raster::draw_text(c, rail_w + 16, ny + 12, "Speaker Notes", 11, pal.muted);
        }
    }

    // 4. Status bar (30px) + top hairline
    raster::fill_rect(c, lo.status_bar.x, lo.status_bar.y, lo.status_bar.w, lo.status_bar.h, pal.panel);
    raster::fill_rect(c, 0, lo.status_bar.y, lo.viewport.w, 1, pal.line);
    raster::draw_text(c, 14, lo.status_bar.y + 9, "Slide 1/2  16:9", 11, pal.muted);
    if lo.viewport.w >= 360 { raster::draw_text(c, lo.viewport.w - 64, lo.status_bar.y + 9, "100%", 11, pal.muted); }
    return true;
}
