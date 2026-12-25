import std;
import koffice_policy;
import koffice_grapheme;
import koffice_raster;
import koffice_opc;
import koffice_xml;
import koffice_formula;
import koffice_layout;
import koffice_geometry;
import koffice_docx;
import koffice_xlsx;
import koffice_markdown;
import koffice_pdf;
import koffice_collab;

fn prng_next(state: i64&) -> i64 {
    var x = state;
    if x == 0 { x = 88172645463325252; }
    x = x ^ (x << 13);
    x = x ^ ((x >> 7) & 0x00FFFFFFFFFFFFFF);
    x = x ^ (x << 17);
    state = x;
    return if x < 0 { -x } else { x };
}

fn test_fuzz_opc_corrupt_and_truncated_archives() {
    var seed: i64 = 1234567;
    var valid_zip: u8[>..] = [];
    assert(markup::create_blank_docx(valid_zip));
    // 1. Truncations at 20 different points must always fail closed
    for k in 20 {
        let cut = (valid_zip.len * (k + 1)) / 25;
        var b = opc::Book { .. };
        assert(!opc::open(valid_zip[..cut], b));
    }
    // 2. Random garbage buffers must never crash and always fail closed
    for _ in 30 {
        var junk: u8[>..] = [];
        let n = (prng_next(seed) % 96) + 4;
        for _ in n { junk.push((prng_next(seed) & 255) as! u8); }
        var b = opc::Book { .. };
        assert(!opc::open(junk[..], b));
    }
}

fn test_fuzz_xml_malformed_and_xxe_payloads() {
    let bad: const u8[:][8] = [
        "<!DOCTYPE foo [<!ENTITY xxe SYSTEM \"file:///etc/passwd\">]><r>&xxe;</r>",
        "<!DOCTYPE html><a/>",
        "<root><unclosed></root>",
        "<a attr=\"unterminated/>",
        "<>empty</>",
        "<a b=\"1\"><c></a>",
        "",
        "plain text without root",
    ];
    for p in bad {
        assert(!xml_dom::validate(p));
    }
}

fn test_fuzz_formula_random_expressions_and_errors() {
    var wb = formula::Workbook { .. };
    let s0 = formula::add_sheet(wb, "S1");
    formula::set_cell_value(wb, s0, 0, 0, formula::val_num(10.0));
    formula::set_cell_value(wb, s0, 0, 1, formula::val_num(0.0));
    let exprs: const u8[:][12] = [
        "=1/0",
        "=A1/B1",
        "=SQRT(-9)",
        "=MOD(5,0)",
        "=UNKNOWNFUNC(1,2)",
        "=(((1+2",
        "=1+*2",
        "=SUM(",
        "=NA()",
        "=IFERROR(1/0, 42)",
        "=VLOOKUP(999, A1:B1, 2, FALSE)",
        "=MID(\"abc\", -1, 2)",
    ];
    for i in 12 {
        formula::set_cell_formula(wb, s0, i + 1, 0, exprs[i]);
    }
    let _ = formula::recalculate_all(wb);
    // IFERROR(1/0, 42) must recover to 42; 1/0 must produce error
    let v0 = formula::eval_coord(wb, s0, 1, 0, 0);
    assert(v0.kind == formula::VAL_ERROR);
    let v9 = formula::eval_coord(wb, s0, 10, 0, 0);
    assert(v9.kind == formula::VAL_NUMBER && v9.num == 42.0);
}

fn test_fuzz_yjs_v1_corrupt_binary_packets() {
    var seed: i64 = 987654321;
    for _ in 60 {
        var pkt: u8[>..] = [];
        let n = (prng_next(seed) % 48) + 1;
        for _ in n { pkt.push((prng_next(seed) & 255) as! u8); }
        var d = ycrdt::YDoc { .. };
        ycrdt::ydoc_init(d, 1);
        // Must never panic on arbitrary corrupt bytes
        let _ = ycrdt::ydoc_apply_update_v1(d, pkt[..]);
    }
    var empty_doc = ycrdt::YDoc { .. };
    ycrdt::ydoc_init(empty_doc, 1);
    assert(!ycrdt::ydoc_apply_update_v1(empty_doc, ""));
}

