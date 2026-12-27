import std;
import koffice_docx;
import koffice_opc;
import koffice_pptx;

const PAGE1: const u8[:] = "ppt/slides/slide1.xml";
const PAGE2: const u8[:] = "ppt/slides/slide2.xml";
const PAGE3: const u8[:] = "ppt/slides/slide3.xml";
const FIRST: const u8[:] = "/slide[1]";
const SECOND: const u8[:] = "/slide[2]";
const TOP: const u8[:] = "/slide[1]/shape[1]";
const LOWER: const u8[:] = "/slide[1]/shape[2]";

fn presentation_fixture(book: opc::Book&) {
    var data: u8[>..] = [];
    assert(markup::create_blank_pptx(data) && opc::open(data[..],book));
    assert(slide_save::apply(book,true,0,"First"));
    assert(slide_save::apply(book,false,0,"Second"));
    assert(slide_save::apply(book,true,0,"End"));
}

fn test_slide_copy_move_swap_remove_resolve_order_and_preserve_part_identity() {
    var book = opc::Book { .. };
    presentation_fixture(book);
    let source = str(opc::read(book,PAGE1));
    let other = str(opc::read(book,PAGE2));
    let pos = ooxml_rich::BlockPosition { .. };
    var a: u8[>..] = [];
    var b: u8[>..] = [];
    var changed = false;
    assert(slide_arrange::edit(book,"copy",FIRST,"/",pos,"",a,b,changed) == "");
    assert(changed && a[..] == SECOND && opc::read(book,PAGE3) == source[..]);
    assert(find(opc::read(book,"[Content_Types].xml"),PAGE3) > 0);
    assert(opc::read(book,"ppt/slides/_rels/slide3.xml.rels") == opc::read(book,"ppt/slides/_rels/slide1.xml.rels"));
    assert(slide_arrange::edit(book,"move",FIRST,"/presentation",pos,"",a,b,changed) == "");
    assert(changed && a[..] == "/slide[3]");
    assert(slide_arrange::edit(book,"swap",FIRST,"",pos,SECOND,a,b,changed) == "");
    assert(changed && a[..] == SECOND && b[..] == FIRST);
    assert(slide_arrange::edit(book,"remove",SECOND,"",pos,"",a,b,changed) == "");
    assert(changed && opc::index(book,PAGE3) == -1 && opc::index(book,"ppt/slides/_rels/slide3.xml.rels") == -1);
    assert(find(opc::read(book,"[Content_Types].xml"),PAGE3) < 0);
    var bytes: u8[>..] = [];
    var opened = opc::Book { .. };
    var slides = ooxml::SheetList { .. };
    assert(opc::save_book(book,bytes) && opc::open(bytes[..],opened) && ooxml::list_slides(opened,slides));
    assert(slides.items.len == 2 && ooxml::sheet_part(slides,0) == PAGE2 && ooxml::sheet_part(slides,1) == PAGE1);
    assert(opc::read(opened,PAGE1) == source[..] && opc::read(opened,PAGE2) == other[..]);
}

fn test_shape_copy_allocates_identity_and_counts_only_siblings() {
    var book = opc::Book { .. };
    presentation_fixture(book);
    var result: u8[>..] = [];
    var second: u8[>..] = [];
    var changed = false;
    let front = ooxml_rich::BlockPosition { index:0, .. };
    let pos = ooxml_rich::BlockPosition { .. };
    assert(slide_tables::insert(book,FIRST,2,2,result) == "");
    assert(slide_arrange::edit(book,"copy",LOWER,FIRST,front,"",result,second,changed) == "");
    assert(changed && result[..] == TOP && find(opc::read(book,PAGE1),"Aster Copy 5") > 0);
    let table = "/slide[1]/table[1]";
    assert(slide_arrange::edit(book,"swap",TOP,"",pos,table,result,second,changed) == "");
    assert(changed && result[..] == "/slide[1]/shape[3]" && second[..] == table);
    let after = ooxml_rich::BlockPosition { anchor:table, after:true, .. };
    assert(slide_arrange::edit(book,"move",LOWER,"",after,"",result,second,changed) == "");
    assert(result[..] == TOP);
    assert(slide_arrange::edit(book,"remove","/slide[1]/shape[3]","",pos,"",result,second,changed) == "");
    assert(find(opc::read(book,PAGE1),"Aster Copy 5") < 0);
    assert(slide_arrange::edit(book,"swap",TOP,"",pos,TOP,result,second,changed) == "" && !changed);
}

