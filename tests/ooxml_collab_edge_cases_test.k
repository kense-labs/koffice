import std;
import koffice_opc;
import koffice_raster;
import koffice_docx;
import koffice_xlsx;
import koffice_collab;

fn test_ooxml_blank_docx_xlsx_pptx_part_integrity() {
    var d: u8[>..] = []; var x: u8[>..] = []; var p: u8[>..] = [];
    assert(markup::create_blank_docx(d) && markup::create_blank_xlsx(x) && markup::create_blank_pptx(p));
    var bd = opc::Book { .. }; var bx = opc::Book { .. }; var bp = opc::Book { .. };
    assert(opc::open(d[..], bd) && opc::detect_kind(bd) == opc::KIND_WORD);
    assert(opc::open(x[..], bx) && opc::detect_kind(bx) == opc::KIND_SPREADSHEET);
    assert(opc::open(p[..], bp) && opc::detect_kind(bp) == opc::KIND_PRESENTATION);
}

fn test_ooxml_docx_move_copy_swap_remove_invariance() {
    var raw: u8[>..] = [];
    assert(markup::create_blank_docx(raw));
    var b = opc::Book { .. };
    assert(opc::open(raw[..], b));
    var p1: u8[>..] = []; var n1: u8[>..] = [];
    assert(ooxml_edit::add_paragraph(b, "Alpha", p1, n1));
    assert(ooxml_edit::add_paragraph(b, "Beta", p1, n1));
    assert(ooxml_edit::add_paragraph(b, "Gamma", p1, n1));
    assert(ooxml_edit::swap_nodes(b, "/body/p[1]", "/body/p[3]"));
    assert(ooxml_rich::move_or_copy_docx_paragraph(b, 2, 0, true));
    var q: u8[>..] = [];
    var cnt: i64 = 0;
    assert(ooxml::query_json(b, "paragraph", 50, q, cnt));
    assert(cnt == 4);
    assert(ooxml_edit::remove_node(b, "/body/p[4]"));
    assert(ooxml::query_json(b, "paragraph", 50, q, cnt));
    assert(cnt == 3);
}

fn test_ooxml_docx_rich_table_hyperlink_comment_header() {
    var raw: u8[>..] = [];
    assert(markup::create_blank_docx(raw));
    var b = opc::Book { .. };
    assert(opc::open(raw[..], b));
    assert(ooxml_rich::add_docx_table(b, 3, 2));
    assert(ooxml_rich::add_docx_hyperlink(b, "https://koffice.dev", "KOffice"));
    assert(ooxml_rich::add_docx_comment(b, "Alice", "AL", "Looks great"));
    assert(ooxml_rich::add_docx_part(b, "header", "Confidential"));
    let doc_xml = opc::read(b, "word/document.xml");
    assert(find(doc_xml, "xmlns:r=") >= 0);
    assert(find(doc_xml, "<w:tbl>") >= 0);
    assert(find(doc_xml, "<w:hyperlink") >= 0);
    assert(opc::read(b, "word/comments.xml").len > 0);
    assert(opc::read(b, "word/header1.xml").len > 0);
}

fn test_ooxml_docx_template_merge_special_xml_chars() {
    var raw: u8[>..] = [];
    assert(markup::create_blank_docx(raw));
    var b = opc::Book { .. };
    assert(opc::open(raw[..], b));
    var p: u8[>..] = []; var n: u8[>..] = [];
    assert(ooxml_edit::add_paragraph(b, "Client: {{name}}", p, n));
    var replaced: i64 = 0;
    assert(ooxml_edit::merge_template_json(b, "{\"name\":\"R&D <Team>\"}", replaced));
    assert(replaced == 1);
    let doc_xml = opc::read(b, "word/document.xml");
    assert(find(doc_xml, "R&amp;D &lt;Team&gt;") >= 0);
}

fn test_ooxml_xlsx_sort_numeric_asc_and_desc() {
    var raw: u8[>..] = [];
    assert(markup::create_blank_xlsx(raw));
    var b = opc::Book { .. };
    assert(opc::open(raw[..], b));
    var n: u8[>..] = [];
    assert(ooxml_edit::set_value(b, "/Sheet1/A1", "100", true, n));
    assert(ooxml_edit::set_value(b, "/Sheet1/A2", "9", true, n));
    assert(ooxml_edit::set_value(b, "/Sheet1/A3", "42", true, n));
    assert(xlsx_ops::sort_sheet_rows(b, "/Sheet1", 0, true, false));
    assert(ooxml::get_node_json(b, "/Sheet1/A1", 1, n));
    assert(find(n[..], "\"9\"") >= 0 || find(n[..], ":9") >= 0);
    assert(xlsx_ops::sort_sheet_rows(b, "/Sheet1", 0, false, false));
    assert(ooxml::get_node_json(b, "/Sheet1/A1", 1, n));
    assert(find(n[..], "100") >= 0);
}

