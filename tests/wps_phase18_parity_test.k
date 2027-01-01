import std;
import koffice_docx;
import koffice_xlsx;
import koffice_pptx;
import koffice_opc;
import koffice_raster;
import koffice_surface;

fn test_docx_table_trheight_import() {
    var doc = writer::WriterDocument { .. };
    let tbl_xml = """
        <w:tbl>
            <w:tr><w:trPr><w:trHeight w:val="900"/></w:trPr><w:tc><w:p><w:r><w:t>Tall</w:t></w:r></w:p></w:tc></w:tr>
            <w:tr><w:tc><w:p><w:r><w:t>Normal</w:t></w:r></w:p></w:tc></w:tr>
        </w:tbl>
    """;
    assert(writer::import_word_table(doc, tbl_xml) >= 0);
    assert(doc.tables.len == 1);
    assert(doc.tables[0].row_heights[0] == 60);
    assert(doc.tables[0].row_heights[1] == 32);
    assert(doc.tables[0].row_height_sum == 92);
}

fn test_xlsx_indent_and_shrink_to_fit_parse() {
    var xfs: xlsx::GridAlignment[>..] = [];
    let styles_xml = """
        <styleSheet><cellXfs count="1"><xf><alignment horizontal="left" indent="2" shrinkToFit="1"/></xf></cellXfs></styleSheet>
    """;
    xlsx_io::read_alignments(styles_xml, xfs);
    assert(xfs.len == 1);
    assert(xfs[0].horizontal == 1 && xfs[0].indent == 2 && xfs[0].shrink_to_fit);
}

fn test_pptx_underline_and_strike_import_and_render() {
    var bytes: u8[>..] = [];
    var book_plain = opc::Book { .. };
    var book_styled = opc::Book { .. };
    assert(markup::create_blank_pptx(bytes) && opc::open(bytes[..], book_plain) && opc::open(bytes[..], book_styled));
    assert(slide_save::apply(book_plain, true, 0, ""));
    assert(slide_save::apply(book_styled, true, 0, ""));
    let p_plain = str(opc::XML, "<p:sld xmlns:p=\"", markup::PPT_NS, "\" xmlns:a=\"", markup::DRAW_NS,
        "\"><p:cSld><p:spTree><p:sp><p:spPr><a:xfrm><a:off x=\"952500\" y=\"952500\"/><a:ext cx=\"3810000\" cy=\"952500\"/></a:xfrm></p:spPr><p:txBody><a:bodyPr/><a:p><a:r><a:rPr sz=\"2400\"/><a:t>Hello</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>");
    let p_styled = str(opc::XML, "<p:sld xmlns:p=\"", markup::PPT_NS, "\" xmlns:a=\"", markup::DRAW_NS,
        "\"><p:cSld><p:spTree><p:sp><p:spPr><a:xfrm><a:off x=\"952500\" y=\"952500\"/><a:ext cx=\"3810000\" cy=\"952500\"/></a:xfrm></p:spPr><p:txBody><a:bodyPr/><a:p><a:r><a:rPr sz=\"2400\" u=\"sng\" strike=\"sngStrike\"/><a:t>Hello</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>");
    assert(opc::set_part(book_plain, "ppt/slides/slide1.xml", p_plain[..]));
    assert(opc::set_part(book_styled, "ppt/slides/slide1.xml", p_styled[..]));
    var d_plain = pptx::PresentationDeck { .. };
    var d_styled = pptx::PresentationDeck { .. };
    assert(slide_import::load(book_plain, d_plain));
    assert(slide_import::load(book_styled, d_styled));
    assert(d_styled.text_runs.len == 1 && d_styled.text_runs[0].underline && d_styled.text_runs[0].strike);
    var c0 = raster::Canvas { dpr: 1, .. };
    var c1 = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::PresentationSurfaceSpec { width: 960, height: 600, .. };
    assert(koffice_surface::render_presentation_surface(c0, sp, d_plain));
    assert(koffice_surface::render_presentation_surface(c1, sp, d_styled));
    assert(raster::count_non_bg_pixels(c1, 200, 120, 680, 400, raster::hex(0xFFFFFF)) >
           raster::count_non_bg_pixels(c0, 200, 120, 680, 400, raster::hex(0xFFFFFF)));
}
