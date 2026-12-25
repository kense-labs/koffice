// KOffice Surface-Aware Context Menus with Viewport Clamping & Roving Keyboard Selection.
namespace ui_context;
import std;
import koffice_i18n;
import kgpui;

struct MenuItem {
    cmd_id: i64 = 0,
    label_key: u8[..48] = "",
    separator_after: bool = false,
    disabled: bool = false,
}

root struct ContextMenu {
    open: bool = false,
    x: i64 = 0,
    y: i64 = 0,
    w: i64 = 210,
    h: i64 = 0,
    selected: i64 = 0,
    items: MenuItem[>..] = [],
}

fn push_item(m: ContextMenu&, cmd_id: i64, key: const u8[:], sep: bool) {
    var it = MenuItem { cmd_id: cmd_id, separator_after: sep, disabled: false, .. };
    it.label_key.append(key[..min(key.len, 48)]);
    m.items.push(it);
}

// Build a surface-specific context menu clamped cleanly inside (win_w, win_h).
fn open_for_surface(m: ContextMenu&, surface: i64, req_x: i64, req_y: i64, win_w: i64, win_h: i64) {
    m.items.clear();
    m.open = true;
    m.selected = 0;
    m.w = 210;

    // Common clipboard actions
    push_item(m, 101, "action.cut", false);
    push_item(m, 102, "action.copy", false);
    push_item(m, 103, "action.paste", true);

    if surface == kgpui_theme::SURFACE_DOCUMENT {
        push_item(m, 201, "doc.insert.comment", false);
        push_item(m, 202, "doc.insert.hyperlink", false);
        push_item(m, 203, "doc.font.clearFormat", false);
    } else if surface == kgpui_theme::SURFACE_SPREADSHEET {
        push_item(m, 301, "sheet.row.insert", false);
        push_item(m, 302, "sheet.col.insert", false);
        push_item(m, 303, "sheet.cell.merge", false);
        push_item(m, 304, "chrome.dialog.formatCellsTitle", false);
    } else if surface == kgpui_theme::SURFACE_PRESENTATION {
        push_item(m, 401, "slide.duplicate", false);
        push_item(m, 402, "slide.arrange.bringFront", false);
        push_item(m, 403, "slide.arrange.sendBack", false);
        push_item(m, 404, "slide.arrange.group", false);
    } else if surface == kgpui_theme::SURFACE_MARKDOWN {
        push_item(m, 501, "markdown.fmt.bold", false);
        push_item(m, 502, "markdown.fmt.inlineCode", false);
        push_item(m, 503, "markdown.fmt.taskList", false);
    } else {
        push_item(m, 601, "pdf.annot.highlight", false);
        push_item(m, 602, "pdf.annot.note", false);
        push_item(m, 603, "pdf.redact.propose", false);
        push_item(m, 604, "pdf.org.rotateRight", false);
    }

    m.h = m.items.len * 30 + 12;
    let max_x = max(0, win_w - m.w - 8);
    let max_y = max(0, win_h - m.h - 8);
    m.x = min(max(8, req_x), max_x);
    m.y = min(max(8, req_y), max_y);
}

fn move_selection(m: ContextMenu&, delta: i64) -> i64 {
    if !m.open || m.items.len == 0 { return 0; }
    var nxt = (m.selected + delta) % m.items.len;
    if nxt < 0 { nxt += m.items.len; }
    m.selected = nxt;
    return m.selected;
}

fn item_label(m: const ContextMenu&, idx: i64, locale: i64) -> const u8[:] {
    if idx < 0 || idx >= m.items.len { return ""; }
    return i18n::msg(locale, m.items[idx].label_key[..]);
}
