import std;
import koffice_docx;
import koffice_pptx;
import koffice_xlsx;
import koffice_formula;
import koffice_opc;
import koffice_raster;
import koffice_surface;

fn test_docx_styles_theme_italic_ppr_inheritance() {
    var doc = writer::WriterDocument { .. };
    let theme_xml = """
        <a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
            <a:themeElements><a:clrScheme name="Brand">
                <a:accent1><a:srgbClr val="0F766E"/></a:accent1>
            </a:clrScheme></a:themeElements>
        </a:theme>
    """;
    writer::read_word_theme_palette(theme_xml, doc.theme_colors);
    assert(doc.theme_colors[4] == 0x0F766E);

    let styles_xml = """
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
            <w:style w:type="paragraph" w:styleId="Quote">
                <w:pPr>
                    <w:jc w:val="center"/>
                    <w:spacing w:before="240" w:after="120"/>
                    <w:shd w:val="clear" w:themeFill="accent1" w:themeFillTint="33"/>
                </w:pPr>
                <w:rPr>
                    <w:i/>
                    <w:color w:themeColor="accent1"/>
                </w:rPr>
            </w:style>
        </w:styles>
    """;
    var visuals: writer::StyleVisual[>..] = [];
    writer::parse_styles_visuals(styles_xml, visuals, doc.theme_colors);
    assert(visuals.len == 1);
    assert(visuals[0].rgb_set && visuals[0].rgb == 0x0F766E);
    assert(visuals[0].italic);
    assert(visuals[0].align_set && visuals[0].align == 1);
    assert(visuals[0].shading_set && visuals[0].shading_rgb != 0xFFFFFF);

    let p1_xml = """
        <w:p><w:pPr><w:pStyle w:val="Quote"/></w:pPr><w:r><w:t>Executive Quote</w:t></w:r></w:p>
    """;
    let p2_xml = """
        <w:p><w:pPr><w:pStyle w:val="Quote"/><w:jc w:val="right"/></w:pPr><w:r><w:t>Right Override</w:t></w:r></w:p>
    """;
    let idx1 = writer::add_paragraph(doc, "Executive Quote", 24);
    let idx2 = writer::add_paragraph(doc, "Right Override", 24);
    var rules: writer::NumberingRule[>..] = [];
    var counters: writer::ListCounter[>..] = [];
    writer::apply_paragraph_visuals(doc, idx1, p1_xml, visuals[..], rules[..], counters);
    writer::apply_paragraph_visuals(doc, idx2, p2_xml, visuals[..], rules[..], counters);
    assert(doc.blocks[idx1].italic && doc.blocks[idx1].rgb == 0x0F766E && doc.blocks[idx1].align == 1);
    assert(doc.blocks[idx1].space_before_px == 16 && doc.blocks[idx1].space_after_px == 8);
    assert(doc.blocks[idx1].shading_set);
    assert(doc.blocks[idx2].italic && doc.blocks[idx2].align == 2);

    var c = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::DocumentSurfaceSpec { width: 800, height: 480, .. };
    assert(koffice_surface::render_document_surface(c, sp, doc));
    assert(raster::count_non_bg_pixels(c, 80, 140, 640, 260, raster::hex(0xFFFFFF)) > 500);
}