fn test_reject_relationship_copy_and_dangling_target_without_mutation() {
    var book = opc::Book { .. };
    presentation_fixture(book);
    var link = ooxml::Hyperlink { external:false, .. };
    link.target.append("slide[2]");
    var path: u8[>..] = [];
    var peer: u8[>..] = [];
    var changed = false;
    assert(slide_links::write(book,TOP,link,false,path) == "");
    let pos = ooxml_rich::BlockPosition { .. };
    var before: u8[>..] = [];
    assert(opc::save_book(book,before));
    assert(slide_arrange::edit(book,"copy",FIRST,"",pos,"",path,peer,changed) == "use.office.presentation_slide_copy_unsupported");
    assert(slide_arrange::edit(book,"copy",TOP,"",pos,"",path,peer,changed) == "use.office.presentation_object_copy_unsupported");
    assert(slide_arrange::edit(book,"remove",SECOND,"",pos,"",path,peer,changed) == "use.office.batch_validation_failed");
    assert(slide_arrange::edit(book,"move",TOP,SECOND,pos,"",path,peer,changed) == "use.office.mutation_parent_unsupported");
    var after: u8[>..] = [];
    assert(opc::save_book(book,after) && after[..] == before[..]);
    assert(slide_arrange::edit(book,"remove",TOP,"",pos,"",path,peer,changed) == "");
    assert(find(opc::read(book,"ppt/slides/_rels/slide1.xml.rels"),"slide2.xml") < 0);
    assert(slide_arrange::edit(book,"remove",SECOND,"",pos,"",path,peer,changed) == "");
}

fn test_editing_slide_order_keeps_notes_owned_by_exactly_one_slide() {
    var book = opc::Book { .. };
    presentation_fixture(book);
    assert(slide_notes::set(book,0,"原备注"));
    let pos = ooxml_rich::BlockPosition { .. };
    var a: u8[>..] = [];
    var b: u8[>..] = [];
    var changed = false;
    assert(slide_arrange::edit(book,"copy",FIRST,"",pos,"",a,b,changed) == slide_arrange::SLIDE_COPY);
    assert(slide_arrange::edit(book,"copy",FIRST,"",pos,"",a,b,changed,true) == "" && changed);
    var source: u8[>..] = [];
    var source_text: u8[>..] = [];
    var copy: u8[>..] = [];
    var copy_text: u8[>..] = [];
    assert(slide_notes::read_note(book,PAGE1,source,source_text));
    assert(slide_notes::read_note(book,PAGE3,copy,copy_text));
    assert(source[..] != copy[..] && source_text[..] == "原备注" && copy_text[..] == source_text[..]);
    assert(opc::read(book,copy[..]) == opc::read(book,source[..]));
    assert(slide_notes::set(book,1,"副本"));
    assert(slide_notes::read_note(book,PAGE1,source,source_text) && source_text[..] == "原备注");
    assert(slide_notes::read_note(book,PAGE3,copy,copy_text) && copy_text[..] == "副本");
    assert(slide_arrange::edit(book,"remove",FIRST,"",pos,"",a,b,changed,true) == "" && changed);
    assert(opc::index(book,source[..]) < 0 && opc::index(book,slide_notes::rel_key(source[..])[..]) < 0);
    assert(opc::index(book,PAGE1) < 0 && opc::index(book,PAGE3) >= 0);
    assert(slide_notes::read_note(book,PAGE3,copy,copy_text) && copy_text[..] == "副本");
}

fn test_slide_order_rejects_inconsistent_notes_ownership_without_partial_change() {
    var book = opc::Book { .. };
    presentation_fixture(book);
    assert(slide_notes::set(book,0,"不可误删"));
    var note: u8[>..] = [];
    var text: u8[>..] = [];
    assert(slide_notes::read_note(book,PAGE1,note,text));
    let wrong = opc::relations(opc::relation(1,"slide","../slides/slide2.xml"));
    assert(opc::set_part(book,slide_notes::rel_key(note[..])[..],wrong[..]));
    var before: u8[>..] = [];
    assert(opc::save_book(book,before));
    var a: u8[>..] = [];
    var b: u8[>..] = [];
    var changed = false;
    let pos = ooxml_rich::BlockPosition { .. };
    for i in 2 {
        let operation = if i == 0 { "copy" } else { "remove" };
        assert(slide_arrange::edit(book,operation,FIRST,"",pos,"",a,b,changed,true).len > 0 && !changed);
        var after: u8[>..] = [];
        assert(opc::save_book(book,after) && after[..] == before[..]);
    }
}

