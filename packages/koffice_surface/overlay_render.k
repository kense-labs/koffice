// KGPUI Interactive Overlay Renderer: Modal Dialogs, Side Task Panes, and Context Menus.
namespace koffice_surface;
import std;
import koffice_raster;
import koffice_i18n;
import kgpui;
import koffice_ui;

fn render_overlays(
    c: raster::Canvas&,
    theme_mode: i64,
    surface: i64,
    locale: i64,
    ov: const ui_dialogs::OverlayState&,
    cm: const ui_context::ContextMenu&
) {
    let pal = kgpui_theme::palette(theme_mode, surface);

    // 1. Side Task Pane (right docked 260px)
    if ov.active_pane != ui_dialogs::PANE_NONE && (c.width / c.dpr) >= 760 {
        let pw = 260;
        let px = (c.width / c.dpr) - pw;
        let py = 104;
        let ph = max(80, (c.height / c.dpr) - 134);
        raster::fill_rect(c, px, py, pw, ph, pal.panel);
        raster::fill_rect(c, px, py, 1, ph, pal.line_strong);
        let ptitle = if ov.active_pane == ui_dialogs::PANE_OUTLINE { i18n::msg(locale, "chrome.pane.outline") }
            else { i18n::msg(locale, "chrome.pane.review") };
        raster::draw_text_clipped(c, px + 14, py + 12, ptitle, 13, pal.ink, px + 10, py + 8, (c.width / c.dpr) - 10, py + 34);
        raster::fill_rect(c, px + 12, py + 36, pw - 24, 1, pal.line);
    }

    // 2. Modal Dialog Card (centered with focus ring on active field)
    if ov.active_dialog != ui_dialogs::DIALOG_NONE {
        let dw = min(420, max(260, (c.width / c.dpr) - 64));
        let dh = 210;
        let dx = ((c.width / c.dpr) - dw) / 2;
        let dy = max(48, ((c.height / c.dpr) - dh) / 2);
        raster::fill_rounded_rect(c, dx, dy, dw, dh, 8, pal.panel);
        raster::stroke_rect(c, dx, dy, dw, dh, 2, pal.blue);
        let dtitle = ui_dialogs::dialog_title(locale, ov.active_dialog);
        raster::draw_text_clipped(c, dx + 18, dy + 16, dtitle, 14, pal.ink, dx + 14, dy + 12, dx + dw - 14, dy + 40);
        raster::fill_rect(c, dx + 14, dy + 44, dw - 28, 1, pal.line);

        if ov.active_dialog == ui_dialogs::DIALOG_FIND_REPLACE {
            raster::fill_rounded_rect(c, dx + 18, dy + 58, dw - 36, 30, 4, pal.panel_soft);
            raster::stroke_rect(c, dx + 18, dy + 58, dw - 36, 30, 1, if ov.focus_index == 0 { pal.blue } else { pal.line_strong });
            let fq = if ov.find_query.len > 0 { ov.find_query[..] } else { i18n::msg(locale, "action.find") };
            raster::draw_text_clipped(c, dx + 26, dy + 66, fq, 12, pal.ink, dx + 20, dy + 60, dx + dw - 24, dy + 84);

            raster::fill_rounded_rect(c, dx + 18, dy + 100, dw - 36, 30, 4, pal.panel_soft);
            raster::stroke_rect(c, dx + 18, dy + 100, dw - 36, 30, 1, if ov.focus_index == 1 { pal.blue } else { pal.line_strong });
            let rq = if ov.replace_text.len > 0 { ov.replace_text[..] } else { i18n::msg(locale, "action.replace") };
            raster::draw_text_clipped(c, dx + 26, dy + 108, rq, 12, pal.ink, dx + 20, dy + 102, dx + dw - 24, dy + 126);
        }
        let word_search = surface == kgpui_theme::SURFACE_DOCUMENT && ov.active_dialog == ui_dialogs::DIALOG_FIND_REPLACE;
        if word_search {
            raster::fill_rounded_rect(c,dx+16,dy+dh-44,min(76,dw-198),28,4,pal.panel_soft);
            raster::draw_text(c,dx+28,dy+dh-36,if locale == i18n::LOCALE_EN_US { "Next" } else { "下一处" },11,pal.ink);
        }
        // Confirm / Cancel footer buttons
        raster::fill_rounded_rect(c, dx + dw - 178, dy + dh - 44, 76, 28, 4, pal.panel_soft);
        raster::draw_text(c, dx + dw - 160, dy + dh - 36, i18n::msg(locale, "action.cancel"), 11, pal.ink);
        raster::fill_rounded_rect(c, dx + dw - 92, dy + dh - 44, 76, 28, 4, pal.blue);
        let label = if word_search { if locale == i18n::LOCALE_EN_US { "Replace all" } else { "全部替换" } }
            else { i18n::msg(locale,"action.confirm") };
        raster::draw_text(c,dx+dw-(if word_search { 83 } else { 74 }),dy+dh-36,label,11,raster::rgb(255,255,255));
    }

    // 3. Context Menu Popover
    if cm.open && cm.items.len > 0 {
        raster::fill_rounded_rect(c, cm.x, cm.y, cm.w, cm.h, 6, pal.panel);
        raster::stroke_rect(c, cm.x, cm.y, cm.w, cm.h, 1, pal.line_strong);
        for i in cm.items.len {
            let iy = cm.y + 6 + i * 30;
            if i == cm.selected {
                raster::fill_rounded_rect(c, cm.x + 4, iy, cm.w - 8, 26, 4, pal.panel_strong);
            }
            let lbl = ui_context::item_label(cm, i, locale);
            raster::draw_text_clipped(c, cm.x + 12, iy + 7, lbl, 11, pal.ink, cm.x + 8, iy + 2, cm.x + cm.w - 8, iy + 26);
        }
    }
}