fn test_xlsx_cond_format_between_not_equal_contains_text() {
    var book = opc::Book { .. };
    var model = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    formula::add_sheet(calc, "Sheet1");
    assert(formula::set_cell_value(calc, 0, 1, 1, formula::val_num(65.0)));
    assert(formula::set_cell_value(calc, 0, 2, 1, formula::val_text("High Risk")));

    var dxfs: xlsx_io::DxfStyle[>..] = [];
    dxfs.push(xlsx_io::DxfStyle { fill_set: true, fill_rgb: 0xFEF08A, text_set: true, text_rgb: 0x854D0E });
    dxfs.push(xlsx_io::DxfStyle { fill_set: true, fill_rgb: 0xFEE2E2, text_set: true, text_rgb: 0x991B1B });

    let sheet_xml = """
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
            <conditionalFormatting sqref="B2:B2">
                <cfRule type="cellIs" dxfId="0" priority="1" operator="between">
                    <formula>50</formula>
                    <formula>80</formula>
                </cfRule>
                <cfRule type="cellIs" dxfId="1" priority="2" operator="notEqual">
                    <formula>0</formula>
                </cfRule>
            </conditionalFormatting>
            <conditionalFormatting sqref="B3:B3">
                <cfRule type="containsText" dxfId="0" priority="3" operator="containsText" text="Risk">
                    <formula>NOT(ISERROR(SEARCH("Risk",B3)))</formula>
                </cfRule>
            </conditionalFormatting>
        </worksheet>
    """;
    xlsx_io::read_sheet_extras(book, "xl/worksheets/sheet1.xml", sheet_xml, model, 0, dxfs[..]);
    assert(model.cond_formats.len == 3);
    assert(xlsx::eval_cond_format(model.cond_formats[0], 50.0, true, ""));
    assert(xlsx::eval_cond_format(model.cond_formats[0], 80.0, true, ""));
    assert(!xlsx::eval_cond_format(model.cond_formats[0], 49.5, true, ""));
    assert(!xlsx::eval_cond_format(model.cond_formats[0], 80.5, true, ""));
    assert(!xlsx::eval_cond_format(model.cond_formats[1], 0.0, true, ""));
    assert(xlsx::eval_cond_format(model.cond_formats[1], 5.0, true, ""));
    assert(xlsx::eval_cond_format(model.cond_formats[2], 0.0, false, "High Risk"));
    assert(!xlsx::eval_cond_format(model.cond_formats[2], 0.0, false, "Normal"));

    var c = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::SpreadsheetSurfaceSpec { width: 640, height: 320, .. };
    assert(koffice_surface::render_spreadsheet_surface(c, sp, model, calc));
    assert(raster::count_non_bg_pixels(c, 80, 140, 260, 120, raster::hex(0xFFFFFF)) > 400);
}

fn test_pptx_scheme_clr_lum_mod_off_and_aliases() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_pptx(bytes) && opc::open(bytes[..], book));
    assert(slide_save::apply(book, true, 0, ""));
    let page = str(opc::XML, "<p:sld xmlns:p=\"", markup::PPT_NS, "\" xmlns:a=\"", markup::DRAW_NS,
        "\"><p:cSld><p:spTree>",
        "<p:sp><p:spPr><a:xfrm><a:off x=\"95250\" y=\"95250\"/><a:ext cx=\"2400000\" cy=\"1200000\"/></a:xfrm><a:prstGeom prst=\"roundRect\"/>",
        "<a:solidFill><a:schemeClr val=\"accent1\"><a:lumMod val=\"40000\"/><a:lumOff val=\"60000\"/></a:schemeClr></a:solidFill></p:spPr></p:sp>",
        "<p:sp><p:spPr><a:xfrm><a:off x=\"2600000\" y=\"95250\"/><a:ext cx=\"2400000\" cy=\"1200000\"/></a:xfrm><a:prstGeom prst=\"rect\"/>",
        "<a:solidFill><a:schemeClr val=\"bg2\"/></a:solidFill></p:spPr>",
        "<p:txBody><a:bodyPr/><a:p><a:r><a:rPr sz=\"1800\"><a:solidFill><a:schemeClr val=\"tx2\"/></a:solidFill></a:rPr><a:t>Subhead</a:t></a:r></a:p></p:txBody></p:sp>",
        "</p:spTree></p:cSld></p:sld>");
    assert(opc::set_part(book, "ppt/slides/slide1.xml", page[..]));
    var deck = pptx::PresentationDeck { .. };
    assert(slide_import::load(book, deck));
    assert(deck.elements.len == 2);
    assert(deck.elements[0].fill_rgb == 0xA8C1F7);
    assert(deck.elements[1].fill_rgb == 0xE7E6E6);
    assert(deck.text_runs.len == 1 && deck.text_runs[0].rgb == 0x44546A);

    var c = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::PresentationSurfaceSpec { width: 960, height: 600, .. };
    assert(koffice_surface::render_presentation_surface(c, sp, deck));
    assert(raster::count_non_bg_pixels(c, 160, 120, 680, 400, raster::hex(0xFFFFFF)) > 500);
}
