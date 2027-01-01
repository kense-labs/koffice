import std;
import koffice_docx;
import koffice_pptx;
import koffice_xlsx;
import koffice_formula;
import koffice_opc;
import koffice_raster;
import koffice_surface;

fn test_pptx_master_and_layout_decorative_shapes_inherited() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_pptx(bytes) && opc::open(bytes[..], book));
    assert(slide_save::apply(book, true, 0, ""));
    let master_xml = str(opc::XML, "<p:sldMaster xmlns:p=\"", markup::PPT_NS, "\" xmlns:a=\"", markup::DRAW_NS,
        "\"><p:cSld><p:spTree>",
        "<p:sp><p:nvSpPr><p:cNvPr id=\"2\" name=\"TopBar\"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>",
        "<p:spPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"12192000\" cy=\"571500\"/></a:xfrm><a:prstGeom prst=\"rect\"/><a:solidFill><a:srgbClr val=\"1D4ED8\"/></a:solidFill></p:spPr></p:sp>",
        "<p:sp><p:nvSpPr><p:cNvPr id=\"3\" name=\"TitlePH\"/><p:cNvSpPr/><p:nvPr><p:ph type=\"title\"/></p:nvPr></p:nvSpPr>",
        "<p:spPr><a:xfrm><a:off x=\"457200\" y=\"914400\"/><a:ext cx=\"8000000\" cy=\"914400\"/></a:xfrm><a:prstGeom prst=\"rect\"/><a:solidFill><a:srgbClr val=\"DC2626\"/></a:solidFill></p:spPr></p:sp>",
        "</p:spTree></p:cSld></p:sldMaster>");
    assert(opc::set_part(book, "ppt/slideMasters/slideMaster1.xml", master_xml[..]));

    var deck = pptx::PresentationDeck { .. };
    assert(slide_import::load(book, deck));
    assert(deck.elements.len == 1);
    assert(deck.elements[0].fill_rgb == 0x1D4ED8);

    var c = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::PresentationSurfaceSpec { width: 960, height: 600, .. };
    assert(koffice_surface::render_presentation_surface(c, sp, deck));
    var blue_px = 0;
    for py in 90..220 {
        for px in 160..800 {
            let p = raster::get_pixel(c, px, py);
            if p.b > p.r + 80 && p.b > 160 { blue_px++; }
        }
    }
    assert(blue_px > 500);
}

fn test_xlsx_cf_icon_set_directional_arrows() {
    var book = opc::Book { .. };
    var model = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    formula::add_sheet(calc, "Sheet1");
    assert(formula::set_cell_value(calc, 0, 1, 1, formula::val_num(10.0)));
    assert(formula::set_cell_value(calc, 0, 2, 1, formula::val_num(50.0)));
    assert(formula::set_cell_value(calc, 0, 3, 1, formula::val_num(90.0)));

    var dxfs: xlsx_io::DxfStyle[>..] = [];
    let sheet_xml = """
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
            <conditionalFormatting sqref="B2:B4">
                <cfRule type="iconSet" priority="1">
                    <iconSet iconSet="3Arrows"/>
                </cfRule>
            </conditionalFormatting>
        </worksheet>
    """;
    xlsx_io::read_sheet_extras(book, "xl/worksheets/sheet1.xml", sheet_xml, model, 0, dxfs[..]);
    assert(model.cond_formats.len == 1);
    assert(model.cond_formats[0].kind == xlsx::CF_ICON_SET);
    assert(model.cond_formats[0].icon_style == 1);

    var c = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::SpreadsheetSurfaceSpec { width: 640, height: 360, .. };
    assert(koffice_surface::render_spreadsheet_surface(c, sp, model, calc));
    assert(raster::count_non_bg_pixels(c, 80, 120, 260, 180, raster::hex(0xFFFFFF)) > 200);
}

fn test_docx_pbdr_and_tblborders_theme_color_resolution() {
    var doc = writer::WriterDocument { .. };
    doc.theme_colors[4] = 0x0F766E;
    let p_xml = """
        <w:p>
            <w:pPr><w:pBdr><w:left w:val="single" w:themeColor="accent1"/><w:bottom w:val="single" w:themeColor="accent1"/></w:pBdr></w:pPr>
            <w:r><w:t>Callout Note</w:t></w:r>
        </w:p>
    """;
    let idx = writer::add_paragraph(doc, "Callout Note", 24);
    var visuals: writer::StyleVisual[>..] = [];
    var rules: writer::NumberingRule[>..] = [];
    var counters: writer::ListCounter[>..] = [];
    writer::apply_paragraph_visuals(doc, idx, p_xml, visuals[..], rules[..], counters);
    assert(doc.blocks[idx].border_left_set && doc.blocks[idx].border_left_rgb == 0x0F766E);
    assert(doc.blocks[idx].border_bottom_set && doc.blocks[idx].border_bottom_rgb == 0x0F766E);

    let tbl_xml = """
        <w:tbl>
            <w:tblPr><w:tblBorders>
                <w:top w:val="single" w:themeColor="accent1"/>
                <w:insideH w:val="single" w:themeColor="accent1"/>
            </w:tblBorders></w:tblPr>
            <w:tr><w:tc><w:p><w:r><w:t>Cell</w:t></w:r></w:p></w:tc></w:tr>
        </w:tbl>
    """;
    assert(writer::import_word_table(doc, tbl_xml) >= 0);
    assert(doc.tables.len == 1);
    assert(doc.tables[0].outer_rgb == 0x0F766E && doc.tables[0].border_rgb == 0x0F766E);
}
