// KOffice Chrome interaction state machine: adaptive Ribbon overflow,
// contextual tab registry, roving keyboard focus, dialog focus trap, and IME guard.
namespace ui_chrome;
import std;
import koffice_policy;
import koffice_i18n;
import kgpui;

const RIBBON_SCROLL_INSET: i64 = 34;

struct RibbonState {
    surface: i64 = kgpui_theme::SURFACE_DOCUMENT,
    active_tab: i64 = 0,
    tab_count: i64 = 6,
    contextual_mask: i64 = 0,
    collapsed: bool = false,
    temp_expanded: bool = false,
    density_tier: i64 = 0,
    scroll_left: i64 = 0,
    ime_composing: bool = false,
    dialog_open: bool = false,
}

fn tab_count_for_surface(surface: i64) -> i64 {
    if surface == kgpui_theme::SURFACE_DOCUMENT { return 6; }       // home, insert, page, references, review, view
    if surface == kgpui_theme::SURFACE_SPREADSHEET { return 7; }    // home, insert, pageLayout, formulas, data, review, view
    if surface == kgpui_theme::SURFACE_PRESENTATION { return 8; }   // home, insert, design, transitions, animations, slideshow, review, view
    if surface == kgpui_theme::SURFACE_MARKDOWN { return 3; }       // visual, source, split
    return 1;                                                       // PDF single 40px toolbar
}

fn init_ribbon(surface: i64, width_px: i64, collapsed: bool) -> RibbonState {
    return RibbonState {
        surface: surface,
        active_tab: 0,
        tab_count: tab_count_for_surface(surface),
        contextual_mask: 0,
        collapsed: collapsed,
        temp_expanded: false,
        density_tier: policy::ribbon_density_tier(width_px),
        scroll_left: 0,
        ime_composing: false,
        dialog_open: false,
    };
}

fn resize(st: RibbonState&, width_px: i64) {
    st.density_tier = policy::ribbon_density_tier(width_px);
}

fn select_tab(st: RibbonState&, tab_idx: i64) -> bool {
    if tab_idx < 0 || tab_idx >= st.tab_count { return false; }
    st.active_tab = tab_idx;
    if st.collapsed { st.temp_expanded = true; }
    st.scroll_left = 0;
    return true;
}

// Cmd/Ctrl+F1 toggles collapsed state (suppressed during IME or modal dialog).
fn toggle_collapsed_shortcut(st: RibbonState&) -> bool {
    if !policy::ime_shortcut_allowed(st.ime_composing, st.dialog_open) { return false; }
    st.collapsed = !st.collapsed;
    st.temp_expanded = false;
    return true;
}

// Esc dismisses dialog first, then temporary expanded ribbon.
fn handle_escape(st: RibbonState&) -> bool {
    if st.ime_composing { return false; }
    if st.dialog_open { st.dialog_open = false; return true; }
    if st.collapsed && st.temp_expanded { st.temp_expanded = false; return true; }
    return false;
}

fn panel_visible(st: RibbonState) -> bool {
    return !st.collapsed || st.temp_expanded;
}

// Roving toolbar focus navigation (ArrowLeft=-1, ArrowRight=+1, Home=-2, End=+2).
fn move_roving_focus(current: i64, total: i64, dir: i64) -> i64 {
    if total <= 0 { return 0; }
    if dir == -2 { return 0; }
    if dir == 2 { return total - 1; }
    if dir == -1 { return if current <= 0 { total - 1 } else { current - 1 }; }
    if dir == 1 { return if current + 1 >= total { 0 } else { current + 1 }; }
    return current;
}

// Overflow detection matching packages/office/work-office-ribbon-overflow.ts
fn ribbon_overflow(client_width: i64, content_right: i64, scroll_left: i64) -> bool, bool {
    if client_width <= 0 || content_right <= client_width - 2 {
        return false, false;
    }
    return scroll_left > 2, content_right > scroll_left + client_width - 2;
}
