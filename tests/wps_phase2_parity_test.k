import std;
import kgpui;
import koffice_raster;
import koffice_docx;
import koffice_xlsx;
import koffice_pptx;
import koffice_pdf;
import koffice_surface;

fn test_gpos_pairpos_and_clip_rect() {
    // Minimal synthetic OpenType GPOS LookupType 2 PairPos Format 1 table:
    // GPOS header (10 bytes): version=1.0, scriptList=0, featureList=0, lookupList=10
    // LookupList (at 10): count=1, lookupOff[0]=4 -> Lookup at 14
    // Lookup (at 14): type=2, flag=0, subCount=1, subOff[0]=8 -> Subtable at 22
    // PairPosFormat1 (at 22): fmt=1, covOff=12 (->34), vf1=4 (XAdvance), vf2=0, pairSetCnt=1, pairSetOff[0]=18 (->40)
    // CoverageFormat1 (at 34): fmt=1, cnt=1, gid=10
    // PairSet (at 40): pairValCnt=1, secondGid=20, xAdv=-150 (0xFF6A)
    let gpos: u8[46] = [
        0, 1, 0, 0, 0, 0, 0, 0, 0, 10,          // 0..10: GPOS header
        0, 1, 0, 4,                              // 10..14: LookupList
        0, 2, 0, 0, 0, 1, 0, 8,                  // 14..22: Lookup (Type 2)
        0, 1, 0, 12, 0, 4, 0, 0, 0, 1, 0, 18,    // 22..34: PairPosFormat1
        0, 1, 0, 1, 0, 10,                       // 34..40: CoverageFormat1 (gid 10)
        0, 1, 0, 20, 0xFF, 0x6A                  // 40..46: PairSet (gid 20, xAdv=-150)
    ];
    let f = raster::TtfFace { valid: true, units_per_em: 1000, gpos_off: 0, gpos_len: 46, .. };
    assert(raster::gpos_pair_xadv_px(f, gpos[..], 10, 20, 20) == -3);
    assert(raster::gpos_pair_xadv_px(f, gpos[..], 10, 21, 20) == 0);
    assert(raster::gpos_pair_xadv_px(f, gpos[..], 11, 20, 20) == 0);

    let a = raster::ClipRect { x0: 10, y0: 10, x1: 100, y1: 80 };
    let b = raster::ClipRect { x0: 50, y0: 20, x1: 120, y1: 60 };
    let r = raster::clip_intersect(a, b);
    assert(r.x0 == 50 && r.y0 == 20 && r.x1 == 100 && r.y1 == 60);
}

fn test_slides_10chart_router_and_theme_scheme() {
    var deck = pptx::PresentationDeck { .. };
    deck.slides.push(pptx::SlideItem { id: 1, .. });
    deck.points.push(pptx::ColumnPoint { value: 30.0, category: "Q1", label: "30" });
    deck.points.push(pptx::ColumnPoint { value: 45.0, category: "Q2", label: "45" });
    deck.points.push(pptx::ColumnPoint { value: 25.0, category: "Q3", label: "25" });
    deck.elements.push(pptx::SlideElement {
        id: 1, slide_index: 0, kind: pptx::ELEM_CHART, chart_kind: raster::CHART_DONUT,
        chart_start: 0, chart_end: 3, x: 40.0, y: 40.0, w: 320.0, h: 240.0, ..
    });
    var c = raster::Canvas { dpr: 1, .. };
    assert(raster::init(c, 320, 180, raster::hex(0xFFFFFF)));
    koffice_surface::slide_card(c, deck, 0, 0, 0, 320, 180, kgpui_theme::palette(kgpui_theme::SURFACE_PRESENTATION, kgpui_theme::THEME_LIGHT));
    assert(raster::count_non_bg_pixels(c, 10, 10, 140, 100, raster::hex(0xFFFFFF)) > 80);
}
