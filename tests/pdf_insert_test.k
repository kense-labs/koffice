import std;
import koffice_pdf;

fn insert_fixture(raw: u8[>..]&, catalog: const u8[:], form: const u8[:], field_type: const u8[:]) {
    raw.clear();
    raw.append("%PDF-1.7\n");
    var offsets: i64[>..] = [];
    offsets.push(0);
    offsets.push(raw.len);
    format(raw,"1 0 obj\n<< /Type /Catalog /Pages 2 0 R /AcroForm 4 0 R /Names << /EmbeddedFiles << /Names [(note.txt) 6 0 R] >> >> ",catalog," >>\nendobj\n");
    offsets.push(raw.len);
    raw.append("2 0 obj\n<< /Type /Pages /Count 1 /Kids [3 0 R] /Rotate 90 /CropBox [11 12 300 340] >>\nendobj\n");
    offsets.push(raw.len);
    raw.append("3 0 obj\n<< /Type /Page /Parent 2 0 R /Resources << >> /MediaBox [10 11 311.25 441.5] /Annots [5 0 R] >>\nendobj\n");
    offsets.push(raw.len);
    format(raw,"4 0 obj\n<< /Fields [5 0 R] ",form," >>\nendobj\n");
    offsets.push(raw.len);
    format(raw,"5 0 obj\n<< /Type /Annot /Subtype /Widget /P 3 0 R /Rect [20 30 80 40] /FT ",field_type," /T (Name) /V (Apple) >>\nendobj\n");
    offsets.push(raw.len);
    raw.append("6 0 obj\n<< /Type /Filespec /F (note.txt) /EF << /F 7 0 R >> >>\nendobj\n");
    offsets.push(raw.len);
    raw.append("7 0 obj\n<< /Type /EmbeddedFile /Length 5 >>\nstream\nNotes\nendstream\nendobj\n");
    assert(pdf::write_index(raw,offsets[..],"<< /Root 1 0 R /Size 8 >>"));
}

fn test_pdf_insert_keeps_widgets_files_and_new_annotation_references() {
    var raw: u8[>..] = [];
    var doc = pdf::PdfDocument { .. };
    var saved: u8[>..] = [];
    assert(!pdf::insert_blank_page(doc,0));
    insert_fixture(raw,"","/SigFlags 0","/Tx");
    assert(pdf::open_bytes(raw[..],doc));
    assert(!pdf::insert_blank_page(doc,-1) && !pdf::insert_blank_page(doc,2));
    assert(!doc.dirty && doc.pages.len == 1);
    assert(pdf::add_evidence_region(doc,"note",0,0.1,0.2,0.3,0.1,"Note"));
    assert(pdf::insert_blank_page(doc,0) && doc.evidence[0].page_index == 1);
    assert(pdf::add_annotation(doc,0,pdf::TOOL_FREETEXT,0.2,0.2,0.4,0.1,0x123ABC,"校对") > 0);
    assert(pdf::insert_blank_page(doc,2) && doc.active_page == 2);
    assert(pdf::rotate_page(doc,2,270));
    assert(pdf::export_organized_pdf(doc,saved) && starts_with(saved[..],raw[..]));
    var reopened = pdf::PdfDocument { .. };
    assert(pdf::open_bytes(saved[..],reopened) && reopened.pages.len == 3);
    assert(reopened.pages[0].rotation_deg == 0 && reopened.pages[2].rotation_deg == 270);
    assert(reopened.pages[1].object_id == 3 && reopened.pages[1].rotation_deg == 90);
    assert(reopened.annotations.len == 1 && reopened.annotations[0].text[..] == "校对");
    let annotation, _ = pdf::get_dict(saved[..],reopened.body[..],reopened.annotations[0].object_id);
    assert(pdf::ref_id(pdf::field(annotation,"/P")) == reopened.pages[0].object_id);
    let blank, _ = pdf::get_dict(saved[..],reopened.body[..],reopened.pages[0].object_id);
    assert(pdf::field(blank,"/MediaBox") == "[0 0 595.28 841.89]");
    assert(pdf::field(blank,"/CropBox") == "[0 0 595.28 841.89]");
    let original, _ = pdf::get_dict(saved[..],reopened.body[..],3);
    assert(pdf::field(original,"/MediaBox") == "[10 11 311.25 441.5]");
    var refs: i64[>..] = [];
    assert(pdf::ref_list(pdf::field(original,"/Annots"),refs) && refs.len == 1 && refs[0] == 5);
    for i in 7 {
        let id = i+1;
        if id != 2 && id != 3 { assert(doc.offsets[id] == reopened.offsets[id]); }
    }
    var again: u8[>..] = [];
    assert(pdf::export_organized_pdf(doc,again) && again[..] == saved[..]);
    pdf::set_form_field(doc,"Name","new");
    assert(!pdf::insert_blank_page(doc,1) && doc.pages.len == 3);
}

fn test_pdf_insert_rejects_unsafe_catalog_changes() {
    var raw: u8[>..] = [];
    var doc = pdf::PdfDocument { .. };
    let catalogs: const u8[:][5] = ["/Perms << >>", "/PageLabels << /Nums [0 << /S /D >>] >>","","",""];
    let forms: const u8[:][5] = ["","","/XFA 7 0 R","/SigFlags 3",""];
    for i in catalogs.len {
        insert_fixture(raw,catalogs[i],forms[i],if i == 4 { "/Sig" } else { "/Tx" });
        assert(pdf::open_bytes(raw[..],doc));
        assert(!pdf::insert_blank_page(doc,1) && !doc.dirty && doc.pages.len == 1);
        var saved: u8[>..] = [];
        assert(pdf::export_organized_pdf(doc,saved) && saved[..] == raw[..]);
    }
}

fn test_inserted_page_does_not_allow_detaching_an_existing_widget() {
    var raw: u8[>..] = [];
    insert_fixture(raw,"","/SigFlags 0","/Tx");
    var doc = pdf::PdfDocument { .. };
    assert(pdf::open_bytes(raw[..],doc) && pdf::insert_blank_page(doc,1));
    var saved: u8[>..] = [];
    assert(pdf::export_organized_pdf(doc,saved));
    var reopened = pdf::PdfDocument { .. };
    assert(pdf::open_bytes(saved[..],reopened));
    assert(pdf::can_insert_blank_page(reopened) && !pdf::can_change_page_order(reopened));
    assert(!pdf::swap_pages(reopened,0,1) && !pdf::delete_page(reopened,0));
    assert(!reopened.dirty && reopened.pages.len == 2 && reopened.pages[0].object_id == 3);
    var unchanged: u8[>..] = [];
    assert(pdf::export_organized_pdf(reopened,unchanged) && unchanged[..] == saved[..]);
}
