import std;
import os;
import koffice_opc;
import koffice_xlsx;
import koffice_docx;
import koffice_pdf;
import koffice_raster;
import koffice_surface;
import kgpui;

fn test_ga_sst_empty_and_whitespace_preserve_roundtrip() {
    var book = opc::Book { .. };
    var blank: u8[>..] = [];
    assert(markup::create_blank_xlsx(blank));
    assert(opc::open(blank[..], book));
    var sst = xlsx_ops::SharedStringTable { .. };
    assert(xlsx_ops::sst_intern(sst, "  padded  ") == 0);
    assert(xlsx_ops::sst_intern(sst, "A < B & C > D") == 1);
    assert(xlsx_ops::sst_write_to_book(book, sst));
    let xml = opc::read(book, "xl/sharedStrings.xml");
    assert(find(xml, "xml:space=\"preserve\"") >= 0);
    var sst2 = xlsx_ops::SharedStringTable { .. };
    assert(xlsx_ops::sst_parse(book, sst2) == 2);
    let s0, ok0 = xlsx_ops::sst_get(sst2, 0);
    let s1, ok1 = xlsx_ops::sst_get(sst2, 1);
    assert(ok0 && s0 == "  padded  ");
    assert(ok1 && s1 == "A < B & C > D");
}

fn test_ga_sst_negative_and_oob_index_rejected() {
    var sst = xlsx_ops::SharedStringTable { .. };
    let _ = xlsx_ops::sst_intern(sst, "only");
    let _, bad1 = xlsx_ops::sst_get(sst, -1);
    let _, bad2 = xlsx_ops::sst_get(sst, 1);
    assert(!bad1 && !bad2);
}

fn test_ga_styles_negative_currency_and_percent_variants() {
    var book = opc::Book { .. };
    var blank: u8[>..] = [];
    assert(markup::create_blank_xlsx(blank));
    assert(opc::open(blank[..], book));
    let styles = "<?xml version=\"1.0\"?><styleSheet><numFmts count=\"1\"><numFmt numFmtId=\"170\" formatCode=\"0.0%\"/></numFmts><cellXfs count=\"4\"><xf numFmtId=\"44\"/><xf numFmtId=\"9\"/><xf numFmtId=\"170\"/><xf numFmtId=\"2\"/></cellXfs></styleSheet>";
    assert(opc::set_part(book, "xl/styles.xml", styles));
    var st = xlsx_ops::WorkbookStyles { .. };
    assert(xlsx_ops::styles_parse(book, st) == 4);
    var out: u8[>..] = [];
    assert(xlsx_ops::styles_format_number(st, 0, -1234.5, out) && out[..] == "-$1,234.50");
    assert(xlsx_ops::styles_format_number(st, 1, 0.25, out) && out[..] == "25%");
    assert(xlsx_ops::styles_format_number(st, 2, 0.123, out) && out[..] == "12.3%");
    assert(xlsx_ops::styles_format_number(st, 3, 7.5, out) && out[..] == "7.50");
    assert(!xlsx_ops::styles_format_number(st, 99, 1.0, out));
}

fn test_ga_docx_lossless_preserves_wdel_and_multiple_paragraphs() {
    var raw: u8[>..] = [];
    assert(os::read_file("tests/fixtures/docx/ent_lossless_02.docx", raw));
    var book = opc::Book { .. };
    assert(opc::open(raw[..], book));
    var snap = ooxml::LosslessSnapshot { .. };
    let n = ooxml::lossless_snapshot_book(book, snap);
    assert(ooxml::lossless_replace_paragraph_preserve_parts(book, 1, "Revised Heading 2"));
    let ok_u, cnt = ooxml::lossless_verify_untouched_parts(snap, book, "word/document.xml");
    assert(ok_u && cnt == n - 1);
    let dxml = opc::read(book, "word/document.xml");
    assert(find(dxml, "Revised Heading 2") >= 0);
    assert(find(dxml, "Heading1") >= 0);
    assert(find(dxml, "<w:b/>") >= 0);
}

fn test_ga_docx_lossless_detects_unauthorized_part_mutation() {
    var raw: u8[>..] = [];
    assert(os::read_file("tests/fixtures/docx/ent_lossless_03.docx", raw));
    var book = opc::Book { .. };
    assert(opc::open(raw[..], book));
    var snap = ooxml::LosslessSnapshot { .. };
    let _ = ooxml::lossless_snapshot_book(book, snap);
    assert(opc::set_part(book, "word/styles.xml", "<corrupted/>"));
    let ok_u, _ = ooxml::lossless_verify_untouched_parts(snap, book, "word/document.xml");
    assert(!ok_u);
}

