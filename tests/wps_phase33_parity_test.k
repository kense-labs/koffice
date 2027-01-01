import std;
import koffice_docx;
import koffice_pptx;
import koffice_xlsx;
import koffice_formula;
import koffice_opc;
import koffice_raster;
import koffice_surface;

fn test_xlsx_vertical_text_rotation_import_and_render() {
    let styles_xml = """
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
            <cellXfs count="1">
                <xf applyAlignment="1">
                    <alignment horizontal="center" vertical="center" textRotation="255"/>
                </xf>
            </cellXfs>
        </styleSheet>
    """;
    var aligns: xlsx::GridAlignment[>..] = [];
    xlsx_io::read_alignments(styles_xml, aligns);
    assert(aligns.len == 1);
    assert(aligns[0].text_rotation == 255);

    var model = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    formula::add_sheet(calc, "Sheet1");
    assert(formula::set_cell_value(calc, 0, 1, 1, formula::val_text("ABC")));
    model.aligned_cells.push(xlsx::AlignedCell {
        key: formula::cell_hash_key(0, 1, 1),
        alignment: aligns[0],
    });
    model.row_dimensions.push(xlsx::SheetDimension { sheet: 0, first: 1, after: 2, pitch: 90 });

    var c = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::SpreadsheetSurfaceSpec { width: 640, height: 320, .. };
    assert(koffice_surface::render_spreadsheet_surface(c, sp, model, calc));
    assert(raster::count_non_bg_pixels(c, 80, 120, 200, 120, raster::hex(0xFFFFFF)) > 150);
}

fn test_pptx_line_spacing_and_para_gap_import_and_render() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_pptx(bytes) && opc::open(bytes[..], book));
    assert(slide_save::apply(book, true, 0, ""));
    let page = str(opc::XML, "<p:sld xmlns:p=\"", markup::PPT_NS, "\" xmlns:a=\"", markup::DRAW_NS,
        "\"><p:cSld><p:spTree><p:sp>",
        "<p:spPr><a:xfrm><a:off x=\"457200\" y=\"457200\"/><a:ext cx=\"4572000\" cy=\"2286000\"/></a:xfrm><a:prstGeom prst=\"rect\"/></p:spPr>",
        "<p:txBody><a:bodyPr anchor=\"t\"/>",
        "<a:p><a:pPr><a:lnSpc><a:spcPct val=\"150000\"/></a:lnSpc><a:spcAft><a:spcPts val=\"1200\"/></a:spcAft></a:pPr><a:r><a:rPr sz=\"1800\"/><a:t>First Paragraph</a:t></a:r></a:p>",
        "<a:p><a:r><a:rPr sz=\"1800\"/><a:t>Second Paragraph</a:t></a:r></a:p>",
        "</p:txBody></p:sp></p:spTree></p:cSld></p:sld>");
    assert(opc::set_part(book, "ppt/slides/slide1.xml", page[..]));

    var deck = pptx::PresentationDeck { .. };
    assert(slide_import::load(book, deck));
    assert(deck.elements.len == 1);
    assert(deck.elements[0].line_spacing_pct == 150);
    assert(deck.elements[0].para_gap_px == 16);

    var c = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::PresentationSurfaceSpec { width: 960, height: 600, .. };
    assert(koffice_surface::render_presentation_surface(c, sp, deck));
    assert(raster::count_non_bg_pixels(c, 100, 100, 720, 420, raster::hex(0xFFFFFF)) > 200);
}

fn test_docx_table_tblcellmar_padding_import_and_render() {
    var doc = writer::WriterDocument { .. };
    let tbl_xml = """
        <w:tbl>
            <w:tblPr>
                <w:tblCellMar>
                    <w:left w:w="180" w:type="dxa"/>
                    <w:top w:w="120" w:type="dxa"/>
                </w:tblCellMar>
            </w:tblPr>
            <w:tr><w:tc><w:p><w:r><w:t>Spacious Cell</w:t></w:r></w:p></w:tc></w:tr>
        </w:tbl>
    """;
    assert(writer::import_word_table(doc, tbl_xml) >= 0);
    assert(doc.tables.len == 1);
    assert(doc.tables[0].cell_pad_x == 12);
    assert(doc.tables[0].cell_pad_y == 8);

    var c = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::DocumentSurfaceSpec { width: 800, height: 420, .. };
    assert(koffice_surface::render_document_surface(c, sp, doc));
    assert(raster::count_non_bg_pixels(c, 80, 120, 640, 220, raster::hex(0xFFFFFF)) > 200);
}