fn test_clipboard_keeps_the_selected_page_and_its_own_notes() {
    var book = opc::Book { .. };
    presentation_fixture(book);
    assert(slide_notes::set(book,0,"First note"));
    let initial = str(opc::read(book,PAGE1));
    var bytes: u8[>..] = [];
    assert(slide_arrange::capture_slide(book,0,bytes));
    var captured = opc::Book { .. };
    assert(opc::open_archive(bytes[..],captured,opc::MAX_FILE,opc::MAX_INFLATED));
    assert(opc::read(captured,PAGE1) == initial[..] && opc::index(captured,PAGE2) < 0);
    assert(opc::index(captured,"ppt/presentation.xml") < 0);
    assert(slide_notes::set(book,0,"Changed") && slide_save::apply(book,false,0,"Not copied"));
    let pos = ooxml_rich::BlockPosition { .. };
    var a: u8[>..] = [];
    var b: u8[>..] = [];
    var changed = false;
    assert(slide_arrange::edit(book,"copy",SECOND,"",pos,"",a,b,changed,true,bytes[..]) == "");
    assert(changed && a[..] == "/slide[3]" && opc::read(book,PAGE3) == initial[..]);
    var deck = pptx::PresentationDeck { .. };
    assert(slide_import::load(book,deck) && slide_notes::load(book,deck));
    assert(deck.slides.len == 3 && deck.slides[0].notes[..] == "Changed");
    assert(deck.slides[2].notes[..] == "First note");
}

fn test_clipboard_refuses_mismatched_layouts_without_changing_the_target() {
    var book = opc::Book { .. };
    presentation_fixture(book);
    var bytes: u8[>..] = [];
    assert(slide_arrange::capture_slide(book,0,bytes));
    var layout: u8[>..] = [];
    assert(slide_notes::related(book,PAGE1,"slideLayout",layout) && layout.len > 0);
    let edited = str(opc::read(book,layout[..]),"<!-- other layout -->");
    assert(opc::set_part(book,layout[..],edited[..]));
    var before: u8[>..] = [];
    var after: u8[>..] = [];
    assert(opc::save_book(book,before));
    let pos = ooxml_rich::BlockPosition { .. };
    var a: u8[>..] = [];
    var b: u8[>..] = [];
    var changed = false;
    assert(slide_arrange::edit(book,"copy",FIRST,"",pos,"",a,b,changed,true,bytes[..]) == slide_arrange::SLIDE_COPY);
    assert(!changed && opc::save_book(book,after) && before[..] == after[..]);
}

fn test_slide_clipboard_rejects_another_slide_reached_as_an_image() {
    var book = opc::Book { .. };
    presentation_fixture(book);
    let edges = opc::relations(str(opc::relation(1,"slideLayout","../slideLayouts/slideLayout1.xml")[..],
                                  opc::relation(2,"image","slide2.xml")[..]));
    assert(opc::set_part(book,"ppt/slides/_rels/slide1.xml.rels",edges[..]));
    var bytes: u8[>..] = [];
    assert(!slide_arrange::capture_slide(book,0,bytes) && bytes.len == 0);
}

fn test_slide_clipboard_refuses_shared_part_with_different_relationships() {
    var book = opc::Book { .. };
    presentation_fixture(book);
    let owner = "ppt/slideMasters/_rels/slideMaster1.xml.rels";
    assert(opc::delete_part(book,owner));
    var bytes: u8[>..] = [];
    assert(slide_arrange::capture_slide(book,0,bytes));
    var clip = opc::Book { .. };
    assert(opc::open_archive(bytes[..],clip,opc::MAX_FILE,opc::MAX_INFLATED));
    assert(slide_arrange::shared_slide_resources(clip,book));
    let edges = opc::relations(opc::relation(1,"slideLayout","../slideLayouts/slideLayout1.xml"));
    assert(opc::set_part(book,owner,edges[..]));
    assert(!slide_arrange::shared_slide_resources(clip,book));
}