fn test_ooxml_xlsx_named_range_autofilter_merge_and_move_sheet() {
    var raw: u8[>..] = [];
    assert(markup::create_blank_xlsx(raw));
    var b = opc::Book { .. };
    assert(opc::open(raw[..], b));
    assert(xlsx_ops::add_named_range(b, "SalesRange", "Sheet1!$A$1:$B$5"));
    assert(xlsx_ops::add_auto_filter(b, "/Sheet1", "A1:B5"));
    assert(xlsx_ops::add_merge_cells(b, "/Sheet1", "A1:B1"));
    assert(xlsx_ops::copy_sheet(b, "/Sheet1", "Sheet2"));
    assert(xlsx_ops::move_sheet(b, "/Sheet2", 1));
    let wb = opc::read(b, "xl/workbook.xml");
    assert(find(wb, "SalesRange") >= 0);
    let s1 = opc::read(b, "xl/worksheets/sheet1.xml");
    assert(find(s1, "autoFilter") >= 0 && find(s1, "mergeCell") >= 0);
}

fn test_ooxml_wcag_issues_scanner_alt_text_and_formula_error() {
    var raw: u8[>..] = [];
    assert(markup::create_blank_docx(raw));
    var b = opc::Book { .. };
    assert(opc::open(raw[..], b));
    var c = raster::Canvas { .. };
    assert(raster::init(c, 16, 16, raster::rgb(24, 90, 189)));
    var png: u8[>..] = [];
    assert(raster::encode_png(c, png));
    assert(ooxml_rich::add_docx_picture(b, png[..], "", 16, 16));
    var ij: u8[>..] = [];
    let cnt = ooxml_issues::scan_issues_json(b, "missing-alt-text", 50, ij);
    assert(cnt >= 1 && find(ij[..], "missing-alt-text") >= 0);
}

fn test_yjs_sync_step1_step2_update_and_awareness_framing() {
    var sv = yjs::StateVector { .. };
    yjs::sv_set(sv, 7, 12);
    var m1: u8[>..] = [];
    yjs::encode_sync_step1(sv, m1);
    let mt1, st1, off1, len1, ok1 = yjs::decode_sync_message(m1[..]);
    assert(ok1 && mt1 == yjs::MSG_SYNC && st1 == yjs::SYNC_STEP1 && len1 > 0);
    var sv2 = yjs::StateVector { .. };
    assert(yjs::sv_decode(m1[off1..off1 + len1], sv2));
    assert(yjs::sv_get(sv2, 7) == 12);

    var aw: u8[>..] = [];
    yjs::encode_awareness(7, 1, "{\"user\":\"Roy\"}", aw);
    let mta, _, _, lena, oka = yjs::decode_sync_message(aw[..]);
    assert(oka && mta == yjs::MSG_AWARENESS && lena > 10);
}

fn test_yjs_out_of_order_delete_before_insert_tombstone() {
    var d = ycrdt::YDoc { .. };
    ycrdt::ydoc_init(d, 5);
    // Delete arrives BEFORE the item (client=9, clock=0, len=5) is ever integrated!
    ycrdt::apply_delete_span(d, 9, 0, 5);
    var src = ycrdt::YDoc { .. };
    ycrdt::ydoc_init(src, 9);
    ycrdt::ydoc_text_insert(src, "doc", "Ghost");
    var esv = yjs::StateVector { .. };
    var upd: u8[>..] = [];
    ycrdt::ydoc_encode_update_v1(src, esv, upd);
    assert(ycrdt::ydoc_apply_update_v1(d, upd[..]));
    var txt: u8[>..] = [];
    ycrdt::ydoc_read_text(d, "doc", txt);
    assert(txt.len == 0);
}

