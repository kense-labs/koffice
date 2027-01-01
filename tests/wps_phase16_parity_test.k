import std;
import koffice_pptx;
import koffice_docx;
import koffice_opc;
import koffice_pdf;
import koffice_raster;
import koffice_surface;

fn test_pptx_scheme_bg_solid_and_gradient() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_pptx(bytes) && opc::open(bytes[..], book));
    assert(slide_save::apply(book, true, 0, ""));
    let theme = """
        <a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"><a:themeElements><a:clrScheme name="Custom"><a:accent1><a:srgbClr val="1E40AF"/></a:accent1><a:accent2><a:srgbClr val="0F766E"/></a:accent2></a:clrScheme></a:themeElements></a:theme>
    """;
    assert(opc::set_part(book, "ppt/theme/theme1.xml", theme));
    let s_solid = str(opc::XML, "<p:sld xmlns:p=\"", markup::PPT_NS, "\" xmlns:a=\"", markup::DRAW_NS,
        "\"><p:cSld><p:bg><p:bgPr><a:solidFill><a:schemeClr val=\"accent1\"/></a:solidFill></p:bgPr></p:bg><p:spTree/></p:cSld></p:sld>");
    assert(opc::set_part(book, "ppt/slides/slide1.xml", s_solid[..]));
    var deck = pptx::PresentationDeck { .. };
    assert(slide_import::load(book, deck));
    assert(deck.slides.len == 1 && deck.slides[0].bg_override && !deck.slides[0].bg_gradient);
    assert(deck.slides[0].bg_rgb == 0x1E40AF);

    let s_grad = str(opc::XML, "<p:sld xmlns:p=\"", markup::PPT_NS, "\" xmlns:a=\"", markup::DRAW_NS,
        "\"><p:cSld><p:bg><p:bgPr><a:gradFill><a:gsLst><a:gs pos=\"0\"><a:schemeClr val=\"accent1\"/></a:gs><a:gs pos=\"100000\"><a:schemeClr val=\"accent2\"/></a:gs></a:gsLst></a:gradFill></p:bgPr></p:bg><p:spTree/></p:cSld></p:sld>");
    assert(opc::set_part(book, "ppt/slides/slide1.xml", s_grad[..]));
    assert(slide_import::load(book, deck));
    assert(deck.slides.len == 1 && deck.slides[0].bg_override && deck.slides[0].bg_gradient);
    assert(deck.slides[0].bg_rgb == 0x1E40AF && deck.slides[0].bg_rgb2 == 0x0F766E);
}

fn test_pdf_freetext_note_card_fill() {
    var doc_empty = pdf::PdfDocument { .. };
    var doc_note = pdf::PdfDocument { .. };
    doc_empty.pages.push(pdf::PdfPage { width_pt: 595, height_pt: 842, .. });
    doc_note.pages.push(pdf::PdfPage { width_pt: 595, height_pt: 842, .. });
    assert(pdf::add_annotation(doc_note, 0, pdf::TOOL_FREETEXT, 0.2, 0.2, 0.4, 0.15, 0xD97706, "Note") > 0);
    var c0 = raster::Canvas { dpr: 1, .. };
    var c1 = raster::Canvas { dpr: 1, .. };
    let spec = koffice_surface::PdfSurfaceSpec { width: 960, height: 640, .. };
    assert(koffice_surface::render_pdf_surface(c0, spec, doc_empty));
    assert(koffice_surface::render_pdf_surface(c1, spec, doc_note));
    assert(raster::count_non_bg_pixels(c1, 200, 100, 560, 440, raster::hex(0xFFFFFF)) >
           raster::count_non_bg_pixels(c0, 200, 100, 560, 440, raster::hex(0xFFFFFF)));
}
