import std;
import koffice_xml;
import koffice_opc;
import koffice_pptx;

fn test_notes_text_edits_preserve_runs_and_protected_markup() {
    var raw: u8[>..] = [];
    assert(markup::create_blank_pptx(raw));
    var book = opc::Book { .. };
    assert(opc::open(raw[..],book));
    assert(slide_save::apply(book,true,0,"Deck") && slide_notes::set(book,0,"Text"));
    let key = "ppt/notesSlides/notesSlide1.xml";
    let source = str(opc::read(book,key));
    let run = "<a:r><a:t>Text</a:t></a:r>";
    let at = find(source[..],run);
    assert(at > 0);
    let head = str(source[..at],"<a:pPr lvl=\"1\"/><d:r xmlns:d=\"",markup::DRAW_NS,
        "\"><d:rPr b=\"1\"/><d:t xml:space=\"preserve\">");
    let middle = "</d:t></d:r><a:r><a:rPr i=\"1\"><a:hlinkClick action=\"ppaction://hlinkshowjump?jump=nextslide\"/></a:rPr><a:t>";
    let tail = str("</a:t></a:r><a:endParaRPr sz=\"1000\"/>",source[at+run.len..]);
    let rich = str(head[..],"一🙂",middle,"二三",tail[..]);
    assert(opc::set_part(book,key,rich[..]));
    assert(slide_notes::set(book,0,"一😁&三"));
    let expected = str(head[..],"一😁",middle,"&amp;三",tail[..]);
    assert(opc::read(book,key) == expected[..]);
    assert(slide_notes::set(book,0,"一😁&三\n"));
    assert(slide_notes::set(book,0,"一😁&三\n末行"));
    assert(slide_notes::set(book,0,"一😁&三\n"));
    assert(slide_notes::set(book,0,"一😁&三"));
    assert(opc::read(book,key) == expected[..]);
    assert(slide_notes::set(book,0,"一😁&"));
    assert(opc::read(book,key) == str(head[..],"一😁",middle,"&amp;",tail[..])[..]);
    assert(slide_notes::set(book,0,""));
    assert(opc::read(book,key) == str(head[..],middle,tail[..])[..]);
}

fn test_notes_reject_ambiguous_text_without_publishing_changes() {
    var raw: u8[>..] = [];
    assert(markup::create_blank_pptx(raw));
    var book = opc::Book { .. };
    assert(opc::open(raw[..],book));
    assert(slide_save::apply(book,true,0,"Deck") && slide_notes::set(book,0,"Text"));
    let key = "ppt/notesSlides/notesSlide1.xml";
    let source = str(opc::read(book,key));
    let at = find(source[..],"<a:r><a:t>Text");
    assert(at > 0);
    let invalid = ["<a:r><a:t xmlns:a=\"urn:foreign\">X</a:t></a:r>",
        "<a:r><a:t>before<!--opaque-->after</a:t></a:r>",
        "<a:fld type=\"datetime\"><a:t>Today</a:t></a:fld>",
        "</a:p><a:bodyPr rot=\"123\"/><a:p>", "</a:p><a:unknown/><a:p>", "<a:r><a:rPr i=\"1\"/></a:r>", "<a:pPr/><a:br/>"];
    for i in invalid.len {
        let before = str(source[..at],invalid[i],source[at..]);
        assert(opc::set_part(book,key,before[..]));
        assert(!slide_notes::set(book,0,"Do not replace"));
        assert(opc::read(book,key) == before[..]);
    }
}

fn test_slide_transition_preserves_timing_and_refuses_embedded_sound() {
    var raw: u8[>..] = [];
    assert(markup::create_blank_pptx(raw));
    var book = opc::Book { .. };
    assert(opc::open(raw[..],book));
    assert(slide_save::apply(book,true,0,"Deck"));
    let key = "ppt/slides/slide1.xml";
    let src = str("<p:sld xmlns:p=\"",markup::PPT_NS,"\"><p:cSld/><p:clrMapOvr/><p:timing/><p:extLst/></p:sld>");
    assert(opc::set_part(book,key,src[..]));
    assert(slide_import::write_transition(book,key,"fade",5000));
    assert(find(opc::read(book,key),"advTm=\"5000\"><p:fade/></p:transition><p:timing/>") > 0);
    assert(!slide_import::write_transition(book,key,"invalid",0));
    assert(!slide_import::write_transition(book,key,"push",2));
    assert(slide_import::write_transition(book,key,"push",0));
    assert(find(opc::read(book,key),"advTm") < 0);
    assert(slide_import::write_transition(book,key,"none",0));
    assert(opc::read(book,key) == src[..]);
    let audio = str("<p:sld xmlns:p=\"",markup::PPT_NS,"\"><p:cSld/><p:transition><p:sndAc/></p:transition></p:sld>");
    assert(opc::set_part(book,key,audio[..]));
    assert(!slide_import::write_transition(book,key,"fade",0));
    assert(opc::read(book,key) == audio[..]);
}
