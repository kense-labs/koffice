import std;
import koffice_geometry;
import koffice_opc;
import koffice_pptx;
import koffice_raster;
import kgpui;
import koffice_surface;

fn test_pptx_master_layouts_elements_grouping_snap_and_ime() {
    var deck = pptx::PresentationDeck { .. };
    pptx::deck_init(deck);
    deck.master.bg_rgb = 0xFAFAFA;

    let s0 = pptx::add_slide(deck, pptx::LAYOUT_TITLE);
    let s1 = pptx::add_slide(deck, pptx::LAYOUT_BLANK);
    assert(s0 == 0 && s1 == 1);
    assert(pptx::effective_bg(deck, 0) == 0xFAFAFA); // inherits master bg

    // Add all 6 element types on slide 1
    let e_txt = pptx::add_element(deck, s1, pptx::ELEM_TEXT, 40.0, 40.0, 200.0, 60.0, "文本框");
    let e_shp = pptx::add_element(deck, s1, pptx::ELEM_SHAPE, 300.0, 40.0, 120.0, 120.0, "形状");
    let e_img = pptx::add_element(deck, s1, pptx::ELEM_IMAGE, 40.0, 200.0, 160.0, 100.0, "img.png");
    let e_tbl = pptx::add_element(deck, s1, pptx::ELEM_TABLE, 240.0, 200.0, 200.0, 100.0, "表格");
    let e_cht = pptx::add_element(deck, s1, pptx::ELEM_CHART, 480.0, 200.0, 200.0, 100.0, "图表");
    let e_lin = pptx::add_element(deck, s1, pptx::ELEM_LINE, 40.0, 350.0, 300.0, 8.0, "");
    assert(e_txt > 0 && e_shp > 0 && e_img > 0 && e_tbl > 0 && e_cht > 0 && e_lin > 0);

    // Rotation wraps cleanly into [0, 359]
    assert(pptx::rotate_element(deck, e_shp, -15));
    var found_deg = -1;
    for el in deck.elements { if el.id == e_shp { found_deg = el.rotation_deg; } }
    assert(found_deg == 345);

    // Grouping & ungrouping
    let gid = pptx::group_elements(deck, e_txt, e_shp);
    assert(gid > 0);
    assert(pptx::ungroup(deck, gid) == 2);

    // Smart snap to slide horizontal center (center = 480 -> for w=200, x=380; try 384)
    var guides: geom::SnapGuide[>..] = [];
    assert(pptx::snap_drag_element(deck, e_txt, 384.0, 240.0, guides));
    assert(guides.len >= 1);

    // Chinese IME composition guard blocks Delete/Backspace slide deletion
    deck.ime_composing = true;
    assert(!pptx::delete_slide_shortcut(deck, s1));
    assert(deck.slides.len == 2);
    deck.ime_composing = false;
    assert(pptx::delete_slide_shortcut(deck, s1));
    assert(deck.slides.len == 1);
}

fn test_pptx_transitions_animations_opc_roundtrip_and_surface() {
    var deck = pptx::PresentationDeck { .. };
    pptx::deck_init(deck);
    let s0 = pptx::add_slide(deck, pptx::LAYOUT_TITLE);
    let s1 = pptx::add_slide(deck, pptx::LAYOUT_TITLE_CONTENT);
    assert(pptx::set_slide_transition(deck, s0, pptx::TRANS_FADE, 500));
    assert(!pptx::set_slide_transition(deck, s0, pptx::TRANS_PUSH, 20000)); // >10000ms rejected
    assert(pptx::set_slide_notes(deck, s0, "开场演讲备注"));

    // Add 2 on-click animations on slide 0
    let eid = deck.elements[0].id;
    assert(pptx::add_animation(deck, s0, eid, pptx::ANIM_ENTRANCE_FADE, pptx::TRIG_ON_CLICK, 400));
    assert(pptx::add_animation(deck, s0, eid, pptx::ANIM_EXIT_FLY, pptx::TRIG_ON_CLICK, 300));

    // Slideshow stepping: click 1 -> anim 1, click 2 -> anim 2, click 3 -> slide 1
    deck.view_mode = pptx::VIEW_SLIDESHOW;
    assert(pptx::slideshow_next(deck) && deck.active_slide == 0 && deck.anim_step == 1);
    assert(pptx::slideshow_next(deck) && deck.active_slide == 0 && deck.anim_step == 2);
    assert(pptx::slideshow_next(deck) && deck.active_slide == 1 && deck.anim_step == 0);
    assert(!pptx::slideshow_next(deck)); // end of deck

    // Export to valid OOXML .pptx & reopen via koffice_opc
    var pptx_bytes: u8[>..] = [];
    assert(pptx::export_to_opc(deck, pptx_bytes));
    var book = opc::Book { .. };
    assert(opc::open(pptx_bytes[..], book));
    assert(opc::detect_kind(book) == opc::KIND_PRESENTATION);
    assert(opc::index(book, "ppt/slides/slide1.xml") >= 0);
    assert(opc::index(book, "ppt/slides/slide2.xml") >= 0);

    // Controlled PresentationSurface render in Normal & Sorter modes
    deck.view_mode = pptx::VIEW_NORMAL;
    var canvas = raster::Canvas { .. };
    let spec = koffice_surface::PresentationSurfaceSpec { width: 1280, height: 800, theme_mode: kgpui_theme::THEME_LIGHT, .. };
    assert(koffice_surface::render_presentation_surface(canvas, spec, deck));
    deck.view_mode = pptx::VIEW_SORTER;
    assert(koffice_surface::render_presentation_surface(canvas, spec, deck));
    var png: u8[>..] = [];
    assert(raster::encode_png(canvas, png));
    assert(png.len > 100);
}