fn test_fuzz_yjs_v1_random_peer_commutativity() {
    var base = ycrdt::YDoc { .. };
    ycrdt::ydoc_init(base, 1);
    ycrdt::bootstrap_canonical(base, "aster.office", "fuzz-1", "markdown", "Base");
    var esv = yjs::StateVector { .. };
    var u0: u8[>..] = [];
    ycrdt::ydoc_encode_update_v1(base, esv, u0);

    var d1 = ycrdt::YDoc { .. }; ycrdt::ydoc_init(d1, 11);
    assert(ycrdt::ydoc_apply_update_v1(d1, u0[..]));
    var sv0 = yjs::StateVector { .. }; ycrdt::ydoc_state_vector(d1, sv0);
    ycrdt::ydoc_text_insert(d1, "aster.office.markdown.source", "-X");
    var u1: u8[>..] = []; ycrdt::ydoc_encode_update_v1(d1, sv0, u1);

    var d2 = ycrdt::YDoc { .. }; ycrdt::ydoc_init(d2, 22);
    assert(ycrdt::ydoc_apply_update_v1(d2, u0[..]));
    ycrdt::ydoc_text_insert(d2, "aster.office.markdown.source", "-Y");
    var u2: u8[>..] = []; ycrdt::ydoc_encode_update_v1(d2, sv0, u2);

    // Apply in both orders + duplicate replays
    assert(ycrdt::ydoc_apply_update_v1(d1, u2[..]));
    assert(ycrdt::ydoc_apply_update_v1(d1, u2[..]));
    assert(ycrdt::ydoc_apply_update_v1(d2, u1[..]));
    assert(ycrdt::ydoc_apply_update_v1(d2, u1[..]));

    var t1: u8[>..] = []; ycrdt::ydoc_read_text(d1, "aster.office.markdown.source", t1);
    var t2: u8[>..] = []; ycrdt::ydoc_read_text(d2, "aster.office.markdown.source", t2);
    assert(t1[..] == t2[..] && t1[..] == "Base-X-Y");
}

fn test_fuzz_markdown_utf8_and_unsafe_urls() {
    // NUL byte & broken UTF-8 rejected
    let nul_buf: u8[4] = ['a', 0, 'b', 'c'];
    let ok_n, _ = markdown::validate_markdown_bytes(nul_buf[..]);
    assert(!ok_n);
    let bad_utf8: u8[3] = [0xE4, 0xB8, 0x20];
    let ok_u, _ = markdown::validate_markdown_bytes(bad_utf8[..]);
    assert(!ok_u);

    // Dangerous URI schemes (mixed case / whitespace) always rejected
    let bad_urls: const u8[:][6] = [
        "javascript:alert(1)",
        "  JaVaScRiPt:void(0)",
        "data:text/html,<script>",
        "vbscript:msgbox(1)",
        "   ",
        "DATA:image/svg+xml,evil",
    ];
    for u in bad_urls { assert(!markdown::validate_url(u)); }
    assert(markdown::validate_url("https://koffice.dev/docs"));
    assert(markdown::validate_url("#section-1"));
    assert(markdown::validate_url("./img/logo.png"));
}

fn test_fuzz_pdf_corrupt_and_truncated_streams() {
    var seed: i64 = 5551234;
    for _ in 40 {
        var raw: u8[>..] = [];
        let n = (prng_next(seed) % 120) + 1;
        for _ in n { raw.push((prng_next(seed) & 255) as! u8); }
        var p = pdf::PdfDocument { .. };
        assert(!pdf::open_bytes(raw[..], p));
    }
    var p2 = pdf::PdfDocument { .. };
    assert(!pdf::open_bytes("%PDF-1.4\n1 0 obj << /Type /Catalog >> endobj\n", p2));
}

fn test_fuzz_grapheme_utf16_roundtrip_property() {
    let sample = "A中🚀éZ界🎉!";
    let u16_total = grapheme::utf16_len(sample);
    // A(1) + 中(1) + 🚀(2) + é(1) + Z(1) + 界(1) + 🎉(2) + !(1) = 10
    assert(u16_total == 10);
    let b0 = grapheme::utf16_to_byte_offset(sample, 0);
    let b1 = grapheme::utf16_to_byte_offset(sample, 1);
    let b2 = grapheme::utf16_to_byte_offset(sample, 2);
    let b4 = grapheme::utf16_to_byte_offset(sample, 4);
    let b10 = grapheme::utf16_to_byte_offset(sample, 10);
    assert(b0 == 0 && b1 == 1 && b2 == 4 && b4 == 8 && b10 == sample.len);
}

