import std;
import koffice_docx;
import koffice_pptx;
import koffice_xlsx;
import koffice_formula;
import koffice_opc;
import koffice_raster;
import koffice_surface;

fn test_pptx_structured_table_cell_shading_and_merges() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_pptx(bytes) && opc::open(bytes[..], book));
    assert(slide_save::apply(book, true, 0, ""));
    let page = str(opc::XML, "<p:sld xmlns:p=\"", markup::PPT_NS, "\" xmlns:a=\"", markup::DRAW_NS,
        "\"><p:cSld><p:spTree><p:graphicFrame>",
        "<p:xfrm><a:off x=\"457200\" y=\"457200\"/><a:ext cx=\"4572000\" cy=\"1828800\"/></p:xfrm>",
        "<a:graphic><a:graphicData><a:tbl>",
        "<a:tblGrid><a:gridCol w=\"2286000\"/><a:gridCol w=\"2286000\"/></a:tblGrid>",
        "<a:tr h=\"600000\">",
        "<a:tc gridSpan=\"2\"><a:txBody><a:bodyPr/><a:p><a:pPr algn=\"ctr\"/><a:r><a:rPr b=\"1\"/><a:t>Merged Header</a:t></a:r></a:p></a:txBody></a:tc>",
        "<a:tc hMerge=\"1\"><a:txBody><a:bodyPr/><a:p/></a:txBody></a:tc>",
        "</a:tr>",
        "<a:tr h=\"600000\">",
        "<a:tc><a:txBody><a:bodyPr/><a:p><a:r><a:t>Status</a:t></a:r></a:p></a:txBody></a:tc>",
        "<a:tc><a:txBody><a:bodyPr/><a:p><a:r><a:t>PASS</a:t></a:r></a:p></a:txBody><a:tcPr><a:solidFill><a:srgbClr val=\"16A34A\"/></a:solidFill></a:tcPr></a:tc>",
        "</a:tr>",
        "</a:tbl></a:graphicData></a:graphic></p:graphicFrame></p:spTree></p:cSld></p:sld>");
    assert(opc::set_part(book, "ppt/slides/slide1.xml", page[..]));

    var deck = pptx::PresentationDeck { .. };
    assert(slide_import::load(book, deck));
    assert(deck.elements.len == 1 && deck.elements[0].tbl_rows == 2 && deck.elements[0].tbl_cols == 2);
    assert(deck.table_cells.len == 4);
    assert(deck.table_cells[0].col_span == 2 && deck.table_cells[1].h_merge);
    assert(deck.table_cells[3].fill_set && deck.table_cells[3].fill_rgb == 0x16A34A);

    var c = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::PresentationSurfaceSpec { width: 960, height: 600, .. };
    assert(koffice_surface::render_presentation_surface(c, sp, deck));
    var green_px = 0;
    for py in 120..420 {
        for px in 120..760 {
            let p = raster::get_pixel(c, px, py);
            if p.g > p.r + 60 && p.g > 130 { green_px++; }
        }
    }
    assert(green_px > 400);
}

fn test_docx_explicit_tab_stops_and_leaders() {
    var doc = writer::WriterDocument { .. };
    let p_xml = """
        <w:p>
            <w:pPr><w:tabs><w:tab w:val="right" w:pos="9000" w:leader="underscore"/></w:tabs></w:pPr>
            <w:r><w:t>Senior Engineer</w:t><w:tab/><w:t>2024-2026</w:t></w:r>
        </w:p>
    """;
    let idx = writer::add_paragraph(doc, "Senior Engineer\t2024-2026", 24);
    var visuals: writer::StyleVisual[>..] = [];
    var rules: writer::NumberingRule[>..] = [];
    var counters: writer::ListCounter[>..] = [];
    writer::apply_paragraph_visuals(doc, idx, p_xml, visuals[..], rules[..], counters);
    assert(doc.blocks[idx].tab_stop_px == 600);
    assert(doc.blocks[idx].tab_align == 2);
    assert(doc.blocks[idx].tab_leader == 2);

    var c = raster::Canvas { dpr: 1, .. };
    let sp = koffice_surface::DocumentSurfaceSpec { width: 800, height: 420, .. };
    assert(koffice_surface::render_document_surface(c, sp, doc));
    assert(raster::count_non_bg_pixels(c, 80, 120, 640, 220, raster::hex(0xFFFFFF)) > 200);
}

fn test_xlsx_scientific_and_accounting_parentheses_formatting() {
    assert(xlsx_io::classify_num_fmt_code("0.00E+00") == 11);
    var out: u8[>..] = [];
    assert(xlsx::format_grid_number(123450.0, 11, xlsx::DATE_1900, out));
    assert(out[..] == "1.23E+05");
    assert(xlsx::format_grid_number(-0.0045, 11, xlsx::DATE_1900, out));
    assert(out[..] == "-4.50E-03");
    assert(xlsx::format_grid_number(-1234.56, 40, xlsx::DATE_1900, out));
    assert(out[..] == "(1,234.56)");
    assert(xlsx::format_grid_number(-1234.56, 44, xlsx::DATE_1900, out));
    assert(out[..] == "($1,234.56)");
}
