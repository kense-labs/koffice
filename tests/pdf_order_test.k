import std;
import os;
import koffice_pdf;

fn page_order_document(doc: pdf::PdfDocument&) {
    var raw: u8[>..] = [];
    assert(read_file("tests/fixtures/pdf/ent_flate_vec_01.pdf",raw));
    assert(pdf::open_bytes(raw[..],doc));
    assert(pdf::insert_blank_page(doc,1) && pdf::insert_blank_page(doc,2));
    assert(pdf::rotate_page(doc,1,90) && pdf::rotate_page(doc,2,180));
    assert(pdf::add_annotation(doc,0,pdf::TOOL_FREETEXT,0.1,0.2,0.4,0.1,0x0A344E,"关联原页") > 0);
    assert(pdf::add_evidence_region(doc,"p",0,0.3,0.6,0.1,0.2,"原页"));
    assert(pdf::activate_evidence(doc,"p"));
    doc.active_page = 0;
    doc.dirty = false;
}

fn test_page_order_tracks_vector_commands_notes_and_evidence() {
    var doc = pdf::PdfDocument { .. };
    page_order_document(doc);
    let old = doc.pages[0].object_id;
    assert(pdf::can_change_page_order(doc));
    let order: i64[3] = [2,0,1];
    assert(pdf::set_page_order(doc,order[..]));
    assert(doc.dirty && doc.active_page == 1 && doc.pages[1].object_id == old);
    assert(doc.pages[0].rotation_deg == 180 && doc.pages[2].rotation_deg == 90);
    assert(doc.annotations[0].page_index == 1 && !doc.annotations[0].deleted);
    assert(doc.evidence[0].page_index == 1 && doc.evidence[0].active);
    assert(doc.draw_cmds.len > 0);
    for cmd in doc.draw_cmds { assert(cmd.page_index == 1); }
    let deleted: i64[2] = [1,0];
    assert(pdf::delete_pages(doc,deleted[..]));
    assert(doc.pages.len == 1 && doc.active_page == 0 && doc.pages[0].rotation_deg == 90);
    assert(doc.annotations[0].deleted && doc.annotations[0].page_index == -1);
    assert(!doc.evidence[0].active && doc.evidence[0].page_index == -1);
    for cmd in doc.draw_cmds { assert(cmd.page_index == -1); }
    assert(!pdf::delete_page(doc,0));
}

fn test_bad_page_index_list_cannot_partially_modify_document_or_export() {
    var doc = pdf::PdfDocument { .. };
    page_order_document(doc);
    let old = doc.pages[0].object_id;
    var out: u8[>..] = [];
    out.append("keep");
    for v in [-1,1,3] {
        let wrong: i64[2] = [1,v];
        assert(!pdf::set_page_order(doc,wrong[..]));
        assert(!pdf::delete_pages(doc,wrong[..]));
        assert(!pdf::export_pages(doc,0,2,out,wrong[..]));
        assert(out[..] == "keep");
        assert(doc.pages.len == 3 && doc.pages[0].object_id == old && !doc.dirty);
        assert(doc.annotations[0].page_index == 0 && doc.evidence[0].active);
    }
    let selection: i64[2] = [2,0];
    assert(pdf::export_pages(doc,0,2,out,selection[..]));
    var copy = pdf::PdfDocument { .. };
    assert(pdf::open_bytes(out[..],copy));
    assert(copy.pages.len == 2 && copy.pages[0].rotation_deg == 180 && copy.pages[1].rotation_deg == 0);
    assert(copy.annotations.len == 1 && copy.annotations[0].text[..] == "关联原页" && copy.annotations[0].page_index == 1);
    assert(doc.pages.len == 3 && !doc.dirty);
}