fn test_yjs_head_middle_tail_multi_split_deletions() {
    var d = ycrdt::YDoc { .. };
    ycrdt::ydoc_init(d, 3);
    ycrdt::ydoc_text_insert(d, "t", "0123456789");
    // Delete head "01", middle "45", tail "89" -> "2367"
    ycrdt::apply_delete_span(d, 3, 0, 2);
    ycrdt::apply_delete_span(d, 3, 4, 2);
    ycrdt::apply_delete_span(d, 3, 8, 2);
    var txt: u8[>..] = [];
    ycrdt::ydoc_read_text(d, "t", txt);
    assert(txt[..] == "2367");
}

fn test_yjs_canonical_5_format_bootstrap_metadata() {
    let kinds: const u8[:][5] = ["document", "markdown", "spreadsheet", "presentation", "pdf"];
    for k in kinds {
        var d = ycrdt::YDoc { .. };
        ycrdt::ydoc_init(d, 10);
        ycrdt::bootstrap_canonical(d, "aster.office", "art-5", k, "");
        assert(ycrdt::ydoc_is_bootstrapped(d, "aster.office"));
        var out_k: u8[>..] = [];
        assert(ycrdt::ydoc_read_map_str(d, "aster.office.metadata", "kind", out_k));
        assert(out_k[..] == k);
    }
}

fn test_collab_replica_permission_matrix_and_drift_guard() {
    var r = collab::ReplicaStore { .. };
    assert(collab::create_replica(r, "a1", "markdown", "u1", "op-0", "edit", 10, ""));
    let md_mut = "{\"type\":\"markdown-replace\",\"expectedMarkdown\":\"\",\"markdown\":\"Hello\"}";
    // View mode rejected
    let ok_v, _, err_v = collab::apply_typed_mutation(r, md_mut, "u1", "op-v", "view", "");
    assert(!ok_v && err_v == "office.collaboration.permission_denied");
    // Drift guard rejected on wrong state vector
    let ok_d, _, err_d = collab::apply_typed_mutation(r, md_mut, "u1", "op-d", "edit", "WRONG==");
    assert(!ok_d && err_d == "office.collaboration.state_vector_drift");
    // Edit mode succeeds & replay is idempotent
    let ok_e, rep1, _ = collab::apply_typed_mutation(r, md_mut, "u1", "op-1", "edit", r.sv_b64[..]);
    assert(ok_e && !rep1 && r.content[..] == "Hello");
    let ok_r, rep2, _ = collab::apply_typed_mutation(r, md_mut, "u1", "op-1", "edit", "ANY");
    assert(ok_r && rep2);
}

fn test_collab_replica_proposal_lifecycle_and_single_decision() {
    var r = collab::ReplicaStore { .. };
    assert(collab::create_replica(r, "a2", "document", "u1", "op-0", "edit", 11, ""));
    let prop = "{\"type\":\"document-suggestion-create\",\"id\":\"p1\",\"text\":\"Fix typo\"}";
    let ok1, _, _ = collab::apply_typed_mutation(r, prop, "agent", "op-1", "suggest", "");
    assert(ok1 && r.proposals.len == 1 && r.proposals[0].status == 0);
    let dec = "{\"type\":\"document-suggestion-decide\",\"id\":\"p1\",\"decision\":\"accept\"}";
    let ok2, _, _ = collab::apply_typed_mutation(r, dec, "human", "op-2", "edit", "");
    assert(ok2 && r.proposals[0].status == 1);
    // Double decision blocked!
    let ok3, _, err3 = collab::apply_typed_mutation(r, dec, "human", "op-3", "edit", "");
    assert(!ok3 && err3 == "office.collaboration.already_decided");
}

fn test_collab_replica_save_and_reload_disk_roundtrip() {
    let p = "/tmp/koffice_p7_replica_rt.json";
    var r1 = collab::ReplicaStore { .. };
    assert(collab::create_replica(r1, "rt-1", "markdown", "roy", "op-0", "edit", 55, ""));
    let ok_m, _, _ = collab::apply_typed_mutation(r1, "{\"type\":\"markdown-replace\",\"expectedMarkdown\":\"\",\"markdown\":\"Persisted\"}", "roy", "op-1", "edit", "");
    assert(ok_m && collab::save_store(r1, p));
    var r2 = collab::ReplicaStore { .. };
    assert(collab::load_store(p, r2));
    assert(r2.artifact_id[..] == "rt-1" && r2.content[..] == "Persisted" && r2.sv_b64[..] == r1.sv_b64[..]);
}
