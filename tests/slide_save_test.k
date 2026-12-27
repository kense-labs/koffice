import std;
import os;
import koffice_opc;
import koffice_docx;
import koffice_pptx;
import koffice_xml;

fn test_presentation_slide_replay() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_pptx(bytes) && opc::open(bytes[..], book));
    assert(slide_save::apply(book, true, 0, "一 & <二>"));
    assert(slide_save::apply(book, true, 0, ""));
    assert(slide_save::apply(book, false, 0, "第一张"));
    assert(!slide_save::apply(book, false, 2, "invalid"));
    bytes.clear();
    assert(opc::save_book(book, bytes));
    var check = opc::Book { .. };
    assert(opc::open(bytes[..], check));
    var sl = ooxml::SheetList { .. };
    assert(ooxml::list_slides(check, sl) && sl.items.len == 2);
    let first = opc::read(check, ooxml::sheet_part(sl, 0));
    assert(find(first, "一 &amp; &lt;二&gt;") >= 0);
    assert(find(first, "第一张") >= 0 && find(first, "id=\"3\"") >= 0);
    assert(find(opc::read(check, ooxml::sheet_part(sl, 1)), "第一张") < 0);
    assert(find(opc::read(check, "ppt/slides/_rels/slide2.xml.rels"), "slideLayout1.xml") >= 0);
}

fn test_presentation_preserves_parts_and_sparse_ids() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(read_file("tests/fixtures/pptx/ent_deck_01.pptx", bytes) && opc::open(bytes[..], book));
    let original = str(opc::read(book, "ppt/slides/slide1.xml"));
    // slide2 already exists, but it is not part of the active slide order.
    assert(opc::set_part(book, "ppt/slides/slide2.xml", "<unused/>"));
    assert(opc::set_part(book, "ppt/media/audio1.wav", "original-media"));
    assert(opc::set_part(book, "ppt/notesSlides/notesSlide1.xml", "<notes/>"));
    assert(slide_save::apply(book, true, 0, "新页"));
    assert(slide_save::apply(book, false, 1, "按页码定位"));
    var output: u8[>..] = [];
    var check = opc::Book { .. };
    assert(opc::save_book(book, output) && opc::open(output[..], check));
    assert(opc::read(check, "ppt/slides/slide1.xml") == original[..]);
    assert(opc::read(check, "ppt/slides/slide2.xml") == "<unused/>");
    assert(opc::read(check, "ppt/media/audio1.wav") == "original-media");
    assert(opc::read(check, "ppt/notesSlides/notesSlide1.xml") == "<notes/>");
    let third = opc::read(check, "ppt/slides/slide3.xml");
    assert(xml_dom::validate(third) && find(third, "新页") >= 0 && find(third, "按页码定位") >= 0);
    assert(opc::index(check, "ppt/slides/_rels/slide3.xml.rels") < 0);
}