fn test_fuzz_raster_clipped_drawing_bounds() {
    var c = raster::Canvas { .. };
    assert(raster::init(c, 64, 48, raster::rgb(255, 255, 255)));
    // Out-of-bounds negative & overflow rectangles/lines/text must clip cleanly
    raster::fill_rect(c, -20, -10, 40, 30, raster::rgb(0, 0, 0));
    raster::fill_rect(c, 50, 40, 100, 100, raster::rgb(20, 40, 60));
    raster::draw_line(c, -15, -15, 90, 90, raster::rgb(255, 0, 0));
    raster::draw_text_clipped(c, -8, 10, "Clipped测试Text", 14, raster::rgb(0, 0, 0), 0, 0, 64, 48);
    assert(raster::count_non_bg_pixels(c, 0, 0, 64, 48, raster::rgb(255, 255, 255)) > 100);
}

fn test_fuzz_base64_and_varuint_roundtrip_property() {
    var seed: i64 = 31415926;
    for _ in 50 {
        var raw: u8[>..] = [];
        let n = (prng_next(seed) % 33) + 1;
        for _ in n { raw.push((prng_next(seed) & 255) as! u8); }
        var enc: u8[>..] = [];
        var dec: u8[>..] = [];
        yjs::b64_encode(raw[..], enc);
        assert(yjs::b64_decode(enc[..], dec));
        assert(dec[..] == raw[..]);
    }
    let vals: i64[8] = [0, 1, 127, 128, 16383, 16384, 1048575, 9876543210];
    for v in vals {
        var buf: u8[>..] = [];
        yjs::write_var_uint(buf, v);
        var pos = 0;
        let out, ok = yjs::read_var_uint(buf[..], pos);
        assert(ok && out == v && pos == buf.len);
    }
}

fn test_fuzz_wcag_luminance_monotonicity_property() {
    // Pure black vs pure white = 21.00:1 (2100)
    let bw, ok1 = ooxml_issues::wcag_contrast_x100("000000", "FFFFFF");
    assert(ok1 && bw >= 2090 && bw <= 2110);
    // Identical colors = 1.00:1 (100)
    let eq, ok2 = ooxml_issues::wcag_contrast_x100("787878", "787878");
    assert(ok2 && eq == 100);
    // Symmetry property: contrast(A, B) == contrast(B, A)
    let c1, ok3 = ooxml_issues::wcag_contrast_x100("185ABD", "F0F4FA");
    let c2, ok4 = ooxml_issues::wcag_contrast_x100("F0F4FA", "185ABD");
    assert(ok3 && ok4 && c1 == c2 && c1 > 450);
}

fn test_fuzz_geometry_snap_symmetry_property() {
    var elems: geom::ElementBox[>..] = [];
    elems.push(geom::ElementBox { id: 1, x: 39.2, y: 19.5, w: 20.0, h: 10.0 });
    elems.push(geom::ElementBox { id: 2, x: 10.0, y: 20.0, w: 15.0, h: 10.0 });
    var snapped = geom::ElementBox { .. };
    var guides: geom::SnapGuide[>..] = [];
    assert(geom::snap_move(elems[..], 1, 1.5, 1.5, snapped, guides));
    assert(snapped.x == 40.0 && snapped.y == 20.0 && guides.len >= 2);
}

fn test_fuzz_layout_pagination_never_drops_blocks() {
    var seed: i64 = 77777;
    var blocks: layout::Block[>..] = [];
    for i in 25 {
        let h: f64 = 20.0 + ((prng_next(seed) % 120) as f64);
        blocks.push(layout::Block { id: i, height: h, keep_with_next: (i % 7 == 0), .. });
    }
    let pm = layout::PageMetrics { width: 794.0, height: 1123.0, margin_top: 72.0, margin_bottom: 72.0, .. };
    var res = layout::LayoutResult { .. };
    assert(layout::paginate(pm, blocks[..], 0, 1, res));
    assert(res.placements.len == 25);
    assert(res.pages.len >= 1);
}

