import std;
import koffice_raster;
import kgpui;

fn test_ttf_font_parsing_metrics_and_glyph_rasterization() {
    var fb = kgpui_window::FontBundle { .. };
    assert(kgpui_window::load_fonts(fb, "assets/fonts"));
    assert(fb.latin_face.valid);
    assert(fb.latin_face.units_per_em > 0);
    assert(fb.latin_face.num_glyphs > 100);
    assert(fb.arabic_face.valid && fb.hebrew_face.valid && fb.cjk_loaded);

    // Real cmap + hmtx lookup on bundled Noto Sans Regular
    let gid_a = raster::ttf_glyph_id(fb.latin_face, fb.latin_bytes[..], 'A');
    let gid_w = raster::ttf_glyph_id(fb.latin_face, fb.latin_bytes[..], 'W');
    let gid_i = raster::ttf_glyph_id(fb.latin_face, fb.latin_bytes[..], 'i');
    assert(gid_a > 0 && gid_w > 0 && gid_i > 0);
    let adv_w = raster::ttf_advance_px(fb.latin_face, fb.latin_bytes[..], gid_w, 16);
    let adv_i = raster::ttf_advance_px(fb.latin_face, fb.latin_bytes[..], gid_i, 16);
    assert(adv_w > adv_i); // Proportional font width check!

    // Measure text monotonicity
    let w1, _ = raster::measure_text_ttf(fb.latin_face, fb.latin_bytes[..], "Hi", 14);
    let w2, _ = raster::measure_text_ttf(fb.latin_face, fb.latin_bytes[..], "Hi KOffice 中文", 14);
    assert(w2 > w1);

    // Render real ASCII + CJK text + icons onto Canvas and verify non-bg ink density
    var c = raster::Canvas { .. };
    let bg = raster::rgb(255, 255, 255);
    let ink = raster::rgb(0x17, 0x17, 0x17);
    assert(raster::init(c, 320, 80, bg));
    assert(kgpui_window::attach_fonts(c, fb));
    let drawn = raster::draw_text(c, 12, 16, "KOffice 开始 100%", 14, ink);
    assert(drawn > 60);
    raster::draw_icon(c, raster::ICON_BOLD, 12, 46, 14, ink);
    raster::draw_icon(c, raster::ICON_AI_SPARKLE, 36, 46, 14, raster::rgb(0x28, 0x64, 0xE8));
    let ink_px = raster::count_non_bg_pixels(c, 10, 10, 280, 60, bg);
    assert(ink_px > 120);
}

fn test_kgpui_widget_hit_test_modal_blocking_focus_and_script_events() {
    var tree = kgpui_widget::UiTree { .. };
    kgpui_widget::tree_clear(tree, 1280, 800);
    let id_tab = kgpui_widget::tree_add(tree, kgpui_widget::UiNode {
        id: 1, kind: kgpui_widget::NODE_RIBBON_TAB, x: 12, y: 4, w: 62, h: 28,
        z_index: 10, focusable: true, ..
    });
    let id_btn = kgpui_widget::tree_add(tree, kgpui_widget::UiNode {
        id: 2, kind: kgpui_widget::NODE_BUTTON, x: 100, y: 50, w: 80, h: 32,
        z_index: 10, focusable: true, ..
    });
    assert(kgpui_widget::hit_test(tree, 30, 15) == id_tab);
    assert(kgpui_widget::hit_test(tree, 120, 60) == id_btn);
    assert(kgpui_widget::hit_test(tree, 500, 500) == -1);

    // Roving Tab focus cycles across focusable widgets
    assert(kgpui_widget::move_focus(tree, 1) == id_tab);
    assert(kgpui_widget::move_focus(tree, 1) == id_btn);
    assert(kgpui_widget::move_focus(tree, 1) == id_tab);

    // Opening a modal dialog (z_index=100) blocks background clicks!
    let id_dlg = kgpui_widget::tree_add(tree, kgpui_widget::UiNode {
        id: 3, kind: kgpui_widget::NODE_DIALOG, x: 400, y: 200, w: 480, h: 300,
        z_index: 100, focusable: true, ..
    });
    assert(tree.modal_open);
    assert(kgpui_widget::hit_test(tree, 30, 15) == -1); // background tab blocked!
    assert(kgpui_widget::hit_test(tree, 500, 300) == id_dlg);

    // Scripted JSON input event parser
    var q = kgpui_input::EventQueue { .. };
    let script = "{\"events\":[{\"type\":\"click\",\"x\":30,\"y\":15},{\"type\":\"ime_commit\",\"text\":\"标题一\"},{\"type\":\"key\",\"key\":\"s\",\"mods\":1}]}";
    assert(kgpui_input::parse_script_json(script, q));
    assert(q.events.len == 3);
    assert(q.events[0].kind == kgpui_input::EVT_MOUSE_DOWN && q.events[0].x == 30);
    assert(q.events[1].kind == kgpui_input::EVT_IME_COMMIT && q.events[1].text[..] == "标题一");
    assert(q.events[2].kind == kgpui_input::EVT_KEY_DOWN && q.events[2].mods == kgpui_input::MOD_CMD);
}
