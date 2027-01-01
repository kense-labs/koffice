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
        if ov.active_dialog == ui_dialogs::DIALOG_PASSWORD {
            raster::fill_rect(c, 0, 0, c.width / c.dpr, c.height / c.dpr, raster::rgba(15, 23, 42, 110));
        }
        let dw = min(420, max(260, (c.width / c.dpr) - 64));
        let dh = 210;
        let dx = ((c.width / c.dpr) - dw) / 2;
        let dy = max(48, ((c.height / c.dpr) - dh) / 2);
        raster::box_shadow(c, dx, dy, dw, dh, 0, 8, 24, raster::rgba(15, 23, 42, if pal.dark { 110 } else { 42 }));
        raster::fill_rounded_rect(c, dx, dy, dw, dh, 8, pal.panel);
        raster::stroke_rounded_rect(c, dx, dy, dw, dh, 8, 2, pal.blue);
        let dtitle = ui_dialogs::dialog_title(locale, ov.active_dialog);
        raster::draw_text_clipped(c, dx + 18, dy + 16, dtitle, 14, pal.ink, dx + 14, dy + 12, dx + dw - 14, dy + 40);
        raster::fill_rect(c, dx + 14, dy + 44, dw - 28, 1, pal.line);

        if ov.active_dialog == ui_dialogs::DIALOG_FIND_REPLACE {
            raster::fill_rounded_rect(c, dx + 18, dy + 58, dw - 36, 30, 4, pal.panel_soft);
            raster::stroke_rounded_rect(c, dx + 18, dy + 58, dw - 36, 30, 4, 1, if ov.focus_index == 0 { pal.blue } else { pal.line_strong });
            let fq = if ov.find_query.len > 0 { ov.find_query[..] } else { i18n::msg(locale, "action.find") };
            raster::draw_text_clipped(c, dx + 26, dy + 66, fq, 12, pal.ink, dx + 20, dy + 60, dx + dw - 24, dy + 84);

            raster::fill_rounded_rect(c, dx + 18, dy + 100, dw - 36, 30, 4, pal.panel_soft);
            raster::stroke_rounded_rect(c, dx + 18, dy + 100, dw - 36, 30, 4, 1, if ov.focus_index == 1 { pal.blue } else { pal.line_strong });
            let rq = if ov.replace_text.len > 0 { ov.replace_text[..] } else { i18n::msg(locale, "action.replace") };
            raster::draw_text_clipped(c, dx + 26, dy + 108, rq, 12, pal.ink, dx + 20, dy + 102, dx + dw - 24, dy + 126);
        }
        if ov.active_dialog == ui_dialogs::DIALOG_PASSWORD {
            let prompt = if ov.password_mode == 1 {
                if locale == i18n::LOCALE_EN_US { "Enter password to encrypt document (AES-256):" } else { "输入密码加密当前文档 (AES-256)：" }
            } else {
                if locale == i18n::LOCALE_EN_US { "This file is encrypted. Enter password:" } else { "此文档受密码保护，请输入打开密码：" }
            };
            raster::draw_text_clipped(c, dx + 18, dy + 56, prompt, 12, pal.body, dx + 14, dy + 52, dx + dw - 14, dy + 76);
            raster::fill_rounded_rect(c, dx + 18, dy + 82, dw - 36, 32, 4, pal.panel_soft);
            raster::stroke_rounded_rect(c, dx + 18, dy + 82, dw - 36, 32, 4, 1, if ov.password_error { pal.red } else { pal.blue });
            var mask: u8[>..] = [];
            for _ in min(ov.password_input.len, 32) { mask.append("•"); }
            let disp = if mask.len > 0 { mask[..] } else if locale == i18n::LOCALE_EN_US { "Password" } else { "请输入密码" };
            raster::draw_text_clipped(c, dx + 26, dy + 90, disp, 13,
                if mask.len > 0 { pal.ink } else { pal.muted }, dx + 20, dy + 84, dx + dw - 24, dy + 112);
            if ov.password_error {
                let err = if locale == i18n::LOCALE_EN_US { "Incorrect or empty password." } else { "密码错误或为空，请重试。" };
                raster::draw_text_clipped(c, dx + 18, dy + 122, err, 11, pal.red, dx + 14, dy + 118, dx + dw - 14, dy + 142);
            }
        }
        let word_search = surface == kgpui_theme::SURFACE_DOCUMENT && ov.active_dialog == ui_dialogs::DIALOG_FIND_REPLACE;
        if word_search {
            raster::fill_rounded_rect(c,dx+16,dy+dh-44,min(76,dw-198),28,4,pal.panel_soft);
            raster::button_text(c,dx+16,dy+dh-44,min(76,dw-198),28,if locale == i18n::LOCALE_EN_US { "Next" } else { "下一处" },11,pal.ink);
        }
        // Confirm / Cancel footer buttons (precisely centered labels)
        let cancel_lbl = i18n::msg(locale, "action.cancel");
        raster::fill_rounded_rect(c, dx + dw - 178, dy + dh - 44, 76, 28, 4, pal.panel_soft);
        raster::button_text(c, dx + dw - 178, dy + dh - 44, 76, 28, cancel_lbl, 11, pal.ink);
        raster::fill_rounded_rect(c, dx + dw - 92, dy + dh - 44, 76, 28, 4, pal.blue);
        let label = if word_search { if locale == i18n::LOCALE_EN_US { "Replace all" } else { "全部替换" } }
            else { i18n::msg(locale,"action.confirm") };
        raster::button_text(c, dx + dw - 92, dy + dh - 44, 76, 28, label, 11, raster::rgb(255,255,255));
    }

    // 3. Context Menu Popover
    if cm.open && cm.items.len > 0 {
        raster::box_shadow(c, cm.x, cm.y, cm.w, cm.h, 0, 6, 16, raster::rgba(15, 23, 42, if pal.dark { 100 } else { 36 }));
        raster::fill_rounded_rect(c, cm.x, cm.y, cm.w, cm.h, 6, pal.panel);
        raster::stroke_rounded_rect(c, cm.x, cm.y, cm.w, cm.h, 6, 1, pal.line_strong);
        for i in cm.items.len {
            let iy = cm.y + 6 + i * 30;
            let dis = cm.items[i].disabled;
            if i == cm.selected && !dis {
                raster::fill_rounded_rect(c, cm.x + 4, iy, cm.w - 8, 26, 4, pal.panel_strong);
            }
            let lbl = ui_context::item_label(cm, i, locale);
            raster::draw_text_clipped(c, cm.x + 12, iy + 7, lbl, 11, if dis { pal.muted } else { pal.ink },
                cm.x + 8, iy + 2, cm.x + cm.w - 8, iy + 26);
            if cm.items[i].separator_after && i + 1 < cm.items.len {
                raster::fill_rect(c, cm.x + 10, iy + 28, cm.w - 20, 1, pal.line);
            }
        }
    }
}

