import std;
import net.ws;
import koffice_collab;

fn test_collab_5_format_crdt_convergence_and_compaction() {
    var peer_a = ycrdt::YDoc { .. };
    var peer_b = ycrdt::YDoc { .. };
    ycrdt::ydoc_init(peer_a, 101);
    ycrdt::ydoc_init(peer_b, 202);

    // Bootstrap and apply concurrent edits across all 5 Office formats!
    ycrdt::bootstrap_canonical(peer_a, "aster.office", "ga-suite-1", "markdown", "Hello World");
    var empty_sv = yjs::StateVector { .. };
    var boot_upd: u8[>..] = [];
    ycrdt::ydoc_encode_update_v1(peer_a, empty_sv, boot_upd);
    assert(ycrdt::ydoc_apply_update_v1(peer_b, boot_upd[..]));

    // Peer A edits Document, Spreadsheet, Presentation, PDF, Markdown
    assert(ycrdt::doc_xml_set_block(peer_a, "aster.office", "p1", "p", "Executive Summary v1"));
    assert(ycrdt::doc_xml_set_block(peer_a, "aster.office", "p1", "p", "Executive Summary v2")); // triggers overwrite tombstone!
    assert(ycrdt::doc_add_comment(peer_a, "aster.office", "c1", "Alice", "Approved"));
    assert(ycrdt::sheet_cell_set(peer_a, "aster.office", "Sheet1", "B2", "12500"));
    assert(ycrdt::slide_element_set(peer_a, "aster.office", "slide1", "title", "Q4 Roadmap"));
    assert(ycrdt::pdf_collab_set_annotation(peer_a, "aster.office", "a1", "highlight:p1:0.1,0.2"));
    assert(ycrdt::md_collab_splice(peer_a, "aster.office", 11, 0, " [PeerA]"));

    // Peer B concurrently edits all 5 formats on disjoint keys & Markdown splice
    assert(ycrdt::doc_xml_set_block(peer_b, "aster.office", "p2", "p", "Financial Outlook"));
    assert(ycrdt::sheet_cell_set(peer_b, "aster.office", "Sheet1", "C2", "=B2*1.15"));
    assert(ycrdt::slide_element_set(peer_b, "aster.office", "slide2", "body", "KPI Dashboard"));
    assert(ycrdt::pdf_collab_set_form_field(peer_b, "aster.office", "signer", "Bob"));
    assert(ycrdt::pdf_collab_add_redaction(peer_b, "aster.office", "r1", "p1:ssn"));
    assert(ycrdt::md_collab_splice(peer_b, "aster.office", 0, 0, "[PeerB] "));

    // Bidirectional delta exchange via Yjs v1 binary updates
    var sv_a = yjs::StateVector { .. };
    var sv_b = yjs::StateVector { .. };
    ycrdt::ydoc_state_vector(peer_a, sv_a);
    ycrdt::ydoc_state_vector(peer_b, sv_b);

    var delta_a_to_b: u8[>..] = [];
    var delta_b_to_a: u8[>..] = [];
    ycrdt::ydoc_encode_update_v1(peer_a, sv_b, delta_a_to_b);
    ycrdt::ydoc_encode_update_v1(peer_b, sv_a, delta_b_to_a);

    assert(ycrdt::ydoc_apply_update_v1(peer_b, delta_a_to_b[..]));
    assert(ycrdt::ydoc_apply_update_v1(peer_a, delta_b_to_a[..]));

    // Verify Strong Eventual Consistency across ALL 5 formats!
    var va: u8[>..] = [];
    var vb: u8[>..] = [];

    assert(ycrdt::doc_xml_get_block(peer_a, "aster.office", "p1", va));
    assert(ycrdt::doc_xml_get_block(peer_b, "aster.office", "p1", vb));
    assert(va[..] == "<p>Executive Summary v2</p>" && va[..] == vb[..]);

    assert(ycrdt::doc_xml_get_block(peer_a, "aster.office", "p2", va));
    assert(ycrdt::doc_xml_get_block(peer_b, "aster.office", "p2", vb));
    assert(va[..] == "<p>Financial Outlook</p>" && va[..] == vb[..]);

    assert(ycrdt::sheet_cell_get(peer_a, "aster.office", "Sheet1", "B2", va));
    assert(ycrdt::sheet_cell_get(peer_b, "aster.office", "Sheet1", "C2", vb));
    assert(va[..] == "12500" && vb[..] == "=B2*1.15");

    assert(ycrdt::slide_element_get(peer_a, "aster.office", "slide2", "body", va));
    assert(ycrdt::slide_element_get(peer_b, "aster.office", "slide1", "title", vb));
    assert(va[..] == "KPI Dashboard" && vb[..] == "Q4 Roadmap");

    assert(ycrdt::pdf_collab_get(peer_a, "aster.office", "forms", "signer", va));
    assert(ycrdt::pdf_collab_get(peer_b, "aster.office", "annotations", "a1", vb));
    assert(va[..] == "Bob" && vb[..] == "highlight:p1:0.1,0.2");
    assert(ycrdt::pdf_collab_get(peer_a, "aster.office", "redactions", "r1", va));
    assert(va[..] == "p1:ssn");

    ycrdt::md_collab_read(peer_a, "aster.office", va);
    ycrdt::md_collab_read(peer_b, "aster.office", vb);
    assert(va[..] == vb[..]);
    assert(find(va[..], "[PeerB]") >= 0 && find(va[..], "[PeerA]") >= 0);

    // Snapshot compaction removes superseded tombstones while preserving monotonic clocks & data!
    var sv_before = yjs::StateVector { .. };
    ycrdt::ydoc_state_vector(peer_a, sv_before);
    let removed, okc = ycrdt::ydoc_compact_snapshot(peer_a);
    assert(okc && removed >= 1);
    var sv_after = yjs::StateVector { .. };
    ycrdt::ydoc_state_vector(peer_a, sv_after);
    assert(yjs::sv_get(sv_after, 101) >= yjs::sv_get(sv_before, 101));
    assert(ycrdt::doc_xml_get_block(peer_a, "aster.office", "p1", va));
    assert(va[..] == "<p>Executive Summary v2</p>");
}

