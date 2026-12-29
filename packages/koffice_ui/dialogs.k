// KOffice Modal Dialogs, Side Task Panes, Focus Trap & Layered Escape Stack.
namespace ui_dialogs;
import std;
import koffice_policy;
import koffice_i18n;

const LAYER_NONE: i64 = 0;
const LAYER_CONTEXT_MENU: i64 = 1;
const LAYER_TASK_PANE: i64 = 2;
const LAYER_MODAL_DIALOG: i64 = 3;

const DIALOG_NONE: i64 = 0;
const DIALOG_FIND_REPLACE: i64 = 1;
const DIALOG_PAGE_SETUP: i64 = 2;
const DIALOG_INSERT_TABLE: i64 = 3;
const DIALOG_INSERT_LINK: i64 = 4;
const DIALOG_FORMAT_CELLS: i64 = 5;
const DIALOG_PDF_ORGANIZER: i64 = 6;
const DIALOG_PASSWORD: i64 = 8;

const PANE_NONE: i64 = 0;
const PANE_OUTLINE: i64 = 1;
const PANE_REVIEW_COMMENTS: i64 = 2;
const PANE_FORMAT_INSPECTOR: i64 = 3;

struct OverlayState {
    active_dialog: i64 = DIALOG_NONE,
    active_pane: i64 = PANE_NONE,
    context_menu_open: bool = false,
    focus_index: i64 = 0,
    focus_count: i64 = 0,
    // Find/Replace dialog fields
    find_query: u8[..128] = "",
    replace_text: u8[..128] = "",
    match_case: bool = false,
    // Insert Table dialog fields
    table_rows: i64 = 3,
    table_cols: i64 = 3,
    // Page Setup fields
    margin_mm: i64 = 25,
    landscape: bool = false,
    // Password / Encryption dialog fields
    password_input: u8[..64] = "",
    password_error: bool = false,
    password_mode: i64 = 0, // 0 = decrypt open, 1 = encrypt save
}

fn top_layer(st: const OverlayState&) -> i64 {
    if st.context_menu_open { return LAYER_CONTEXT_MENU; }
    if st.active_dialog != DIALOG_NONE { return LAYER_MODAL_DIALOG; }
    if st.active_pane != PANE_NONE { return LAYER_TASK_PANE; }
    return LAYER_NONE;
}

fn open_dialog(st: OverlayState&, kind: i64) -> bool {
    if kind < DIALOG_FIND_REPLACE || kind > DIALOG_PASSWORD { return false; }
    st.context_menu_open = false;
    st.active_dialog = kind;
    st.focus_index = 0;
    if kind == DIALOG_PASSWORD {
        st.password_input.clear();
        st.password_error = false;
    }
    st.focus_count = if kind == DIALOG_FIND_REPLACE { 5 }
        else if kind == DIALOG_PAGE_SETUP { 4 }
        else if kind == DIALOG_INSERT_TABLE { 4 }
        else { 3 };
    return policy::dialog_layer_ok(LAYER_MODAL_DIALOG);
}

fn open_pane(st: OverlayState&, pane: i64) -> bool {
    if pane < PANE_OUTLINE || pane > PANE_FORMAT_INSPECTOR { return false; }
    st.active_pane = pane;
    return policy::dialog_layer_ok(LAYER_TASK_PANE);
}

// Focus trap Tab / Shift+Tab cycling strictly inside the active modal dialog.
fn trap_focus_step(st: OverlayState&, reverse: bool) -> i64 {
    if st.active_dialog == DIALOG_NONE || st.focus_count <= 0 { return 0; }
    if reverse {
        st.focus_index = if st.focus_index <= 0 { st.focus_count - 1 } else { st.focus_index - 1 };
    } else {
        st.focus_index = (st.focus_index + 1) % st.focus_count;
    }
    return st.focus_index;
}

// Layered Escape dismiss: context menu -> modal dialog -> task pane.
// Returns dismissed layer ID (0 if nothing open).
fn dismiss_top_layer(st: OverlayState&, ime_composing: bool) -> i64 {
    if !policy::shortcut_dispatch_allowed(ime_composing, st.active_dialog != DIALOG_NONE, true) {
        return LAYER_NONE;
    }
    if st.context_menu_open {
        st.context_menu_open = false;
        return LAYER_CONTEXT_MENU;
    }
    if st.active_dialog != DIALOG_NONE {
        st.active_dialog = DIALOG_NONE;
        st.focus_index = 0;
        st.focus_count = 0;
        return LAYER_MODAL_DIALOG;
    }
    if st.active_pane != PANE_NONE {
        st.active_pane = PANE_NONE;
        return LAYER_TASK_PANE;
    }
    return LAYER_NONE;
}

fn dialog_title(locale: i64, kind: i64) -> const u8[:] {
    if kind == DIALOG_FIND_REPLACE { return i18n::msg(locale, "chrome.dialog.findTitle"); }
    if kind == DIALOG_PAGE_SETUP { return i18n::msg(locale, "chrome.dialog.pageSetupTitle"); }
    if kind == DIALOG_INSERT_TABLE { return i18n::msg(locale, "chrome.dialog.insertTableTitle"); }
    if kind == DIALOG_INSERT_LINK { return i18n::msg(locale, "chrome.dialog.insertLinkTitle"); }
    if kind == DIALOG_FORMAT_CELLS { return i18n::msg(locale, "chrome.dialog.formatCellsTitle"); }
    if kind == DIALOG_PDF_ORGANIZER { return i18n::msg(locale, "pdf.org.title"); }
    if kind == DIALOG_PASSWORD { return if locale == i18n::LOCALE_EN_US { "Document Password" } else { "文档密码保护" }; }
    return "";
}