const FILE_MENU_W: i64 = 196;
const FILE_MENU_ITEMS: i64 = 9;

fn file_menu_rect(win_w: i64) -> i64, i64, i64, i64 {
    let x = max(8, win_w - FILE_MENU_W - 12);
    return x, 34, FILE_MENU_W, FILE_MENU_ITEMS * 30 + 12;
}

fn file_menu_hit(win_w: i64, px: i64, py: i64) -> i64 {
    let mx, my, mw, mh = file_menu_rect(win_w);
    if px < mx || px >= mx + mw || py < my + 6 || py >= my + mh - 6 { return -1; }
    let idx = (py - (my + 6)) / 30;
    if idx < 0 || idx >= FILE_MENU_ITEMS { return -1; }
    return idx;
}

fn render_file_menu(c: raster::Canvas&, theme_mode: i64, surface: i64, english: bool, win_w: i64, hover: i64) {
    let pal = kgpui_theme::palette(theme_mode, surface);
    let mx, my, mw, mh = file_menu_rect(win_w);
    raster::box_shadow(c, mx, my, mw, mh, 0, 6, 18, raster::rgba(15, 23, 42, if pal.dark { 100 } else { 36 }));
    raster::fill_rounded_rect(c, mx, my, mw, mh, 6, pal.panel);
    raster::stroke_rounded_rect(c, mx, my, mw, mh, 6, 1, pal.line_strong);
    // Keep items 0..4 at exact historical y-offsets; append New / Open / Save As / Export PDF as 5..8.
    let labels: const u8[:][9] = if english {
        ["Save (Cmd+S)", "Find & Replace", "Toggle Theme", "Switch Language", "Document Password",
         "New Document (Cmd+N)", "Open File... (Cmd+O)", "Save As...", "Export to PDF..."]
    } else {
        ["保存 (Cmd+S)", "查找与替换", "切换深浅主题", "切换中英文", "文档加密保护",
         "新建空白文档 (Cmd+N)", "打开文件... (Cmd+O)", "另存为...", "导出为 PDF..."]
    };
    for i in FILE_MENU_ITEMS {
        let iy = my + 6 + i * 30;
        if i == hover {
            raster::fill_rounded_rect(c, mx + 4, iy, mw - 8, 26, 4, pal.panel_strong);
        }
        raster::draw_text_clipped(c, mx + 12, iy + 7, labels[i], 12, pal.ink, mx + 8, iy + 2, mx + mw - 8, iy + 26);
        if i == 1 || i == 4 || i == 7 {
            raster::fill_rect(c, mx + 10, iy + 28, mw - 20, 1, pal.line);
        }
    }
}
