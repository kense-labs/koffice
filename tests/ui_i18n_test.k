import std;
import koffice_i18n;
import kgpui;
import koffice_ui;

fn test_i18n_zh_cn_default_and_en_us_parity() {
    assert(i18n::resolve_locale("") == i18n::LOCALE_ZH_CN);
    assert(i18n::resolve_locale("zh-CN") == i18n::LOCALE_ZH_CN);
    assert(i18n::resolve_locale("en-US") == i18n::LOCALE_EN_US);
    assert(i18n::msg(i18n::LOCALE_ZH_CN, "ribbon.home") == "开始");
    assert(i18n::msg(i18n::LOCALE_EN_US, "ribbon.home") == "Home");
    assert(i18n::msg(i18n::LOCALE_ZH_CN, "ribbon.tableDesign") == "表格设计");
    assert(i18n::msg(i18n::LOCALE_EN_US, "ribbon.tableDesign") == "Table Design");
}

fn test_ui_chrome_ribbon_density_ime_and_roving_focus() {
    var st = ui_chrome::init_ribbon(kgpui_theme::SURFACE_DOCUMENT, 1280, false);
    assert(st.tab_count == 6 && st.density_tier == 0 && ui_chrome::panel_visible(st));
    ui_chrome::resize(st, 768);
    assert(st.density_tier == 1);
    ui_chrome::resize(st, 600);
    assert(st.density_tier == 2);

    // Cmd/Ctrl+F1 collapse blocked during IME composition
    st.ime_composing = true;
    assert(!ui_chrome::toggle_collapsed_shortcut(st));
    assert(!st.collapsed);
    st.ime_composing = false;
    assert(ui_chrome::toggle_collapsed_shortcut(st));
    assert(st.collapsed && !ui_chrome::panel_visible(st));

    // Selecting a tab while collapsed temporarily expands panel; Esc dismisses it
    assert(ui_chrome::select_tab(st, 2));
    assert(st.active_tab == 2 && ui_chrome::panel_visible(st));
    assert(ui_chrome::handle_escape(st));
    assert(!ui_chrome::panel_visible(st));

    assert(ui_chrome::move_roving_focus(0, 6, -1) == 5);
    assert(ui_chrome::move_roving_focus(5, 6, 1) == 0);
    let back, fwd = ui_chrome::ribbon_overflow(768, 1200, 100);
    assert(back && fwd);
}
