import std;
import os;
import koffice_opc;
import koffice_xlsx;
import koffice_docx;
import koffice_pdf;
import koffice_formula;

fn test_xlsx_shared_strings_and_styles_enterprise() {
    var raw: u8[>..] = [];
    assert(os::read_file("tests/fixtures/xlsx/ent_sst_styles_01.xlsx", raw) && raw.len > 100);
    var book = opc::Book { .. };
    assert(opc::open(raw[..], book));

    // 1. Parse xl/sharedStrings.xml including rich <si><r><t> and XML entity unescaping
    var sst = xlsx_ops::SharedStringTable { .. };
    let cnt = xlsx_ops::sst_parse(book, sst);
    assert(cnt == 5);
    let s0, ok0 = xlsx_ops::sst_get(sst, 0);
    let s3, ok3 = xlsx_ops::sst_get(sst, 3);
    assert(ok0 && s0 == "Region-1");
    assert(ok3 && s3 == "Revenue & Margin");
    let _, bad = xlsx_ops::sst_get(sst, 99);
    assert(!bad);

    // 2. Intern deduplicates existing strings and appends new strings + serializes cleanly
    assert(xlsx_ops::sst_intern(sst, "East") == 1);
    let idx_new = xlsx_ops::sst_intern(sst, "APAC & EMEA");
    assert(idx_new == 5);
    assert(xlsx_ops::sst_write_to_book(book, sst));
    var sst2 = xlsx_ops::SharedStringTable { .. };
    assert(xlsx_ops::sst_parse(book, sst2) == 6);
    let s5, ok5 = xlsx_ops::sst_get(sst2, 5);
    assert(ok5 && s5 == "APAC & EMEA");

    // 3. Parse xl/styles.xml and format currency & percent styles
    var st = xlsx_ops::WorkbookStyles { .. };
    assert(xlsx_ops::styles_parse(book, st) == 3);
    var fbuf: u8[>..] = [];
    assert(xlsx_ops::styles_format_number(st, 1, 12345.6, fbuf));
    assert(fbuf[..] == "$12,345.60");
    assert(xlsx_ops::styles_format_number(st, 2, 0.125, fbuf));
    assert(fbuf[..] == "12.50%");

    // 4. Recalculate workbook containing t="s" shared string cells referenced by VLOOKUP/SUMIFS/PMT!
    let evals = xlsx_ops::recalculate_book(book);
    assert(evals >= 3);
    let sheet1 = opc::read(book, "xl/worksheets/sheet1.xml");
    assert(find(sheet1, "<v>1125</v>") >= 0);
    assert(find(sheet1, "-1027.29") >= 0);
}

fn test_docx_lossless_writeback_preserves_untouched_parts_and_tracked_changes() {
    var raw: u8[>..] = [];
    assert(os::read_file("tests/fixtures/docx/ent_lossless_01.docx", raw) && raw.len > 100);
    var book = opc::Book { .. };
    assert(opc::open(raw[..], book));

    // Capture cryptographic SHA-256 snapshot of all OPC parts before editing
    var before = ooxml::LosslessSnapshot { .. };
    let nparts = ooxml::lossless_snapshot_book(book, before);
    assert(nparts >= 7);

    // Edit paragraph 2 text while preserving <w:pPr>, <w:rPr>, <w:ins>, and all other OPC parts
    assert(ooxml::lossless_replace_paragraph_preserve_parts(book, 2, "Updated clause body with zero loss."));

    // Verify ALL untouched parts (styles.xml, comments.xml, header1.xml, media/logo.png, etc.) are byte-identical!
    let untouched_ok, verified_cnt = ooxml::lossless_verify_untouched_parts(before, book, "word/document.xml");
    assert(untouched_ok);
    assert(verified_cnt == nparts - 1);

    // Verify paragraph 2 kept its <w:pPr>, <w:rPr>, AND <w:ins> tracked-change wrapper!
    let dxml = opc::read(book, "word/document.xml");
    assert(find(dxml, "Updated clause body with zero loss.") >= 0);
    assert(find(dxml, "<w:jc w:val=\"left\"/>") >= 0);
    assert(find(dxml, "<w:color w:val=\"1F2937\"/>") >= 0);
    assert(find(dxml, "<w:ins w:id=\"1\"") >= 0);
    assert(find(dxml, "Enterprise Contract 1") >= 0);
}

fn test_pdf_pure_k_flate_decode_and_vector_content_stream() {
    // 1. Open genuine Python zlib (level 9 dynamic Huffman) /FlateDecode vector PDF!
    var raw: u8[>..] = [];
    assert(os::read_file("tests/fixtures/pdf/ent_flate_vec_01.pdf", raw) && raw.len > 100);
    var doc = pdf::PdfDocument { .. };
    assert(pdf::open_bytes(raw[..], doc));
    assert(doc.valid);
    assert(doc.flate_streams_decoded == 1);
    assert(doc.pages.len == 1);

    // 2. Verify extracted text across literal Tj, array TJ, and hex string <...> Tj!
    let p0 = doc.pages[0];
    let txt = doc.text_pool[p0.text_off..p0.text_off + p0.text_len];
    assert(find(txt, "Enterprise FlateDecode Report 1") >= 0);
    assert(find(txt, "Verified Vector Content") >= 0);
    assert(find(txt, "KOfficeGA-1") >= 0);

    // 3. Verify vector draw commands (fill rect, stroke rect, line, positioned text runs)
    var n_fill = 0; var n_stroke = 0; var n_line = 0; var n_text = 0;
    for cmd in doc.draw_cmds {
        if cmd.kind == pdf::DRAW_FILL_RECT { n_fill++; }
        else if cmd.kind == pdf::DRAW_STROKE_RECT { n_stroke++; }
        else if cmd.kind == pdf::DRAW_LINE { n_line++; }
        else if cmd.kind == pdf::DRAW_TEXT { n_text++; }
    }
    assert(n_fill == 1);
    assert(n_stroke == 1);
    assert(n_line == 1);
    assert(n_text == 3);

    // 4. Verify FlateDecode rejects zip-bomb cap violations and corrupt checksums fail-closed!
    // Valid zlib stream for "Hello" (78 9c f3 48 cd c9 c9 07 00 05 8c 01 f5)
    let z_hello: u8[13] = [0x78, 0x9c, 0xf3, 0x48, 0xcd, 0xc9, 0xc9, 0x07, 0x00, 0x05, 0x8c, 0x01, 0xf5];
    var out: u8[>..] = [];
    assert(pdf::inflate_zlib(z_hello[..], 1024, out));
    assert(out[..] == "Hello");
    // Cap smaller than decompressed size (4 < 5) must fail closed!
    assert(!pdf::inflate_zlib(z_hello[..], 4, out));
    // Corrupt Adler-32 byte must fail closed!
    let z_bad: u8[13] = [0x78, 0x9c, 0xf3, 0x48, 0xcd, 0xc9, 0xc9, 0x07, 0x00, 0x05, 0x8c, 0x01, 0xf4];
    assert(!pdf::inflate_zlib(z_bad[..], 1024, out));
}