fn test_collab_ws_rfc6455_framing_url_and_handshake_codec() {
    // 1. Parse ws:// URLs cleanly and reject invalid schemes
    var host: u8[>..] = [];
    var path: u8[>..] = [];
    let port, ok1 = collab::parse_ws_url("ws://127.0.0.1:9443/room/alpha", host, path);
    assert(ok1 && port == 9443 && host[..] == "127.0.0.1" && path[..] == "/room/alpha");
    let _, bad1 = collab::parse_ws_url("http://127.0.0.1:9443/room", host, path);
    assert(!bad1);

    // 2. Verify RFC 6455 Sec-WebSocket-Accept canonical test vector (RFC 6455 §1.3!)
    var accept: u8[>..] = [];
    ws::accept_key("dGhlIHNhbXBsZSBub25jZQ==", accept);
    assert(accept[..] == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=");

    // 3. Verify HTTP header lookup is case-insensitive
    var hdr_v: u8[>..] = [];
    assert(collab::ws_http_header("GET / HTTP/1.1\r\nAuthorization: Bearer secret-ga-token\r\nSec-WebSocket-Key: abc==\r\n", "authorization", hdr_v));
    assert(hdr_v[..] == "Bearer secret-ga-token");

    // 4. Verify RFC 6455 masked binary frame roundtrip wrapping Yjs SyncStep1 + Awareness
    var sv = yjs::StateVector { .. };
    yjs::sv_set(sv, 77, 12);
    var s1: u8[>..] = [];
    yjs::encode_sync_step1(sv, s1);

    var wire: u8[>..] = [];
    let mask: u8[4] = [0xAA, 0xBB, 0xCC, 0xDD];
    ws::encode_frame(ws::OP_BINARY, s1[..], true, true, mask, wire);
    var fr = ws::Frame { .. };
    assert(ws::decode_frame(wire[..], 65536, fr) == 1);
    assert(fr.opcode == ws::OP_BINARY && fr.masked && fr.payload[..] == s1[..]);
    let mt, st, po, pl, okm = yjs::decode_sync_message(fr.payload[..]);
    assert(okm && mt == yjs::MSG_SYNC && st == yjs::SYNC_STEP1 && pl > 0);
}
