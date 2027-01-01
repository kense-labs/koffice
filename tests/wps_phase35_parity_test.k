import std;
import koffice_docx;
import koffice_pptx;
import koffice_xlsx;
import koffice_formula;
import koffice_opc;
import koffice_raster;
import koffice_surface;

fn test_pptx_image_srcrect_crop_import_and_pixel_crop() {
    var img = raster::Image { width: 40, height: 20, .. };
    for py in 20 {
        for px in 40 {
            if px < 20 {
                img.pixels.push(220); img.pixels.push(38); img.pixels.push(38); img.pixels.push(255);
            } else {
                img.pixels.push(37); img.pixels.push(99); img.pixels.push(235); img.pixels.push(255);
            }
        }
    }
    raster::crop_image(img, 500, 0, 0, 0);
    assert(img.width == 20 && img.height == 20);
    // Remaining pixels must all be blue (left red half cropped away)
    assert(img.pixels[0] == 37 && img.pixels[2] == 235);

    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_pptx(bytes) && opc::open(bytes[..], book));
    assert(slide_save::apply(book, true, 0, ""));
    let page = str(opc::XML, "<p:sld xmlns:p=\"", markup::PPT_NS, "\" xmlns:a=\"", markup::DRAW_NS,
        "\"><p:cSld><p:spTree><p:pic>",
        "<p:blipFill><a:srcRect l=\"25000\" t=\"10000\" r=\"25000\" b=\"10000\"/></p:blipFill>",
        "<p:spPr><a:xfrm><a:off x=\"457200\" y=\"457200\"/><a:ext cx=\"1828800\" cy=\"1828800\"/></a:xfrm></p:spPr>",
        "</p:pic></p:spTree></p:cSld></p:sld>");
    assert(opc::set_part(book, "ppt/slides/slide1.xml", page[..]));
    var deck = pptx::PresentationDeck { .. };
    assert(slide_import::load(book, deck));
    assert(deck.elements.len == 1);
    assert(deck.elements[0].crop_l == 250 && deck.elements[0].crop_t == 100);
    assert(deck.elements[0].crop_r == 250 && deck.elements[0].crop_b == 100);
}

fn test_xlsx_custom_red_negative_on_shaded_cell() {
    let styles_xml = """
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
            <numFmts count="1">
                <numFmt numFmtId="164" formatCode="¥#,##0.00;[Red]-¥#,##0.00"/>
            </numFmts>
            <fonts count="1"><font><sz val="11"/></font></fonts>
            <fills count="2">
                <fill><patternFill patternType="none"/></fill>
                <fill><patternFill patternType="solid"><fgColor rgb="FFF1F5F9"/></patternFill></fill>
            </fills>
            <borders count="1"><border/></borders>
            <cellXfs count="1">
                <xf numFmtId="164" fillId="1" applyNumberFormat="1" applyFill="1"/>
            </cellXfs>
        </styleSheet>
    """;
    var styles: xlsx::GridCellStyle[>..] = [];
    xlsx_io::read_cell_styles(styles_xml, styles);
    assert(styles.len == 1);
    assert(styles[0].neg_red && styles[0].num_fmt_id == 165 && styles[0].fill_set);

    var model = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    formula::add_sheet(calc, "Sheet1");
    assert(formula::set_cell_value(calc, 0, 1, 1, formula::val_num(-888.5)));
    xlsx::set_grid_cell_style(model, 0, 1, 1, styles[0]);

    var c = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::SpreadsheetSurfaceSpec { width: 640, height: 320, .. };
    assert(koffice_surface::render_spreadsheet_surface(c, sp, model, calc));
    var red_px = 0;
    for py in 120..240 {
        for px in 80..280 {
            let p = raster::get_pixel(c, px, py);
            if p.r > p.g + 60 && p.r > 160 { red_px++; }
        }
    }
    assert(red_px > 20);
}

fn test_docx_table_cell_italic_and_underline() {
    var doc = writer::WriterDocument { .. };
    let tbl_xml = """
        <w:tbl>
            <w:tr><w:tc>
                <w:p><w:r><w:rPr><w:i/><w:u w:val="single"/></w:rPr><w:t>Italic Link</w:t></w:r></w:p>
            </w:tc></w:tr>
        </w:tbl>
    """;
    assert(writer::import_word_table(doc, tbl_xml) >= 0);
    assert(doc.table_cells.len == 1);
    assert(doc.table_cells[0].italic && doc.table_cells[0].underline);

    var c = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::DocumentSurfaceSpec { width: 800, height: 420, .. };
    assert(koffice_surface::render_document_surface(c, sp, doc));
    assert(raster::count_non_bg_pixels(c, 80, 120, 640, 220, raster::hex(0xFFFFFF)) > 150);
}