fn test_ga_docx_lossless_invalid_para_index_fails_closed() {
    var raw: u8[>..] = [];
    assert(os::read_file("tests/fixtures/docx/ent_lossless_01.docx", raw));
    var book = opc::Book { .. };
    assert(opc::open(raw[..], book));
    assert(!ooxml::lossless_replace_paragraph_preserve_parts(book, 0, "nope"));
    assert(!ooxml::lossless_replace_paragraph_preserve_parts(book, 999, "nope"));
}

fn test_ga_flate_stored_block_btype0_decode() {
    // Valid RFC 1950 zlib stream with BTYPE=0 stored block for "ABC"
    // CMF=0x78, FLG=0x01, BFINAL=1 BTYPE=0 -> 0x01, LEN=3 (03 00), NLEN=0xFFFC (fc ff), "ABC", Adler32("ABC")=0x018d00c7
    let z: u8[14] = [0x78, 0x01, 0x01, 0x03, 0x00, 0xfc, 0xff, 0x41, 0x42, 0x43, 0x01, 0x8d, 0x00, 0xc7];
    var out: u8[>..] = [];
    assert(pdf::inflate_zlib(z[..], 1024, out));
    assert(out[..] == "ABC");
}

fn test_ga_flate_rejects_bad_header_and_truncated_stream() {
    var out: u8[>..] = [];
    let bad_hdr: u8[8] = [0x78, 0x02, 0x01, 0x00, 0x00, 0xff, 0xff, 0x00];
    assert(!pdf::inflate_zlib(bad_hdr[..], 1024, out));
    let short_buf: u8[3] = [0x78, 0x9c, 0x03];
    assert(!pdf::inflate_zlib(short_buf[..], 1024, out));
    let fdict_buf: u8[8] = [0x78, 0xbb, 0x01, 0x00, 0x00, 0xff, 0xff, 0x00];
    assert(!pdf::inflate_zlib(fdict_buf[..], 1024, out));
}

fn test_ga_flate_rejects_stored_block_nlen_mismatch() {
    let bad_nlen: u8[14] = [0x78, 0x01, 0x01, 0x03, 0x00, 0x00, 0x00, 0x41, 0x42, 0x43, 0x01, 0x8d, 0x00, 0xc7];
    var out: u8[>..] = [];
    assert(!pdf::inflate_zlib(bad_nlen[..], 1024, out));
}

fn test_ga_pdf_content_stream_ctm_q_stack_and_hex_odd_nibbles() {
    let stream = "q 2 0 0 2 10 20 cm 0 0 10 10 re f Q BT /F1 14 Tf 10 50 Td <4142> Tj T* (Line2) Tj ET";
    var tpool: u8[>..] = [];
    var cmds: pdf::PdfDrawCmd[>..] = [];
    var cpool: u8[>..] = [];
    let off, len = pdf::parse_content_stream(stream, 0, tpool, cmds, cpool);
    assert(tpool[off..off + len] == "AB Line2");
    assert(cmds.len == 3);
    // Transformed rect via 2x scale + (10,20) translate => x=10, y=20, w=20, h=20
    assert(cmds[0].kind == pdf::DRAW_FILL_RECT && cmds[0].x == 10.0 && cmds[0].y == 20.0 && cmds[0].w == 20.0 && cmds[0].h == 20.0);
    // After Q restores CTM to identity, text y advances by T* downward
    assert(cmds[1].kind == pdf::DRAW_TEXT && cmds[2].kind == pdf::DRAW_TEXT && cmds[2].y < cmds[1].y);
}

fn test_ga_pdf_surface_renders_flate_vector_pdf_with_real_ink() {
    var raw: u8[>..] = [];
    assert(os::read_file("tests/fixtures/pdf/ent_flate_vec_03.pdf", raw));
    var doc = pdf::PdfDocument { .. };
    assert(pdf::open_bytes(raw[..], doc));
    assert(doc.flate_streams_decoded == 1 && doc.draw_cmds.len >= 6);
    var c = raster::Canvas { .. };
    let spec = koffice_surface::PdfSurfaceSpec { width: 1280, height: 800, theme_mode: kgpui_theme::THEME_LIGHT, .. };
    assert(koffice_surface::render_pdf_surface(c, spec, doc));
    // Verify non-white vector blue banner & text ink rendered inside page canvas!
    var colored = 0;
    for y in 160..240 {
        for x in 420..800 {
            let p = raster::get_pixel(c, x, y);
            if p.r != 255 || p.g != 255 || p.b != 255 { colored++; }
        }
    }
    assert(colored > 1000);
}

fn test_ga_enterprise_corpus_flate_pdfs_1_to_8_all_decode() {
    for i in 1..9 {
        let path = str("tests/fixtures/pdf/ent_flate_vec_0", i, ".pdf");
        var raw: u8[>..] = [];
        assert(os::read_file(path[..], raw));
        var doc = pdf::PdfDocument { .. };
        assert(pdf::open_bytes(raw[..], doc) && doc.flate_streams_decoded == 1);
    }
}
