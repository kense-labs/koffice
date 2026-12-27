import std;
import kgpui;
import koffice_i18n;
import koffice_ui;

fn test_shortcut_dispatcher_ime_and_modal_guards() {
    let doc = kgpui_theme::SURFACE_DOCUMENT;
    let xls = kgpui_theme::SURFACE_SPREADSHEET;
    let md = kgpui_theme::SURFACE_MARKDOWN;

    // Standard shortcuts
    assert(ui_shortcuts::dispatch_shortcut(doc, "z", ui_shortcuts::MOD_CMD, false, false) == ui_shortcuts::CMD_UNDO);
    assert(ui_shortcuts::dispatch_shortcut(doc, "z", ui_shortcuts::MOD_CMD | ui_shortcuts::MOD_SHIFT, false, false) == ui_shortcuts::CMD_REDO);
    assert(ui_shortcuts::dispatch_shortcut(doc, "y", ui_shortcuts::MOD_CMD, false, false) == ui_shortcuts::CMD_REDO);
    assert(ui_shortcuts::dispatch_shortcut(doc, "s", ui_shortcuts::MOD_CMD, false, false) == ui_shortcuts::CMD_SAVE);
    assert(ui_shortcuts::dispatch_shortcut(md, "S", ui_shortcuts::MOD_CMD, false, false) == ui_shortcuts::CMD_SAVE);
    assert(ui_shortcuts::dispatch_shortcut(md, "S", ui_shortcuts::MOD_CMD | ui_shortcuts::MOD_SHIFT, false, false) == ui_shortcuts::CMD_NONE);
    assert(ui_shortcuts::dispatch_shortcut(doc, "f", ui_shortcuts::MOD_CMD, false, false) == ui_shortcuts::CMD_FIND);
    assert(ui_shortcuts::dispatch_shortcut(doc, "h", ui_shortcuts::MOD_CMD, false, false) == ui_shortcuts::CMD_REPLACE);
    assert(ui_shortcuts::dispatch_shortcut(doc, "b", ui_shortcuts::MOD_CMD, false, false) == ui_shortcuts::CMD_BOLD);
    assert(ui_shortcuts::dispatch_shortcut(doc, "F1", ui_shortcuts::MOD_CMD, false, false) == ui_shortcuts::CMD_TOGGLE_RIBBON);
    assert(ui_shortcuts::dispatch_shortcut(xls, "F2", 0, false, false) == ui_shortcuts::CMD_EDIT_CELL);
    assert(ui_shortcuts::dispatch_shortcut(doc, "F2", 0, false, false) == ui_shortcuts::CMD_NONE);
    assert(ui_shortcuts::dispatch_shortcut(md, "3", ui_shortcuts::MOD_CMD, false, false) == ui_shortcuts::CMD_MD_SPLIT);

    // IME blocks ALL shortcuts including Escape and Cmd+Z!
    assert(ui_shortcuts::dispatch_shortcut(doc, "z", ui_shortcuts::MOD_CMD, true, false) == ui_shortcuts::CMD_NONE);
    assert(ui_shortcuts::dispatch_shortcut(doc, "Escape", 0, true, true) == ui_shortcuts::CMD_NONE);

    // Modal dialog blocks editing shortcuts, allows Escape!
    assert(ui_shortcuts::dispatch_shortcut(doc, "s", ui_shortcuts::MOD_CMD, false, true) == ui_shortcuts::CMD_NONE);
    assert(ui_shortcuts::dispatch_shortcut(doc, "Escape", 0, false, true) == ui_shortcuts::CMD_ESCAPE);
}

fn test_dialogs_focus_trap_layered_escape_and_context_menus() {
    var ov = ui_dialogs::OverlayState { .. };
    assert(ui_dialogs::top_layer(ov) == ui_dialogs::LAYER_NONE);

    // Open task pane, then modal dialog, then context menu -> Escape dismisses strictly top-down!
    assert(ui_dialogs::open_pane(ov, ui_dialogs::PANE_REVIEW_COMMENTS));
    assert(ui_dialogs::top_layer(ov) == ui_dialogs::LAYER_TASK_PANE);
    assert(ui_dialogs::open_dialog(ov, ui_dialogs::DIALOG_FIND_REPLACE));
    assert(ui_dialogs::top_layer(ov) == ui_dialogs::LAYER_MODAL_DIALOG);
    assert(ui_dialogs::dialog_title(i18n::LOCALE_ZH_CN, ov.active_dialog) == "查找和替换");
    assert(ui_dialogs::dialog_title(i18n::LOCALE_EN_US, ov.active_dialog) == "Find and Replace");

    // Focus trap cycles 0 -> 1 -> 2 -> 3 -> 4 -> 0 and reverse 0 -> 4
    assert(ui_dialogs::trap_focus_step(ov, false) == 1);
    assert(ui_dialogs::trap_focus_step(ov, true) == 0);
    assert(ui_dialogs::trap_focus_step(ov, true) == 4);

    ov.context_menu_open = true;
    // IME active blocks Escape dismiss
    assert(ui_dialogs::dismiss_top_layer(ov, true) == ui_dialogs::LAYER_NONE);
    assert(ui_dialogs::dismiss_top_layer(ov, false) == ui_dialogs::LAYER_CONTEXT_MENU);
    assert(ui_dialogs::dismiss_top_layer(ov, false) == ui_dialogs::LAYER_MODAL_DIALOG);
    assert(ui_dialogs::dismiss_top_layer(ov, false) == ui_dialogs::LAYER_TASK_PANE);
    assert(ui_dialogs::dismiss_top_layer(ov, false) == ui_dialogs::LAYER_NONE);

    // Context menu across all 5 surfaces + viewport clamping at bottom-right corner
    var cm = ui_context::ContextMenu { .. };
    for surf in 5 {
        ui_context::open_for_surface(cm, surf, 1250, 780, 1280, 800);
        assert(cm.open && cm.items.len >= 6);
        assert(cm.x >= 0 && cm.x + cm.w <= 1280);
        assert(cm.y >= 0 && cm.y + cm.h <= 800);
        let lbl_zh = ui_context::item_label(cm, 3, i18n::LOCALE_ZH_CN);
        let lbl_en = ui_context::item_label(cm, 3, i18n::LOCALE_EN_US);
        assert(lbl_zh.len > 0 && lbl_en.len > 0 && lbl_zh != lbl_en);
        assert(ui_context::move_selection(cm, -1) == cm.items.len - 1);
        assert(ui_context::move_selection(cm, 1) == 0);
    }
}
