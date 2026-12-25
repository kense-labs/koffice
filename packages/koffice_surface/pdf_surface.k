// Embeddable Controlled KGPUI PDF Surface Widget.
// Renders exact aster-office PDF chrome: top header bar + 40px PDF toolbar,
// left thumbnail rail (176px desktop, drawer-hidden at <=640px mobile),
// centered PDF page canvas with annotations & PdfEvidenceOverlay highlights,
// and 30px status bar.
namespace koffice_surface;
import std;
import koffice_raster;
import kgpui;
import koffice_pdf;

struct PdfSurfaceSpec {
    width: i64 = 1280,
    height: i64 = 800,
    theme_mode: i64 = kgpui_theme::THEME_LIGHT,
    ribbon_collapsed: bool = false,
    show_thumbnails: bool = true,
}

fn render_pdf_surface(
    c: raster::Canvas&,
    spec: PdfSurfaceSpec,
    doc: const pdf::PdfDocument&
) -> bool {
    let pal = kgpui_theme::palette(spec.theme_mode, kgpui_theme::SURFACE_PDF);
    let lo = kgpui_layout::compute_chrome(spec.width, spec.height, spec.ribbon_collapsed);
    if !raster::init(c, lo.viewport.w, lo.viewport.h, pal.bg) { return false; }

    // 1. Top bar (36px) aligned with Office chrome + accent indicator
    raster::fill_rect(c, lo.ribbon_tabs.x, lo.ribbon_tabs.y, lo.ribbon_tabs.w, lo.ribbon_tabs.h, pal.panel);
    raster::fill_rounded_rect(c, 12, 4, 62, 28, kgpui_theme::RADIUS_ROW, pal.panel_strong);
    raster::draw_text(c, 24, 11, "PDF", 12, pal.ink);
    raster::fill_rect(c, 16, 30, 54, 2, pal.accent);
    if lo.viewport.w >= 480 {
        raster::fill_rounded_rect(c, lo.viewport.w - 96, 5, 84, 26, kgpui_theme::RADIUS_SEGMENT_PILL, pal.blue);
    }
    raster::fill_rect(c, 0, lo.ribbon_tabs.h - 1, lo.viewport.w, 1, pal.line);

    // 2. 40px PDF Toolbar inside command band
    if lo.ribbon_panel.h > 0 {
        raster::fill_rect(c, lo.ribbon_panel.x, lo.ribbon_panel.y, lo.ribbon_panel.w, lo.ribbon_panel.h, pal.panel);
        // 5 annotation tool pills + icons + search box
        var tx = 14;
        for ti in 6 {
            if tx + 34 > lo.viewport.w - 160 { break; }
            let col = if ti == doc.active_tool { pal.panel_strong } else { pal.panel_soft };
            raster::fill_rounded_rect(c, tx, lo.ribbon_panel.y + 14, 30, 28, 6, col);
            let ic = if ti == 1 { raster::ICON_HIGHLIGHT } else if ti == 2 { raster::ICON_UNDERLINE } else if ti == 5 { raster::ICON_COMMENT } else { raster::ICON_SEARCH };
            raster::draw_icon(c, ic, tx + 8, lo.ribbon_panel.y + 21, 14, pal.ink);
            tx += 36;
        }
        if lo.viewport.w >= 640 {
            raster::fill_rounded_rect(c, lo.viewport.w - 220, lo.ribbon_panel.y + 14, 140, 28, 6, pal.panel_soft);
            raster::draw_text(c, lo.viewport.w - 208, lo.ribbon_panel.y + 22, "Search...", 11, pal.muted);
        }
        raster::fill_rect(c, 0, lo.ribbon_panel.y + lo.ribbon_panel.h - 1, lo.viewport.w, 1, pal.line);
    }

    // 3. Workspace: Thumbnail Rail (hidden <= 640px mobile drawer) + Centered PDF Page + Evidence Overlay
    let wy = lo.workspace.y;
    let wh = lo.workspace.h;
    let rail_w = if spec.show_thumbnails && lo.viewport.w > 640 { 176 } else { 0 };
    if rail_w > 0 {
        raster::fill_rect(c, 0, wy, rail_w, wh, pal.panel);
        raster::fill_rect(c, rail_w - 1, wy, 1, wh, pal.line);
        let tw = 112;
        let th = 148;
        var ty = wy + 18;
        let npages = max(1, min(doc.pages.len, 4));
        for pi in npages {
            if ty + th > wy + wh - 12 { break; }
            raster::fill_rect(c, 32, ty, tw, th, pal.page_sheet);
            let active = pi == doc.active_page;
            raster::stroke_rect(c, 32, ty, tw, th, if active { 2 } else { 1 }, if active { pal.blue } else { pal.line_strong });
            ty += th + 16;
        }
    }

    let area_w = lo.viewport.w - rail_w;
    let pw = min(595, max(220, area_w - 64));
    let ph = min(max(120, wh - 32), (pw * 842) / 595);
    let px = rail_w + max(16, (area_w - pw) / 2);
    let py = wy + max(16, (wh - ph) / 2);
    raster::fill_rect(c, px, py, pw, ph, pal.page_sheet);
    raster::stroke_rect(c, px, py, pw, ph, 1, pal.line_strong);

    // Draw decoded PDF vector paths & positioned AA text runs for active page
    let page_w_pt: f64 = if doc.active_page >= 0 && doc.active_page < doc.pages.len && doc.pages[doc.active_page].width_pt > 0 {
        doc.pages[doc.active_page].width_pt
    } else { 595.0 };
    let page_h_pt: f64 = if doc.active_page >= 0 && doc.active_page < doc.pages.len && doc.pages[doc.active_page].height_pt > 0 {
        doc.pages[doc.active_page].height_pt
    } else { 842.0 };
    let sx = pw / page_w_pt;
    let sy = ph / page_h_pt;
    for cmd in doc.draw_cmds {
        if cmd.page_index != doc.active_page { continue; }
        let cr = ((cmd.color_rgb >> 16) & 0xFF) as! u8;
        let cg = ((cmd.color_rgb >> 8) & 0xFF) as! u8;
        let cb = (cmd.color_rgb & 0xFF) as! u8;
        let col = raster::rgb(cr, cg, cb);
        if cmd.kind == pdf::DRAW_FILL_RECT {
            let rx = px + (cmd.x * sx) as i64;
            let ry = py + ((page_h_pt - (cmd.y + cmd.h)) * sy) as i64;
            let rw = max(1, (cmd.w * sx) as i64);
            let rh = max(1, (cmd.h * sy) as i64);
            if rx >= px && ry >= py && rx + rw <= px + pw && ry + rh <= py + ph {
                raster::fill_rect(c, rx, ry, rw, rh, col);
            }
        } else if cmd.kind == pdf::DRAW_STROKE_RECT {
            let rx = px + (cmd.x * sx) as i64;
            let ry = py + ((page_h_pt - (cmd.y + cmd.h)) * sy) as i64;
            let rw = max(1, (cmd.w * sx) as i64);
            let rh = max(1, (cmd.h * sy) as i64);
            let sw = max(1, (cmd.stroke_pt * sx) as i64);
            if rx >= px && ry >= py && rx + rw <= px + pw && ry + rh <= py + ph {
                raster::stroke_rect(c, rx, ry, rw, rh, sw, col);
            }
        } else if cmd.kind == pdf::DRAW_LINE {
            let x0 = px + (cmd.x * sx) as i64;
            let y0 = py + ((page_h_pt - cmd.y) * sy) as i64;
            let x1 = px + (cmd.w * sx) as i64;
            let y1 = py + ((page_h_pt - cmd.h) * sy) as i64;
            let sw = max(1, (cmd.stroke_pt * sx) as i64);
            let lx = min(x0, x1); let ly = min(y0, y1);
            let lw = max(sw, abs(x1 - x0)); let lh = max(sw, abs(y1 - y0));
            if lx >= px && ly >= py && lx + lw <= px + pw && ly + lh <= py + ph {
                raster::fill_rect(c, lx, ly, lw, lh, col);
            }
        } else if cmd.kind == pdf::DRAW_TEXT && cmd.text_len > 0 {
            let tx = px + (cmd.x * sx) as i64;
            let ty = py + ((page_h_pt - cmd.y - cmd.font_pt) * sy) as i64;
            let fpx = max(9, min(32, (cmd.font_pt * sy) as i64));
            let txt = doc.cmd_text_pool[cmd.text_off..cmd.text_off + cmd.text_len];
            raster::draw_text_clipped(c, tx, ty, txt, fpx, col, px + 4, py + 4, px + pw - 4, py + ph - 4);
        }
    }

    // Draw annotations on active page
    for a in doc.annotations {
        if a.deleted || a.page_index != doc.active_page { continue; }
        let ax = px + (a.x * pw) as i64;
        let ay = py + (a.y * ph) as i64;
        let aw = max(8, (a.w * pw) as i64);
        let ah = max(6, (a.h * ph) as i64);
        if ax + aw <= px + pw && ay + ah <= py + ph {
            raster::stroke_rect(c, ax, ay, aw, ah, 2, raster::rgb(0xE0, 0xA8, 0x00));
        }
    }

    // Draw PdfEvidenceOverlay regions & labels on active page
    for ev in doc.evidence {
        if ev.page_index != doc.active_page { continue; }
        let ex = px + (ev.x_norm * pw) as i64;
        let ey = py + (ev.y_norm * ph) as i64;
        let ew = max(8, (ev.w_norm * pw) as i64);
        let eh = max(8, (ev.h_norm * ph) as i64);
        if ex + ew <= px + pw && ey + eh <= py + ph {
            raster::stroke_rect(c, ex, ey, ew, eh, if ev.active { 3 } else { 1 }, pal.blue);
            if ev.label.len > 0 {
                raster::draw_text_clipped(c, ex + 6, ey + 6, ev.label[..], 12, pal.ink, ex + 2, ey + 2, ex + ew - 4, ey + eh - 2);
            }
        }
    }

    // 4. Status bar (30px) + top hairline
    raster::fill_rect(c, lo.status_bar.x, lo.status_bar.y, lo.status_bar.w, lo.status_bar.h, pal.panel);
    raster::fill_rect(c, 0, lo.status_bar.y, lo.viewport.w, 1, pal.line);
    raster::draw_text(c, 14, lo.status_bar.y + 9, "Page 1/1  PDF", 11, pal.muted);
    if lo.viewport.w >= 360 { raster::draw_text(c, lo.viewport.w - 64, lo.status_bar.y + 9, "100%", 11, pal.muted); }
    return true;
}
