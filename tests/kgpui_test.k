import std;
import koffice_raster;
import kgpui;

fn test_kgpui_theme_tokens_match_aster_spec() {
    let doc_light = kgpui_theme::palette(kgpui_theme::THEME_LIGHT, kgpui_theme::SURFACE_DOCUMENT);
    assert(doc_light.bg.r == 0xE6 && doc_light.panel.r == 0xFF && doc_light.ink.r == 0x17);
    assert(doc_light.accent.r == 0x17 && doc_light.blue.r == 0x28 && doc_light.blue.g == 0x64 && doc_light.blue.b == 0xE8);

    let xls_light = kgpui_theme::palette(kgpui_theme::THEME_LIGHT, kgpui_theme::SURFACE_SPREADSHEET);
    assert(xls_light.accent.r == 0x10 && xls_light.accent.g == 0x7C && xls_light.accent.b == 0x41);

    let ppt_light = kgpui_theme::palette(kgpui_theme::THEME_LIGHT, kgpui_theme::SURFACE_PRESENTATION);
    assert(ppt_light.accent.r == 0xC4 && ppt_light.accent.g == 0x3E && ppt_light.accent.b == 0x1C);

    let doc_dark = kgpui_theme::palette(kgpui_theme::THEME_DARK, kgpui_theme::SURFACE_DOCUMENT);
    assert(doc_dark.bg.r == 0x10 && doc_dark.bg.g == 0x11 && doc_dark.bg.b == 0x18);
    assert(doc_dark.panel.r == 0x17 && doc_dark.panel.g == 0x18 && doc_dark.panel.b == 0x20);
}

fn test_kgpui_chrome_layout_and_offscreen_scene() {
    let desktop = kgpui_layout::compute_chrome(1280, 800, false);
    assert(desktop.density_tier == 0);
    assert(desktop.ribbon_tabs.h == 36);
    assert(desktop.ribbon_panel.h == 68);
    assert(desktop.status_bar.h == 30);
    assert(desktop.page_sheet.w == 794);

    let compact = kgpui_layout::compute_chrome(768, 1024, false);
    assert(compact.density_tier == 1);

    var frame = raster::Canvas { .. };
    assert(kgpui_scene::render_shell_frame(frame, 1280, 800, kgpui_theme::THEME_LIGHT, kgpui_theme::SURFACE_DOCUMENT, false));
    assert(frame.width == 1280 && frame.height == 800);
    // Ribbon panel pixel should be white (#FFFFFF), canvas margin should be #E6E6E6
    let rib_px = raster::get_pixel(frame, 500, 10);
    assert(rib_px.r == 0xFF && rib_px.g == 0xFF && rib_px.b == 0xFF);
    let canvas_px = raster::get_pixel(frame, 10, 200);
    assert(canvas_px.r == 0xE6 && canvas_px.g == 0xE6 && canvas_px.b == 0xE6);
}
