// Deterministic KGPUI box & chrome geometry layout engine.
namespace kgpui_layout;
import std;
import koffice_policy;
import .theme;

struct Rect {
    x: i64 = 0,
    y: i64 = 0,
    w: i64 = 0,
    h: i64 = 0,
}

struct ChromeLayout {
    viewport: Rect,
    density_tier: i64,
    ribbon_tabs: Rect,
    ribbon_panel: Rect,
    workspace: Rect,
    status_bar: Rect,
    page_sheet: Rect,
}

fn compute_chrome(width: i64, height: i64, ribbon_collapsed: bool) -> ChromeLayout {
    let w = max(1, width);
    let h = max(1, height);
    let tab_h = kgpui_theme::RIBBON_TAB_ROW_HEIGHT;
    let panel_h = if ribbon_collapsed { 0 } else { kgpui_theme::RIBBON_PANEL_HEIGHT };
    let status_h = kgpui_theme::STATUS_BAR_HEIGHT;
    let work_y = tab_h + panel_h;
    let work_h = max(0, h - work_y - status_h);
    let page_w = min(794, max(240, w - 64));
    let page_x = max(0, (w - page_w) / 2);
    let page_y = work_y + 24;
    let page_h = max(0, work_h - 32);
    return ChromeLayout {
        viewport: Rect { x: 0, y: 0, w: w, h: h },
        density_tier: policy::ribbon_density_tier(w),
        ribbon_tabs: Rect { x: 0, y: 0, w: w, h: tab_h },
        ribbon_panel: Rect { x: 0, y: tab_h, w: w, h: panel_h },
        workspace: Rect { x: 0, y: work_y, w: w, h: work_h },
        status_bar: Rect { x: 0, y: max(0, h - status_h), w: w, h: status_h },
        page_sheet: Rect { x: page_x, y: page_y, w: page_w, h: page_h },
    };
}
