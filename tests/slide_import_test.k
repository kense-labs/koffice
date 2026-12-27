import std;
import os;
import koffice_docx;
import koffice_pptx;
import koffice_opc;
import koffice_surface;

fn imported_slide_fixture(book: opc::Book&, shapes: const u8[:]) {
    var bytes: u8[>..] = [];
    assert(markup::create_blank_pptx(bytes) && opc::open(bytes[..],book));
    assert(slide_save::apply(book,true,0,""));
    let page = str(opc::XML,"<p:sld xmlns:p=\"",markup::PPT_NS,"\" xmlns:a=\"",markup::DRAW_NS,
        "\"><p:cSld><p:spTree>",shapes,"</p:spTree></p:cSld></p:sld>");
    assert(opc::set_part(book,"ppt/slides/slide1.xml",page[..]));
}

fn test_slide_import_preserves_saved_positions_and_fallback() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(read_file("tests/fixtures/pptx/ent_deck_01.pptx",bytes) && opc::open(bytes[..],book));
    assert(slide_save::apply(book,true,0,"标题 <&>"));
    assert(slide_save::apply(book,false,1,"正文"));
    var saved: u8[>..] = [];
    var reopened = opc::Book { .. };
    assert(opc::save_book(book,saved) && opc::open(saved[..],reopened));
    var deck = pptx::PresentationDeck { .. };
    assert(slide_import::load(reopened,deck));
    assert(deck.slides.len == 2 && deck.elements.len == 4 && !deck.dirty);
    assert(deck.stage_w == 1280.0 && deck.stage_h == 720.0);
    let first = deck.elements[0];
    assert(first.x == 128.0 && first.y == 72.0 && first.w == 512.0 && first.h == 108.0);
    assert(first.text[..] == "Executive Deck 1" && deck.elements[1].text[..] == "Enterprise GA Architecture & Metrics");
    let title = deck.elements[2];
    assert(title.text[..] == "标题 <&>" && title.kind == pptx::ELEM_TEXT && title.slide_index == 1);
    assert(title.x == 80.0 && title.y == 90.0 && title.w == 640.0 && title.h == 60.0);
    assert(deck.elements[3].text[..] == "正文" && deck.elements[3].y == 260.0);
}

fn test_slide_import_shapes_group_coordinates_and_run_boundaries() {
    var book = opc::Book { .. };
    imported_slide_fixture(book, """
        <p:sp><p:nvSpPr><p:cNvPr id="2" descr="图形 &amp; 标题"/></p:nvSpPr>
          <p:spPr><a:xfrm rot="-900000"><a:off x="95250" y="190500"/><a:ext cx="1905000" cy="952500"/></a:xfrm>
          <a:solidFill><a:srgbClr val="3388AB"/></a:solidFill></p:spPr>
          <p:txBody><a:p><a:r><a:t xml:space="preserve">甲 &amp; </a:t></a:r><a:r><a:t>乙</a:t></a:r></a:p>
          <a:p><a:fld><a:t>字段</a:t></a:fld><a:br/><a:r><a:t>末尾</a:t></a:r></a:p></p:txBody></p:sp>
        <p:grpSp><p:grpSpPr><a:xfrm><a:off x="952500" y="95250"/><a:ext cx="1905000" cy="952500"/>
          <a:chOff x="95250" y="0"/><a:chExt cx="952500" cy="952500"/></a:xfrm></p:grpSpPr>
          <p:pic><p:spPr><a:xfrm><a:off x="190500" y="190500"/><a:ext cx="95250" cy="95250"/></a:xfrm></p:spPr></p:pic>
          <p:cxnSp/></p:grpSp>
        <p:graphicFrame><p:xfrm><a:off x="0" y="0"/><a:ext cx="952500" cy="95250"/></p:xfrm>
          <a:graphic><a:graphicData><a:tbl><a:tr>
            <a:tc><a:txBody><a:p><a:r><a:t>1</a:t></a:r></a:p></a:txBody></a:tc>
            <a:tc><a:txBody><a:p><a:r><a:t>2</a:t></a:r></a:p></a:txBody></a:tc>
          </a:tr></a:tbl></a:graphicData></a:graphic></p:graphicFrame>
        <p:graphicFrame><a:graphic><a:graphicData><a:chart/></a:graphicData></a:graphic></p:graphicFrame>
        <p:extLst><p:ext><a:t>ignored extension</a:t></p:ext></p:extLst>
    """);
    var deck = pptx::PresentationDeck { .. };
    assert(slide_import::load(book,deck));
    assert(deck.elements.len == 5 && deck.slides.len == 1);
    let el = deck.elements[0];
    assert(el.x == 10.0 && el.y == 20.0 && el.w == 200.0 && el.h == 100.0);
    assert(el.kind == pptx::ELEM_SHAPE && el.fill_rgb == 0x3388AB && el.rotation_deg == 345);
    assert(el.text[..] == "甲 & 乙\n字段\n末尾" && el.alt_text[..] == "图形 & 标题");
    let pic = deck.elements[1];
    assert(pic.kind == pptx::ELEM_IMAGE && pic.group_id > 0);
    assert(pic.x == 120.0 && pic.y == 30.0 && pic.w == 20.0 && pic.h == 10.0);
    assert(deck.elements[2].kind == pptx::ELEM_LINE && deck.elements[2].group_id == pic.group_id);
    assert(deck.elements[3].kind == pptx::ELEM_TABLE && deck.elements[3].text[..] == "1\t2");
    assert(deck.elements[4].kind == pptx::ELEM_CHART && deck.elements[4].z_order == 4);
}

fn test_slide_import_layout_before_master_and_utf8_limit() {
    var book = opc::Book { .. };
    var long_text: u8[>..] = [];
    for _ in 100 { long_text.append("字"); }
    let node = str("<p:sp><p:nvSpPr><p:nvPr><p:ph type=\"title\" idx=\"4\"/></p:nvPr></p:nvSpPr>",
        "<p:txBody><a:p><a:r><a:t>",long_text[..],"</a:t></a:r></a:p></p:txBody></p:sp>");
    imported_slide_fixture(book,node[..]);
    let master = """
        <p:sldMaster xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"><p:sp><p:ph type="title" idx="4"/><p:spPr><a:xfrm>
        <a:off x="95250" y="95250"/><a:ext cx="952500" cy="95250"/></a:xfrm></p:spPr></p:sp></p:sldMaster>
    """;
    assert(opc::set_part(book,"ppt/slideMasters/slideMaster1.xml",master));
    var deck = pptx::PresentationDeck { .. };
    assert(slide_import::load(book,deck));
    assert(deck.elements.len == 1 && deck.elements[0].x == 10.0);
    let layout = """
        <p:sldLayout xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"><p:sp><p:ph type="title" idx="4"/><p:spPr><a:xfrm>
        <a:off x="190500" y="285750"/><a:ext cx="952500" cy="95250"/></a:xfrm></p:spPr></p:sp></p:sldLayout>
    """;
    assert(opc::set_part(book,"ppt/slideLayouts/slideLayout1.xml",layout));
    assert(slide_import::load(book,deck));
    assert(deck.elements.len == 1 && deck.elements[0].x == 20.0 && deck.elements[0].y == 30.0);
    assert(deck.elements[0].text[..] == long_text[..255] && deck.active_slide == 0);
    assert(opc::set_part(book,"ppt/slides/slide1.xml","<p:sld>"));
    assert(!slide_import::load(book,deck));
}
