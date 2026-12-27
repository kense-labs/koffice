// KOffice Keyboard Shortcut Dispatcher with IME & Modal Dialog Policy Guard.
// Covers global & surface-specific Cmd/Ctrl, Shift, F1/F2, PageUp/PageDown, Escape bindings.
namespace ui_shortcuts;
import std;
import koffice_policy;
import kgpui;

const MOD_CMD: i64 = 1;    // macOS Cmd or Win/Linux Ctrl
const MOD_SHIFT: i64 = 2;
const MOD_ALT: i64 = 4;

const CMD_NONE: i64 = 0;
const CMD_UNDO: i64 = 1;
const CMD_REDO: i64 = 2;
const CMD_SAVE: i64 = 3;
const CMD_FIND: i64 = 4;
const CMD_REPLACE: i64 = 5;
const CMD_BOLD: i64 = 6;
const CMD_ITALIC: i64 = 7;
const CMD_UNDERLINE: i64 = 8;
const CMD_INSERT_LINK: i64 = 9;
const CMD_TOGGLE_RIBBON: i64 = 10;
const CMD_ZOOM_IN: i64 = 11;
const CMD_ZOOM_OUT: i64 = 12;
const CMD_ZOOM_RESET: i64 = 13;
const CMD_EDIT_CELL: i64 = 14;
const CMD_PREV_PAGE: i64 = 15;
const CMD_NEXT_PAGE: i64 = 16;
const CMD_ESCAPE: i64 = 17;
const CMD_MD_VISUAL: i64 = 18;
const CMD_MD_SOURCE: i64 = 19;
const CMD_MD_SPLIT: i64 = 20;
const CMD_EXPORT_PDF: i64 = 21;
const CMD_NEW_TAB: i64 = 22;
const CMD_CLOSE_TAB: i64 = 23;
const CMD_TOGGLE_THEME: i64 = 24;

// Resolve a key combo into a semantic command ID, strictly obeying Z3 `shortcut_dispatch_allowed`.
fn dispatch_shortcut(
    surface: i64,
    key: const u8[:],
    mods: i64,
    ime_composing: bool,
    dialog_open: bool
) -> i64 {
    let is_esc = key == "Escape" || key == "Esc";
    if !policy::shortcut_dispatch_allowed(ime_composing, dialog_open, is_esc) {
        return CMD_NONE;
    }
    if is_esc { return CMD_ESCAPE; }

    let has_cmd = (mods & MOD_CMD) != 0;
    let has_shift = (mods & MOD_SHIFT) != 0;

    if has_cmd {
        if key == "z" || key == "Z" {
            return if has_shift { CMD_REDO } else { CMD_UNDO };
        }
        if key == "y" || key == "Y" { return CMD_REDO; }
        if (key == "s" || key == "S") && mods == MOD_CMD { return CMD_SAVE; }
        if key == "f" || key == "F" { return CMD_FIND; }
        if key == "h" || key == "H" { return CMD_REPLACE; }
        if key == "b" || key == "B" { return CMD_BOLD; }
        if key == "i" || key == "I" { return CMD_ITALIC; }
        if key == "u" || key == "U" { return CMD_UNDERLINE; }
        if key == "k" || key == "K" { return CMD_INSERT_LINK; }
        if key == "p" || key == "P" { return CMD_EXPORT_PDF; }
        if key == "t" || key == "T" { return CMD_NEW_TAB; }
        if key == "w" || key == "W" { return CMD_CLOSE_TAB; }
        if key == "F1" { return CMD_TOGGLE_RIBBON; }
        if key == "=" || key == "+" { return CMD_ZOOM_IN; }
        if key == "-" { return CMD_ZOOM_OUT; }
        if key == "0" { return CMD_ZOOM_RESET; }
        if surface == kgpui_theme::SURFACE_MARKDOWN {
            if key == "1" { return CMD_MD_VISUAL; }
            if key == "2" { return CMD_MD_SOURCE; }
            if key == "3" { return CMD_MD_SPLIT; }
        }
        if has_shift && (key == "d" || key == "D") { return CMD_TOGGLE_THEME; }
        return CMD_NONE;
    }

    if key == "F2" && surface == kgpui_theme::SURFACE_SPREADSHEET { return CMD_EDIT_CELL; }
    if key == "PageUp" { return CMD_PREV_PAGE; }
    if key == "PageDown" { return CMD_NEXT_PAGE; }
    return CMD_NONE;
}
