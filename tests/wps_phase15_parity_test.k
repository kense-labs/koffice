import std;
import koffice_xlsx;
import koffice_pptx;
import koffice_docx;
import koffice_opc;

fn test_xlsx_chart_xml_nine_kind_routing() {
    var model = xlsx::SpreadsheetModel { .. };
    var ch = xlsx::SheetChart { .. };
    assert(xlsx_io::parse_chart_xml("<c:chartSpace><c:chart><c:plotArea><c:doughnutChart><c:ser><c:val><c:numRef><c:numCache><c:pt idx=\"0\"><c:v>10</c:v></c:pt></c:numCache></c:numRef></c:val></c:ser></c:doughnutChart></c:plotArea></c:chart></c:chartSpace>", model, ch));
    assert(ch.kind == 6);
    ch = xlsx::SheetChart { .. };
    assert(xlsx_io::parse_chart_xml("<c:chartSpace><c:chart><c:plotArea><c:radarChart><c:ser><c:val><c:numRef><c:numCache><c:pt idx=\"0\"><c:v>10</c:v></c:pt></c:numCache></c:numRef></c:val></c:ser></c:radarChart></c:plotArea></c:chart></c:chartSpace>", model, ch));
    assert(ch.kind == 8);
    ch = xlsx::SheetChart { .. };
    assert(xlsx_io::parse_chart_xml("<c:chartSpace><c:chart><c:plotArea><c:scatterChart><c:ser><c:val><c:numRef><c:numCache><c:pt idx=\"0\"><c:v>10</c:v></c:pt></c:numCache></c:numRef></c:val></c:ser></c:scatterChart></c:plotArea></c:chart></c:chartSpace>", model, ch));
    assert(ch.kind == 5);
    ch = xlsx::SheetChart { .. };
    assert(xlsx_io::parse_chart_xml("<c:chartSpace><c:chart><c:plotArea><c:areaChart><c:ser><c:val><c:numRef><c:numCache><c:pt idx=\"0\"><c:v>10</c:v></c:pt></c:numCache></c:numRef></c:val></c:ser></c:areaChart></c:plotArea></c:chart></c:chartSpace>", model, ch));
    assert(ch.kind == 4);
    ch = xlsx::SheetChart { .. };
    assert(xlsx_io::parse_chart_xml("<c:chartSpace><c:chart><c:plotArea><c:barChart><c:grouping val=\"stacked\"/><c:ser><c:val><c:numRef><c:numCache><c:pt idx=\"0\"><c:v>10</c:v></c:pt></c:numCache></c:numRef></c:val></c:ser></c:barChart></c:plotArea></c:chart></c:chartSpace>", model, ch));
    assert(ch.kind == 3);
    ch = xlsx::SheetChart { .. };
    assert(xlsx_io::parse_chart_xml("<c:chartSpace><c:chart><c:plotArea><c:barChart><c:ser><c:val><c:numRef><c:numCache><c:pt idx=\"0\"><c:v>10</c:v></c:pt></c:numCache></c:numRef></c:val></c:ser></c:barChart><c:lineChart/></c:plotArea></c:chart></c:chartSpace>", model, ch));
    assert(ch.kind == 7);
}

fn test_pptx_wipe_and_zoom_transition_import() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_pptx(bytes) && opc::open(bytes[..], book));
    assert(slide_save::apply(book, true, 0, ""));
    let s_wipe = str(opc::XML, "<p:sld xmlns:p=\"", markup::PPT_NS, "\" xmlns:a=\"", markup::DRAW_NS,
        "\"><p:cSld><p:spTree/></p:cSld><p:transition><p:wipe/></p:transition></p:sld>");
    assert(opc::set_part(book, "ppt/slides/slide1.xml", s_wipe[..]));
    var deck = pptx::PresentationDeck { .. };
    assert(slide_import::load(book, deck));
    assert(deck.slides.len == 1 && deck.slides[0].transition == pptx::TRANS_WIPE);

    let s_zoom = str(opc::XML, "<p:sld xmlns:p=\"", markup::PPT_NS, "\" xmlns:a=\"", markup::DRAW_NS,
        "\"><p:cSld><p:spTree/></p:cSld><p:transition><p:zoom/></p:transition></p:sld>");
    assert(opc::set_part(book, "ppt/slides/slide1.xml", s_zoom[..]));
    assert(slide_import::load(book, deck));
    assert(deck.slides.len == 1 && deck.slides[0].transition == pptx::TRANS_ZOOM);
}

fn test_docx_paragraph_right_border_import() {
    var doc = writer::WriterDocument { .. };
    doc.blocks.push(writer::DocBlock { kind: writer::BLK_PARA, .. });
    let para_xml = """
        <w:p><w:pPr><w:pBdr><w:right w:val="single" w:color="16A34A"/></w:pBdr></w:pPr><w:r><w:t>Boxed</w:t></w:r></w:p>
    """;
    var styles: writer::StyleVisual[>..] = [];
    var rules: writer::NumberingRule[>..] = [];
    var counters: writer::ListCounter[>..] = [];
    writer::apply_paragraph_visuals(doc, 0, para_xml, styles[..], rules[..], counters);
    assert(doc.blocks[0].border_right_set);
    assert(doc.blocks[0].border_right_rgb == 0x16A34A);
}