fn test_fuzz_formula_dag_incremental_matches_full_recalc() {
    var wb = formula::Workbook { .. };
    let s0 = formula::add_sheet(wb, "D");
    formula::set_cell_value(wb, s0, 0, 0, formula::val_num(5.0));
    formula::set_cell_formula(wb, s0, 1, 0, "=A1*2");
    formula::set_cell_formula(wb, s0, 2, 0, "=A2+10");
    formula::set_cell_formula(wb, s0, 3, 0, "=A3*3");
    formula::set_cell_value(wb, s0, 0, 1, formula::val_num(99.0));
    formula::set_cell_formula(wb, s0, 1, 1, "=B1+1");
    let _ = formula::recalculate_all(wb);

    var dag = formula::DependencyGraph { .. };
    assert(formula::rebuild_dag(wb, dag));
    formula::set_cell_value(wb, s0, 0, 0, formula::val_num(10.0));
    let dirty_cnt = formula::recalculate_incremental(wb, dag, s0, 0, 0);
    assert(dirty_cnt == 3);
    let v_inc = formula::eval_coord(wb, s0, 3, 0, 0);
    assert(v_inc.kind == formula::VAL_NUMBER && v_inc.num == 90.0);
    // Independent branch B2 untouched at 100
    let v_b2 = formula::eval_coord(wb, s0, 1, 1, 0);
    assert(v_b2.kind == formula::VAL_NUMBER && v_b2.num == 100.0);
}

fn test_fuzz_spill_obstruction_never_overwrites_user_cell() {
    var wb = formula::Workbook { .. };
    let s0 = formula::add_sheet(wb, "Spill");
    formula::set_cell_value(wb, s0, 1, 0, formula::val_text("USER_KEEP"));
    formula::set_cell_formula(wb, s0, 0, 0, "=SEQUENCE(3,1,10,5)");
    let _ = formula::recalculate_with_spill(wb);
    let root_v = formula::eval_coord(wb, s0, 0, 0, 0);
    assert(root_v.kind == formula::VAL_ERROR && root_v.text[..] == "#SPILL!");
    let user_v = formula::eval_coord(wb, s0, 1, 0, 0);
    assert(user_v.kind == formula::VAL_TEXT && user_v.text[..] == "USER_KEEP");
}

fn test_fuzz_xlsx_number_formatter_and_dates() {
    var buf: u8[>..] = [];
    xlsx::format_number(0.25, "0%", xlsx::DATE_1900, buf);
    assert(buf[..] == "25%");
    xlsx::format_number(1234.5, "$#,##0.00", xlsx::DATE_1900, buf);
    assert(find(buf[..], "$") == 0 && find(buf[..], "1234") >= 0);
    let ser = xlsx::ymd_to_serial(2026, 1, 1, xlsx::DATE_1900);
    let y, m, d = xlsx::serial_to_ymd(ser, xlsx::DATE_1900);
    assert(y == 2026 && m == 1 && d == 1);
}

fn test_fuzz_xml_span_replace_preserves_siblings() {
    let xml_doc = "<w:document><w:body><w:p><w:r><w:t>One</w:t></w:r></w:p><w:p><w:r><w:t>Two</w:t></w:r></w:p><w:p><w:r><w:t>Three</w:t></w:r></w:p></w:body></w:document>";
    var spans: xml_dom::Span[>..] = [];
    assert(xml_dom::find_spans_at_depth(xml_doc, "p", 3, spans));
    assert(spans.len == 3);
    var out: u8[>..] = [];
    xml_dom::replace_span(xml_doc, spans[1], "<w:p><w:r><w:t>REPLACED</w:t></w:r></w:p>", out);
    assert(find(out[..], "<w:t>One</w:t>") >= 0);
    assert(find(out[..], "<w:t>REPLACED</w:t>") >= 0);
    assert(find(out[..], "<w:t>Three</w:t>") >= 0);
}

fn test_fuzz_policy_exhaust_boundary_values() {
    assert(policy::pdf_evidence_bbox_valid(0, 0, 1000, 1000));
    assert(!policy::pdf_evidence_bbox_valid(1, 0, 1000, 1000));
    assert(!policy::pdf_evidence_bbox_valid(0, 0, 0, 100));
    assert(policy::glyph_metrics_valid(16, 0));
    assert(policy::glyph_metrics_valid(16384, 65535));
    assert(!policy::glyph_metrics_valid(16385, 0));
    assert(policy::xml_depth_bounded(0) && policy::xml_depth_bounded(128) && !policy::xml_depth_bounded(129));
    assert(policy::template_var_count_ok(0) && policy::template_var_count_ok(4096) && !policy::template_var_count_ok(4097));
    assert(policy::yjs_client_id_valid(1) && policy::yjs_client_id_valid(9007199254740991) && !policy::yjs_client_id_valid(-1));
    assert(policy::color_channel_byte_ok(0) && policy::color_channel_byte_ok(255) && !policy::color_channel_byte_ok(-1));
}
