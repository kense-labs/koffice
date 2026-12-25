import std;
import net.ws;
import koffice_collab;

fn test_ga_collab_3_peer_concurrent_convergence_all_formats() {
    var a = ycrdt::YDoc { .. }; var b = ycrdt::YDoc { .. }; var c = ycrdt::YDoc { .. };
    ycrdt::ydoc_init(a, 11); ycrdt::ydoc_init(b, 22); ycrdt::ydoc_init(c, 33);
    ycrdt::bootstrap_canonical(a, "aster.office", "tri-1", "markdown", "Base");
    var empty = yjs::StateVector { .. };
    var u0: u8[>..] = [];
    ycrdt::ydoc_encode_update_v1(a, empty, u0);
    assert(ycrdt::ydoc_apply_update_v1(b, u0[..]));
    assert(ycrdt::ydoc_apply_update_v1(c, u0[..]));

    assert(ycrdt::doc_xml_set_block(a, "aster.office", "h1", "h1", "Alpha"));
    assert(ycrdt::sheet_cell_set(b, "aster.office", "S1", "A1", "999"));
    assert(ycrdt::slide_element_set(c, "aster.office", "s1", "e1", "Chart"));
    assert(ycrdt::pdf_collab_set_annotation(a, "aster.office", "an1", "note"));
    assert(ycrdt::md_collab_splice(b, "aster.office", 4, 0, "-B"));
    assert(ycrdt::md_collab_splice(c, "aster.office", 4, 0, "-C"));

    var ua: u8[>..] = []; var ub: u8[>..] = []; var uc: u8[>..] = [];
    ycrdt::ydoc_encode_update_v1(a, empty, ua);
    ycrdt::ydoc_encode_update_v1(b, empty, ub);
    ycrdt::ydoc_encode_update_v1(c, empty, uc);

    // Apply in 3 distinct permutation orders!
    assert(ycrdt::ydoc_apply_update_v1(a, ub[..]) && ycrdt::ydoc_apply_update_v1(a, uc[..]));
    assert(ycrdt::ydoc_apply_update_v1(b, uc[..]) && ycrdt::ydoc_apply_update_v1(b, ua[..]));
    assert(ycrdt::ydoc_apply_update_v1(c, ua[..]) && ycrdt::ydoc_apply_update_v1(c, ub[..]));

    var ma: u8[>..] = []; var mb: u8[>..] = []; var mc: u8[>..] = [];
    ycrdt::md_collab_read(a, "aster.office", ma);
    ycrdt::md_collab_read(b, "aster.office", mb);
    ycrdt::md_collab_read(c, "aster.office", mc);
    assert(ma[..] == mb[..] && mb[..] == mc[..]);
}

fn test_ga_collab_idempotent_duplicate_update_application() {
    var d = ycrdt::YDoc { .. };
    ycrdt::ydoc_init(d, 55);
    assert(ycrdt::sheet_cell_set(d, "aster.office", "S1", "D4", "42"));
    var empty = yjs::StateVector { .. };
    var upd: u8[>..] = [];
    ycrdt::ydoc_encode_update_v1(d, empty, upd);
    let n_before = d.items.len;
    assert(ycrdt::ydoc_apply_update_v1(d, upd[..]));
    assert(ycrdt::ydoc_apply_update_v1(d, upd[..]));
    assert(d.items.len == n_before);
}

fn test_ga_collab_heavy_compaction_preserves_latest_values() {
    var d = ycrdt::YDoc { .. };
    ycrdt::ydoc_init(d, 88);
    for k in 20 {
        let v = str("val-", k);
        assert(ycrdt::sheet_cell_set(d, "aster.office", "S1", "A1", v[..]));
    }
    let removed, ok = ycrdt::ydoc_compact_snapshot(d);
    assert(ok && removed >= 18);
    var out: u8[>..] = [];
    assert(ycrdt::sheet_cell_get(d, "aster.office", "S1", "A1", out));
    assert(out[..] == "val-19");
}

