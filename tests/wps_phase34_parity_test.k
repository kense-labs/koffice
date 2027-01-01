import std;
import koffice_docx;
import koffice_pptx;
import koffice_xlsx;
import koffice_formula;
import koffice_opc;
import koffice_raster;
import koffice_surface;

fn test_pptx_ellipse_image_mask_and_jpeg_hook() {
    var img = raster::Image { width: 40, height: 40, .. };
    for _ in 40 * 40 {
        img.pixels.push(37);
        img.pixels.push(99);
        img.pixels.push(235);
        img.pixels.push(255);
    }
    raster::mask_image_shape(img, 2);
    // Corner pixel (0,0) must be masked transparent; center pixel (20,20) must remain opaque
    assert(img.pixels[3] == 0);
    assert(img.pixels[(20 * 40 + 20) * 4 + 3] == 255);

    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_pptx(bytes) && opc::open(bytes[..], book));
    assert(slide_save::apply(book, true, 0, ""));
    let page = str(opc::XML, "<p:sld xmlns:p=\"", markup::PPT_NS, "\" xmlns:a=\"", markup::DRAW_NS,
        "\"><p:cSld><p:spTree><p:pic>",
        "<p:spPr><a:xfrm><a:off x=\"457200\" y=\"457200\"/><a:ext cx=\"1828800\" cy=\"1828800\"/></a:xfrm><a:prstGeom prst=\"ellipse\"/></p:spPr>",
        "</p:pic></p:spTree></p:cSld></p:sld>");
    assert(opc::set_part(book, "ppt/slides/slide1.xml", page[..]));
    var deck = pptx::PresentationDeck { .. };
    assert(slide_import::load(book, deck));
    assert(deck.elements.len == 1 && deck.elements[0].kind == pptx::ELEM_IMAGE && deck.elements[0].shape_geom == 2);
}

fn test_xlsx_currency_and_cjk_date_numfmt_classification() {
    let styles_xml = """
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
            <numFmts count="4">
                <numFmt numFmtId="164" formatCode="¥#,##0.00"/>
                <numFmt numFmtId="165" formatCode="$#,##0.00"/>
                <numFmt numFmtId="166" formatCode="€#,##0.00"/>
                <numFmt numFmtId="167" formatCode="yyyy年m月d日"/>
            </numFmts>
            <fonts count="1"><font><sz val="11"/></font></fonts>
            <fills count="1"><fill><patternFill patternType="none"/></fill></fills>
            <borders count="1"><border/></borders>
            <cellXfs count="4">
                <xf numFmtId="164" applyNumberFormat="1"/>
                <xf numFmtId="165" applyNumberFormat="1"/>
                <xf numFmtId="166" applyNumberFormat="1"/>
                <xf numFmtId="167" applyNumberFormat="1"/>
            </cellXfs>
        </styleSheet>
    """;
    var styles: xlsx::GridCellStyle[>..] = [];
    xlsx_io::read_cell_styles(styles_xml, styles);
    assert(styles.len == 4);
    assert(styles[0].num_fmt_id == 165);
    assert(styles[1].num_fmt_id == 7);
    assert(styles[2].num_fmt_id == 166);
    assert(styles[3].num_fmt_id == 14);

    var out: u8[>..] = [];
    assert(xlsx::format_grid_number(1234.56, 165, xlsx::DATE_1900, out));
    assert(out[..] == "¥1,234.56");
    assert(xlsx::format_grid_number(1234.56, 7, xlsx::DATE_1900, out));
    assert(out[..] == "$1,234.56");
    assert(xlsx::format_grid_number(1234.56, 166, xlsx::DATE_1900, out));
    assert(out[..] == "€1,234.56");
}

fn test_docx_page_break_before_and_inline_page_break() {
    let p_before = """
        <w:p><w:pPr><w:pageBreakBefore/></w:pPr><w:r><w:t>Chapter 2</w:t></w:r></w:p>
    """;
    let p_disabled = """
        <w:p><w:pPr><w:pageBreakBefore w:val="0"/></w:pPr><w:r><w:t>Same Page</w:t></w:r></w:p>
    """;
    let p_inline = """
        <w:p><w:r><w:br w:type="page"/></w:r></w:p>
    """;
    assert(writer::para_has_page_break_before(p_before));
    assert(!writer::para_has_page_break_before(p_disabled));
    assert(writer::para_has_inline_page_break(p_inline));

    var doc = writer::WriterDocument { .. };
    let _ = writer::add_paragraph(doc, "Chapter 1", 24);
    let _ = writer::add_page_break(doc);
    let _ = writer::add_paragraph(doc, "Chapter 2", 24);
    var c = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::DocumentSurfaceSpec { width: 800, height: 420, .. };
    assert(koffice_surface::render_document_surface(c, sp, doc));
    assert(raster::count_non_bg_pixels(c, 80, 120, 640, 220, raster::hex(0xFFFFFF)) > 100);
}
