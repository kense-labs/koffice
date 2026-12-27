import std;
import koffice_docx;
import koffice_pdf;
import koffice_raster;
import text.unicode;

fn test_pdf_search_unicode_spans_literal_and_supplementary() {
    var doc = writer::WriterDocument { .. };
    let word = "收入 (Revenue) \\ USD — café 😀";
    writer::add_paragraph(doc,word,24);
    writer::add_paragraph(doc,"After (span)",24);
    var bytes: u8[>..] = [];
    assert(writer::export_searchable_pdf(doc,bytes));
    assert(find(bytes[..],"/ToUnicode") > 0);
    assert(find(bytes[..],"<D83DDE00>") > 0);
    var pdf_doc = pdf::PdfDocument { .. };
    assert(pdf::open_bytes(bytes[..],pdf_doc));
    assert(pdf_doc.text_pool[..] == str(word," After (span)"));
    var hits: pdf::PdfSearchHit[>..] = [];
    assert(pdf::search_text(pdf_doc,"收入",hits) == 1);
    assert(pdf::search_text(pdf_doc,"😀",hits) == 1);
}

fn test_pdf_wrapped_rows_page_start_and_position() {
    var doc = writer::WriterDocument { .. };
    writer::doc_init(doc,"","KOffice");
    var long: u8[>..] = [];
    for i in 500 { format(long,"group",i," "); }
    writer::add_paragraph(doc,long[..],24);
    writer::add_page_break(doc);
    writer::add_table_block(doc,"Final | Row",36,0);
    var bytes: u8[>..] = [];
    assert(writer::export_searchable_pdf(doc,bytes));
    var parsed = pdf::PdfDocument { .. };
    assert(pdf::open_bytes(bytes[..],parsed));
    assert(parsed.pages.len >= 3);
    var hits: pdf::PdfSearchHit[>..] = [];
    assert(pdf::search_text(parsed,"Final | Row",hits) == 1);
    assert(hits[0].page_index == parsed.pages.len-1);
    assert(pdf::search_text(parsed,"group499",hits) == 1);
    var last = -1;
    var y = 0.0;
    for cmd in parsed.draw_cmds {
        assert(cmd.y > 70.0);
        if last == cmd.page_index { assert(cmd.y < y); }
        last = cmd.page_index;
        y = cmd.y;
    }
}

fn test_pdf_font_subset_crosses_one_byte_boundary() {
    var doc = writer::WriterDocument { .. };
    var text: u8[>..] = [];
    for i in 257 { assert(unicode::encode_rune((0x4E00+i) as! u32,text)); }
    writer::add_paragraph(doc,text[..],24);
    var bytes: u8[>..] = [];
    var fonts = raster::Canvas { .. };
    var report = writer::PdfReport { .. };
    assert(writer::export_pdf(doc,fonts,report,bytes));
    assert(report.missing_glyphs == 257);
    assert(find(bytes[..],"/F3 12 Tf") > 0);
    var parsed = pdf::PdfDocument { .. };
    assert(pdf::open_bytes(bytes[..],parsed));
    var hits: pdf::PdfSearchHit[>..] = [];
    assert(pdf::search_text(parsed,text[text.len-6..],hits) == 1);
}
