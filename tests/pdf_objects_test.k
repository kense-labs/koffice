import std;
import os;
import koffice_pdf;

fn test_pdf_object_reader() {
    var raw: u8[>..] = [];
    assert(read_file("tests/fixtures/pdf/ent_flate_vec_01.pdf", raw));
    var body: i64[>..] = [];
    var offsets: i64[>..] = [];
    let pos, a, z = pdf::read_xref(raw[..], body, offsets);
    assert(pos > 0 && a > pos && z > a);
    let trailer = raw[a..z];
    let root = pdf::ref_id(pdf::field(trailer, "/Root"));
    assert(root == 1);
    let catalog, _ = pdf::get_dict(raw[..],body[..],root);
    assert(pdf::field(catalog, "/Type") == "/Catalog");
    let page, _ = pdf::get_dict(raw[..],body[..],3);
    var box: f64[..4] = [];
    assert(pdf::number_array(pdf::field(page,"/MediaBox"), box));
    assert(box.len == 4 && box[2] == 595.0 && box[3] == 842.0);
    box.clear();
    assert(!pdf::number_array("[0 0 ? 842]", box));
    box.clear();
    assert(pdf::number_array("[0 0\n595\r842]", box));
}

fn test_pdf_lossless_rotation_unicode_annotations_and_reopen() {
    var raw: u8[>..] = [];
    assert(read_file("tests/fixtures/pdf/ent_flate_vec_01.pdf",raw));
    var doc = pdf::PdfDocument { .. };
    assert(pdf::open_bytes(raw[..],doc));
    var bytes: u8[>..] = [];
    assert(pdf::export_organized_pdf(doc,bytes));
    assert(raw[..] == bytes[..]);
    let text = "（说明）Reviewed 🌟\\()";
    assert(pdf::add_annotation(doc,0,pdf::TOOL_FREETEXT,0.2,0.25,0.3,0.2,0x2864E8,text) > 0);
    assert(pdf::rotate_page(doc,0,90));
    assert(pdf::export_organized_pdf(doc,bytes));
    assert(starts_with(bytes[..],raw[..]));
    var two = pdf::PdfDocument { .. };
    assert(pdf::open_bytes(bytes[..],two));
    assert(two.pages.len == 1 && two.pages[0].rotation_deg == 90);
    assert(two.text_pool[..] == doc.text_pool[..] && two.flate_streams_decoded == 1);
    assert(two.draw_cmds.len == doc.draw_cmds.len);
    assert(two.annotations.len == 1 && two.annotations[0].kind == pdf::TOOL_FREETEXT);
    assert(two.annotations[0].text[..] == text && two.annotations[0].color_rgb == 0x2864E8);
    assert(pdf::rotate_page(two,0,90));
    assert(pdf::export_organized_pdf(two,bytes));
    assert(pdf::open_bytes(bytes[..],doc));
    assert(doc.pages.len == 1 && doc.pages[0].rotation_deg == 180);
    assert(doc.annotations.len == 1 && doc.annotations[0].text[..] == text);
    assert(pdf::delete_annotation(doc,doc.annotations[0].id));
    assert(pdf::export_organized_pdf(doc,bytes));
    assert(pdf::open_bytes(bytes[..],two) && two.annotations.len == 0);

    pdf::set_form_field(two,"field","value");
    assert(!pdf::export_organized_pdf(two,bytes) && bytes.len == 0);
}

fn test_pdf_reject_malformed_media_box_and_untrusted_xref() {
    var raw: u8[>..] = [];
    assert(read_file("tests/fixtures/pdf/ent_flate_vec_01.pdf",raw));
    let i = find(raw[..],"/MediaBox [0 0");
    assert(i >= 0);
    raw[i+12] = '\n';
    var doc = pdf::PdfDocument { .. };
    assert(pdf::open_bytes(raw[..],doc));
    raw[i+13] = 'X';
    assert(!pdf::open_bytes(raw[..],doc));
    var out: u8[>..] = [];
    assert(!pdf::export_organized_pdf(doc,out) && out.len == 0);
    raw[i+13] = '0';
    let j = rfind(raw[..],"startxref");
    raw[j+10] = '9';
    assert(!pdf::open_bytes(raw[..],doc));
    assert(!pdf::export_organized_pdf(doc,out) && out.len == 0);
}
