import std;
import koffice_opc;
import koffice_pptx;
import koffice_surface;
import koffice_xml;

fn test_slide_notes_create_multiline_reopen_and_clear() {
    var raw: u8[>..] = [];
    assert(markup::create_blank_pptx(raw));
    var book = opc::Book { .. };
    assert(opc::open(raw[..],book));
    assert(slide_save::apply(book,true,0,"One"));
    assert(slide_save::apply(book,true,1,"Two"));
    var deck = pptx::PresentationDeck { .. };
    pptx::deck_init(deck);
    assert(pptx::add_slide(deck,pptx::LAYOUT_BLANK) == 0);
    assert(pptx::add_slide(deck,pptx::LAYOUT_BLANK) == 1);
    deck.dirty = false;
    let original = str(opc::read(book,"ppt/slides/slide2.xml"));
    assert(slide_notes::load(book,deck) && !deck.dirty && deck.slides[1].notes.len == 0);
    assert(slide_notes::editable(book,1));
    let notes = "前言 & <重点>\n\n结束\n";
    // The second slide gets the first available note part.
    assert(slide_notes::set(book,1,notes));
    assert(opc::read(book,"ppt/slides/slide2.xml") == original[..]);
    let notes_key = "ppt/notesSlides/notesSlide1.xml";
    let master_key = "ppt/notesMasters/notesMaster1.xml";
    let forward = opc::read(book,"ppt/slides/_rels/slide2.xml.rels");
    assert(find(forward,"../notesSlides/notesSlide1.xml") >= 0 && find(forward,"slideLayout") >= 0);
    let reverse = opc::read(book,"ppt/notesSlides/_rels/notesSlide1.xml.rels");
    assert(find(reverse,"../slides/slide2.xml") >= 0 && find(reverse,"../notesMasters/notesMaster1.xml") >= 0);
    assert(find(opc::read(book,"[Content_Types].xml"),"presentationml.notesSlide+xml") >= 0);
    assert(find(opc::read(book,"[Content_Types].xml"),"presentationml.notesMaster+xml") >= 0);
    assert(find(opc::read(book,"ppt/presentation.xml"),"notesMasterIdLst") >= 0);
    assert(find(opc::read(book,"ppt/_rels/presentation.xml.rels"),master_key[4..]) >= 0);
    assert(xml_dom::validate(opc::read(book,master_key)));
    assert(xml_dom::validate(opc::read(book,notes_key)));
    assert(find(opc::read(book,notes_key),"&amp; &lt;重点") >= 0);
    assert(slide_notes::set(book,0,"另一张"));
    assert(opc::index(book,"ppt/notesMasters/notesMaster2.xml") < 0);
    var saved: u8[>..] = [];
    assert(opc::save_book(book,saved));
    var reopened = opc::Book { .. };
    assert(opc::open(saved[..],reopened));
    assert(slide_notes::load(reopened,deck) && !deck.dirty);
    assert(deck.slides[0].notes[..] == "另一张" && deck.slides[1].notes[..] == notes);
    assert(slide_notes::set(reopened,1,""));
    assert(slide_notes::load(reopened,deck));
    assert(deck.slides[1].notes.len == 0 && deck.slides[0].notes[..] == "另一张");
    assert(!slide_notes::set(reopened,-1,"invalid") && !slide_notes::set(reopened,2,"invalid"));
}

fn test_slide_notes_only_edit_body_preserve_unknown_and_guard_oversize() {
    var raw: u8[>..] = [];
    assert(markup::create_blank_pptx(raw));
    var book = opc::Book { .. };
    assert(opc::open(raw[..],book));
    assert(slide_save::apply(book,true,0,"Presentation"));
    let links = "ppt/slides/_rels/slide1.xml.rels";
    let key = "ppt/notesSlides/custom.xml";
    let rel = opc::relations(opc::relation(28,"notesSlide","../notesSlides/custom.xml"));
    assert(opc::set_part(book,links,rel[..]));
    let number = "<p:sp><p:nvSpPr><p:cNvPr id=\"2\" name=\"Number\"/><p:cNvSpPr/><p:nvPr><p:ph type=\"sldNum\"/></p:nvPr></p:nvSpPr><p:spPr/><p:txBody><a:bodyPr/><a:p><a:r><a:t>77</a:t></a:r></a:p></p:txBody></p:sp>";
    let head = str("<p:notes xmlns:p=\"",markup::PPT_NS,"\" xmlns:a=\"",markup::DRAW_NS,
        "\"><p:cSld><p:spTree>",number);
    let start = "<p:sp><p:nvSpPr><p:cNvPr id=\"4\" name=\"Notes\"/><p:cNvSpPr/><p:nvPr><p:ph type=\"body\"/></p:nvPr></p:nvSpPr><p:spPr/><p:txBody><a:bodyPr rot=\"0\"/><a:lstStyle/><a:p><a:r><a:t>";
    let end = "</a:t></a:r></a:p></p:txBody></p:sp>";
    let tail = "<p:extLst/></p:spTree></p:cSld></p:notes>";
    let src = str(head[..],start,"分段</a:t></a:r><a:br/><a:r><a:t>讲稿 &amp; 说明",end,tail);
    assert(opc::set_part(book,key,src[..]));
    var deck = pptx::PresentationDeck { .. };
    assert(pptx::add_slide(deck,pptx::LAYOUT_BLANK) == 0);
    assert(slide_notes::load(book,deck) && deck.slides[0].notes[..] == "分段\n讲稿 & 说明");
    assert(slide_notes::set(book,0,"修改后的内容"));
    let modified = opc::read(book,key);
    assert(find(modified,number) >= 0 && find(modified,"<a:bodyPr rot=\"0\"/>") >= 0 && ends_with(modified,tail));
    assert(opc::read(book,links) == rel[..]);
    assert(slide_notes::load(book,deck) && deck.slides[0].notes[..] == "修改后的内容");

    // No existing body, only a slide-number placeholder. Add a distinct shape.
    assert(opc::set_part(book,key,str(head[..],tail)));
    assert(slide_notes::load(book,deck) && deck.slides[0].notes.len == 0);
    assert(slide_notes::set(book,0,"单独正文"));
    assert(find(opc::read(book,key),number) >= 0);
    assert(slide_notes::load(book,deck) && deck.slides[0].notes[..] == "单独正文");

    var long_note: u8[>..] = [];
    for _ in 171 { long_note.append("长"); }
    assert(long_note.len == 513 && !slide_notes::set(book,0,long_note[..]));
    let too_long = str(head[..],start,long_note[..],end,tail);
    assert(opc::set_part(book,key,too_long[..]));
    assert(slide_notes::load(book,deck) && deck.slides[0].notes.len == 0);
    assert(!slide_notes::editable(book,0) && !slide_notes::set(book,0,"overwrite"));
    assert(opc::read(book,key) == too_long[..]);
    assert(opc::set_part(book,links,opc::relations(opc::relation(1,"notesSlide","../../../outside.xml"))));
    assert(!slide_notes::set(book,0,"invalid") && opc::read(book,key) == too_long[..]);
}
