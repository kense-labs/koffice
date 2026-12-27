import std;
import os;
import koffice_pdf;

fn test_extract_current_page_preserves_text_rotation_and_note() {
    var raw: u8[>..] = [];
    assert(read_file("tests/fixtures/pdf/ent_flate_vec_01.pdf",raw));
    var doc = pdf::PdfDocument { .. };
    assert(pdf::open_bytes(raw[..],doc));
    assert(pdf::insert_blank_page(doc,0));
    assert(pdf::rotate_page(doc,1,90));
    assert(pdf::add_annotation(doc,1,pdf::TOOL_FREETEXT,0.1,0.2,0.3,0.1,0x00FFAA,"校对") > 0);
    var bytes: u8[>..] = [];
    assert(!pdf::export_pages(doc,0,0,bytes) && !pdf::export_pages(doc,-1,1,bytes));
    assert(!pdf::export_pages(doc,1,2,bytes) && !pdf::export_pages(doc,2,1,bytes));
    assert(pdf::export_pages(doc,1,1,bytes) && find(bytes[..],"/Prev") < 0);
    var reopened = pdf::PdfDocument { .. };
    assert(pdf::open_bytes(bytes[..],reopened) && reopened.pages.len == 1);
    assert(reopened.pages[0].rotation_deg == 90 && reopened.text_pool[..] == doc.text_pool[..]);
    assert(reopened.annotations.len == 1 && reopened.annotations[0].text[..] == "校对");
    assert(find(bytes[..],"/P 3 0 R") > 0);
    assert(pdf::export_pages(doc,0,1,bytes));
    assert(pdf::open_bytes(bytes[..],reopened) && reopened.pages[0].width_pt == 595);
    assert(find(bytes[..],"595.28 841.89") > 0 && find(bytes[..],"/FlateDecode") < 0);
    assert(reopened.annotations.len == 0 && reopened.text_pool.len == 0);
    assert(doc.dirty && doc.pages.len == 2 && doc.annotations.len == 1);
}

fn extract_fixture(data: u8[>..]&, catalog: const u8[:], note: const u8[:]) {
    data.clear();
    data.append("%PDF-1.7\n");
    var offsets: i64[>..] = [];
    offsets.push(0);
    offsets.push(data.len);
    format(data,"1 0 obj\n<< /Type /Catalog /Pages 2 0 R ",catalog," >>\nendobj\n");
    offsets.push(data.len);
    data.append("2 0 obj\n<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 /MediaBox [10 20 330.25 520.75] /CropBox [10 22 300 510] /Rotate 270 >>\nendobj\n");
    offsets.push(data.len);
    data.append("3 0 obj\n<< /Type /Page /Parent 2 0 R /Annots [5 0 R] >>\nendobj\n");
    offsets.push(data.len);
    data.append("4 0 obj\n<< /Type /Page /Parent 2 0 R /Annots [6 0 R] >>\nendobj\n");
    offsets.push(data.len);
    format(data,"5 0 obj\n<< /Type /Annot /Subtype /FreeText /Rect [30 40 90 100] /Contents (Previous) ",note," >>\nendobj\n");
    offsets.push(data.len);
    data.append("6 0 obj\n<< /Type /Annot /Subtype /FreeText /P 4 0 R /Rect [30 40 90 100] /Contents (Excluded) >>\nendobj\n");
    assert(pdf::write_index(data,offsets[..],"<< /Root 1 0 R /Size 7 >>"));
}

fn test_extract_omits_excluded_pages_and_previous_annotation() {
    var data: u8[>..] = [];
    var doc = pdf::PdfDocument { .. };
    extract_fixture(data,"","/P 3 0 R");
    assert(pdf::open_bytes(data[..],doc));
    assert(pdf::set_free_text(doc,0,doc.annotations[0].id,"New"));
    var saved: u8[>..] = [];
    assert(pdf::export_organized_pdf(doc,saved));
    assert(find(saved[..],"Previous") > 0 && find(saved[..],"Excluded") > 0);
    assert(pdf::open_bytes(saved[..],doc));
    assert(pdf::delete_page(doc,1));
    assert(pdf::export_pages(doc,0,1,data));
    assert(find(data[..],"Previous") < 0 && find(data[..],"Excluded") < 0 && find(data[..],"/Prev") < 0);
    assert(find(data[..],"10 20 330.25 520.75") > 0 && find(data[..],"10 22 300 510") > 0);
    assert(pdf::open_bytes(data[..],doc) && doc.pages.len == 1 && doc.pages[0].rotation_deg == 270);
    assert(doc.annotations.len == 1 && doc.annotations[0].text[..] == "New");
}

fn test_extract_refuses_unsupported_document_and_note_without_output() {
    for extra in ["/Names << /EmbeddedFiles << >> >>","/AcroForm << /Fields [] >>","/Perms << >>","/OpenAction 3 0 R"] {
        var data: u8[>..] = [];
        var doc = pdf::PdfDocument { .. };
        var out = str("unchanged");
        extract_fixture(data,extra,"");
        assert(pdf::open_bytes(data[..],doc));
        assert(!pdf::export_pages(doc,0,1,out) && out[..] == "unchanged");
    }
    for extra in ["/P 4 0 R","/AP << /N 6 0 R >>","/RC (Rich)","/C [6 0 R]","/AA << >>"] {
        var data: u8[>..] = [];
        var doc = pdf::PdfDocument { .. };
        var out = str("unchanged");
        extract_fixture(data,"",extra);
        assert(pdf::open_bytes(data[..],doc));
        assert(!pdf::export_pages(doc,0,1,out) && out[..] == "unchanged");
    }
}
