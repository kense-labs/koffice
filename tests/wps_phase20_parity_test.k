import std;
import koffice_docx;
import koffice_xlsx;
import koffice_pptx;
import koffice_opc;

fn test_docx_three_line_table_and_tcborders() {
    var doc = writer::WriterDocument { .. };
    let tbl_xml = """
        <w:tbl>
            <w:tblPr><w:tblBorders><w:top w:val="single" w:color="1E293B"/><w:insideV w:val="none"/></w:tblBorders></w:tblPr>
            <w:tr>
                <w:tc><w:tcPr><w:tcBorders><w:left w:val="none"/></w:tcBorders></w:tcPr><w:p><w:r><w:t>Col1</w:t></w:r></w:p></w:tc>
                <w:tc><w:p><w:r><w:t>Col2</w:t></w:r></w:p></w:tc>
            </w:tr>
        </w:tbl>
    """;
    assert(writer::import_word_table(doc, tbl_xml) >= 0);
    assert(doc.tables.len == 1 && doc.tables[0].hide_inside_v);
    assert(doc.table_cells.len == 2);
    assert(doc.table_cells[0].border_mask == 7);
    assert(doc.table_cells[1].border_mask == 15);
}

fn test_xlsx_show_gridlines_zero_flag() {
    var book = opc::Book { .. };
    var model = xlsx::SpreadsheetModel { .. };
    var dxfs: xlsx_io::DxfStyle[>..] = [];
    let sheet_xml = "<worksheet><sheetViews><sheetView tabSelected=\"1\" showGridLines=\"0\" workbookViewId=\"0\"/></sheetViews><sheetData/></worksheet>";
    xlsx_io::read_sheet_extras(book, "xl/worksheets/sheet1.xml", sheet_xml, model, 0, dxfs[..]);
    assert(!xlsx::sheet_shows_gridlines(model, 0));
    assert(xlsx::sheet_shows_gridlines(model, 1));
}

fn test_pptx_solid_fill_alpha_import() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_pptx(bytes) && opc::open(bytes[..], book));
    assert(slide_save::apply(book, true, 0, ""));
    let page = str(opc::XML, "<p:sld xmlns:p=\"", markup::PPT_NS, "\" xmlns:a=\"", markup::DRAW_NS,
        "\"><p:cSld><p:spTree><p:sp><p:spPr><a:xfrm><a:off x=\"95250\" y=\"95250\"/><a:ext cx=\"1905000\" cy=\"952500\"/></a:xfrm><a:solidFill><a:srgbClr val=\"1E293B\"><a:alpha val=\"50000\"/></a:srgbClr></a:solidFill></p:spPr></p:sp></p:spTree></p:cSld></p:sld>");
    assert(opc::set_part(book, "ppt/slides/slide1.xml", page[..]));
    var deck = pptx::PresentationDeck { .. };
    assert(slide_import::load(book, deck));
    assert(deck.elements.len == 1);
    assert(deck.elements[0].fill_alpha == 128);
}
