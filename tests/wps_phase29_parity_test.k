import std;
import koffice_docx;
import koffice_pptx;
import koffice_xlsx;
import koffice_formula;
import koffice_opc;
import koffice_raster;
import koffice_surface;

fn test_xlsx_cf_dynamic_min_max_range_normalization() {
    var model = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    formula::add_sheet(calc, "Sheet1");
    assert(formula::set_cell_value(calc, 0, 1, 1, formula::val_num(10000.0)));
    assert(formula::set_cell_value(calc, 0, 2, 1, formula::val_num(50000.0)));
    assert(formula::set_cell_value(calc, 0, 3, 1, formula::val_num(90000.0)));
    model.cond_formats.push(xlsx::CondFormatRule {
        sheet: 0, r0: 1, c0: 1, r1: 3, c1: 1, kind: xlsx::CF_COLOR_SCALE, threshold: 100.0, fill_set: true, fill_rgb: 0x63BE7B, ..
    });
    var c = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::SpreadsheetSurfaceSpec { width: 640, height: 360, .. };
    assert(koffice_surface::render_spreadsheet_surface(c, sp, model, calc));
    var red_px = 0;
    var green_px = 0;
    for py in 120..300 {
        for px in 80..320 {
            let p = raster::get_pixel(c, px, py);
            if p.r > p.g + 60 && p.r > 180 { red_px++; }
            if p.g > p.r + 30 && p.g > 150 { green_px++; }
        }
    }
    assert(red_px > 200);
    assert(green_px > 200);
}

fn test_pptx_table_proportional_gridcol_and_alignment() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_pptx(bytes) && opc::open(bytes[..], book));
    assert(slide_save::apply(book, true, 0, ""));
    let page = str(opc::XML, "<p:sld xmlns:p=\"", markup::PPT_NS, "\" xmlns:a=\"", markup::DRAW_NS,
        "\"><p:cSld><p:spTree><p:graphicFrame>",
        "<p:xfrm><a:off x=\"457200\" y=\"457200\"/><a:ext cx=\"4572000\" cy=\"1828800\"/></p:xfrm>",
        "<a:graphic><a:graphicData><a:tbl>",
        "<a:tblGrid><a:gridCol w=\"1000000\"/><a:gridCol w=\"3000000\"/></a:tblGrid>",
        "<a:tr h=\"457200\"><a:tc><a:txBody><a:bodyPr/><a:p><a:r><a:t>ID</a:t></a:r></a:p></a:txBody></a:tc>",
        "<a:tc><a:txBody><a:bodyPr/><a:p><a:pPr algn=\"r\"/><a:r><a:t>Amount</a:t></a:r></a:p></a:txBody></a:tc></a:tr>",
        "<a:tr h=\"457200\"><a:tc><a:txBody><a:bodyPr/><a:p><a:r><a:t>01</a:t></a:r></a:p></a:txBody></a:tc>",
        "<a:tc><a:txBody><a:bodyPr/><a:p><a:pPr algn=\"r\"/><a:r><a:t>98,500</a:t></a:r></a:p></a:txBody></a:tc></a:tr>",
        "</a:tbl></a:graphicData></a:graphic></p:graphicFrame></p:spTree></p:cSld></p:sld>");
    assert(opc::set_part(book, "ppt/slides/slide1.xml", page[..]));

    var deck = pptx::PresentationDeck { .. };
    assert(slide_import::load(book, deck));
    assert(deck.elements.len == 1);
    assert(deck.elements[0].kind == pptx::ELEM_TABLE);
    assert(deck.elements[0].tbl_col_sum > 0);
    assert(deck.elements[0].tbl_col_weights[0] < deck.elements[0].tbl_col_weights[1]);
    assert(deck.elements[0].tbl_col_align[1] == 2);

    var c = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::PresentationSurfaceSpec { width: 960, height: 600, .. };
    assert(koffice_surface::render_presentation_surface(c, sp, deck));
    assert(raster::count_non_bg_pixels(c, 120, 100, 720, 420, raster::hex(0xFFFFFF)) > 500);
}

fn test_docx_paragraph_dashed_top_and_bottom_borders() {
    var doc = writer::WriterDocument { .. };
    let p_xml = """
        <w:p>
            <w:pPr>
                <w:pBdr>
                    <w:top w:val="dotted" w:color="64748B"/>
                    <w:bottom w:val="dashed" w:sz="12" w:color="2563EB"/>
                </w:pBdr>
            </w:pPr>
            <w:r><w:t>Dashed Divider Section</w:t></w:r>
        </w:p>
    """;
    let idx = writer::add_paragraph(doc, "Dashed Divider Section", 24);
    var visuals: writer::StyleVisual[>..] = [];
    var rules: writer::NumberingRule[>..] = [];
    var counters: writer::ListCounter[>..] = [];
    writer::apply_paragraph_visuals(doc, idx, p_xml, visuals[..], rules[..], counters);
    assert(doc.blocks[idx].border_top_set && doc.blocks[idx].border_top_dashed);
    assert(doc.blocks[idx].border_bottom_set && doc.blocks[idx].border_bottom_dashed);

    var c = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::DocumentSurfaceSpec { width: 800, height: 420, .. };
    assert(koffice_surface::render_document_surface(c, sp, doc));
    assert(raster::count_non_bg_pixels(c, 80, 120, 640, 220, raster::hex(0xFFFFFF)) > 200);
}