fn test_ga_collab_invalid_empty_keys_rejected() {
    var d = ycrdt::YDoc { .. };
    ycrdt::ydoc_init(d, 1);
    assert(!ycrdt::doc_xml_set_block(d, "aster.office", "", "p", "x"));
    assert(!ycrdt::sheet_cell_set(d, "aster.office", "", "A1", "1"));
    assert(!ycrdt::slide_element_set(d, "aster.office", "s1", "", "x"));
    assert(!ycrdt::pdf_collab_set_annotation(d, "aster.office", "", "x"));
    assert(!ycrdt::md_collab_splice(d, "aster.office", -1, 0, "x"));
}

fn test_ga_collab_ws_url_edge_cases() {
    var h: u8[>..] = []; var p: u8[>..] = [];
    let port1, ok1 = collab::parse_ws_url("ws://localhost:8080", h, p);
    assert(ok1 && port1 == 8080 && h[..] == "localhost" && p[..] == "/collab");
    let _, bad1 = collab::parse_ws_url("ws://localhost:0/x", h, p);
    let _, bad2 = collab::parse_ws_url("ws://localhost:70000/x", h, p);
    let _, bad3 = collab::parse_ws_url("ws://localhost/x", h, p);
    let _, bad4 = collab::parse_ws_url("wss://localhost:443/x", h, p);
    assert(!bad1 && !bad2 && !bad3 && !bad4);
}

fn test_ga_collab_ws_http_header_missing_and_case_folding() {
    var out: u8[>..] = [];
    let hdrs = "GET /collab HTTP/1.1\r\nHost: 127.0.0.1\r\nSEC-WEBSOCKET-KEY: xyz==\r\n";
    assert(collab::ws_http_header(hdrs, "sec-websocket-key", out) && out[..] == "xyz==");
    assert(!collab::ws_http_header(hdrs, "authorization", out));
}

fn test_ga_collab_ws_frame_rejects_oversized_and_rsv_bits() {
    // Payload exceeding max_payload fails decode (-1)
    var wire: u8[>..] = [];
    let mask: u8[4] = [1, 2, 3, 4];
    ws::encode_frame(ws::OP_BINARY, "0123456789ABCDEF", true, true, mask, wire);
    var fr = ws::Frame { .. };
    assert(ws::decode_frame(wire[..], 8, fr) == -1);
    // RSV1 bit set (0x40) fails decode (-1)
    wire[0] |= 0x40;
    assert(ws::decode_frame(wire[..], 65536, fr) == -1);
}

fn test_ga_collab_ws_close_frame_roundtrip() {
    var wire: u8[>..] = [];
    let mask: u8[4] = [9, 8, 7, 6];
    ws::encode_close(1000, "normal", true, mask, wire);
    var fr = ws::Frame { .. };
    assert(ws::decode_frame(wire[..], 1024, fr) == 1);
    assert(fr.opcode == ws::OP_CLOSE && fr.payload.len == 8);
}

fn test_ga_collab_ws_medium_16bit_length_frame_roundtrip() {
    var big: u8[>..] = [];
    for i in 1024 { big.push(('A' + (i % 26)) as! u8); }
    var wire: u8[>..] = [];
    let mask: u8[4] = [0x12, 0x34, 0x56, 0x78];
    ws::encode_frame(ws::OP_BINARY, big[..], true, true, mask, wire);
    var fr = ws::Frame { .. };
    assert(ws::decode_frame(wire[..], 65536, fr) == 1);
    assert(fr.payload[..] == big[..]);
}

fn test_ga_collab_awareness_message_codec() {
    var aw: u8[>..] = [];
    yjs::encode_awareness(42, 7, "{\"user\":\"Alice\"}", aw);
    let mt, _, po, pl, ok = yjs::decode_sync_message(aw[..]);
    assert(ok && mt == yjs::MSG_AWARENESS && pl > 0);
    assert(find(aw[po..po + pl], "Alice") >= 0);
}
