import std;
import koffice_docx;
import koffice_xlsx;
import koffice_pptx;
import koffice_opc;

fn test_docx_tblgrid_proportional_col_weights() {
    var doc = writer::WriterDocument { .. };
    let tbl_xml = """
        <w:tbl>
            <w:tblGrid><w:gridCol w:w="1000"/><w:gridCol w:w="5000"/></w:tblGrid>
            <w:tr>
                <w:tc><w:p><w:r><w:t>No.</w:t></w:r></w:p></w:tc>
                <w:tc><w:p><w:r><w:t>Description</w:t></w:r></w:p></w:tc>
            </w:tr>
        </w:tbl>
    """;
    assert(writer::import_word_table(doc, tbl_xml) >= 0);
    assert(doc.tables.len == 1);
    assert(doc.tables[0].col_weights[0] == 1000);
    assert(doc.tables[0].col_weights[1] == 5000);
    assert(doc.tables[0].col_weight_sum == 6000);
}

fn test_xlsx_multi_series_chart_xml_parsing() {
    var model = xlsx::SpreadsheetModel { .. };
    var ch = xlsx::SheetChart { .. };
    let xml = """
        <c:chartSpace><c:chart><c:plotArea><c:barChart><c:grouping val="stacked"/>
            <c:ser><c:val><c:numRef><c:numCache><c:pt idx="0"><c:v>10</c:v></c:pt><c:pt idx="1"><c:v>20</c:v></c:pt></c:numCache></c:numRef></c:val></c:ser>
            <c:ser><c:val><c:numRef><c:numCache><c:pt idx="0"><c:v>15</c:v></c:pt><c:pt idx="1"><c:v>25</c:v></c:pt></c:numCache></c:numRef></c:val></c:ser>
        </c:barChart></c:plotArea></c:chart></c:chartSpace>
    """;
    assert(xlsx_io::parse_chart_xml(xml, model, ch));
    assert(ch.kind == 3 && ch.series_count == 2);
    assert(ch.series_lens[0] == 2 && ch.series_lens[1] == 2);
    assert(model.chart_vals[ch.series_starts[0]] == 10.0 && model.chart_vals[ch.series_starts[1] + 1] == 25.0);
}

fn test_pptx_bodypr_vertical_anchor_import() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_pptx(bytes) && opc::open(bytes[..], book));
    assert(slide_save::apply(book, true, 0, ""));
    let page = str(opc::XML, "<p:sld xmlns:p=\"", markup::PPT_NS, "\" xmlns:a=\"", markup::DRAW_NS,
        "\"><p:cSld><p:spTree>",
        "<p:sp><p:spPr><a:xfrm><a:off x=\"95250\" y=\"95250\"/><a:ext cx=\"1905000\" cy=\"952500\"/></a:xfrm></p:spPr><p:txBody><a:bodyPr anchor=\"t\"/><a:p><a:r><a:t>Top</a:t></a:r></a:p></p:txBody></p:sp>",
        "<p:sp><p:spPr><a:xfrm><a:off x=\"95250\" y=\"1200000\"/><a:ext cx=\"1905000\" cy=\"952500\"/></a:xfrm></p:spPr><p:txBody><a:bodyPr anchor=\"b\"/><a:p><a:r><a:t>Bot</a:t></a:r></a:p></p:txBody></p:sp>",
        "</p:spTree></p:cSld></p:sld>");
    assert(opc::set_part(book, "ppt/slides/slide1.xml", page[..]));
    var deck = pptx::PresentationDeck { .. };
    assert(slide_import::load(book, deck));
    assert(deck.elements.len == 2);
    assert(deck.elements[0].v_align == 0);
    assert(deck.elements[1].v_align == 2);
}
