import std;
import koffice_collab;

fn test_yjs_three_peer_6_permutations_convergence() {
    // 3 peers start from the same bootstrapped base document, then concurrently edit!
    var base = ycrdt::YDoc { .. };
    ycrdt::ydoc_init(base, 1);
    ycrdt::bootstrap_canonical(base, "aster.office", "conv-1", "markdown", "Hello World");
    var empty_sv = yjs::StateVector { .. };
    var u0: u8[>..] = [];
    ycrdt::ydoc_encode_update_v1(base, empty_sv, u0);

    // Peer A (client 10): append " [A]"
    var pa = ycrdt::YDoc { .. }; ycrdt::ydoc_init(pa, 10);
    assert(ycrdt::ydoc_apply_update_v1(pa, u0[..]));
    var sv0 = yjs::StateVector { .. }; ycrdt::ydoc_state_vector(pa, sv0);
    ycrdt::ydoc_text_insert(pa, "aster.office.markdown.source", " [A]");
    var ua: u8[>..] = []; ycrdt::ydoc_encode_update_v1(pa, sv0, ua);

    // Peer B (client 20): append " [B]" concurrently at the same origin!
    var pb = ycrdt::YDoc { .. }; ycrdt::ydoc_init(pb, 20);
    assert(ycrdt::ydoc_apply_update_v1(pb, u0[..]));
    ycrdt::ydoc_text_insert(pb, "aster.office.markdown.source", " [B]");
    var ub: u8[>..] = []; ycrdt::ydoc_encode_update_v1(pb, sv0, ub);

    // Peer C (client 30): append " [C]" concurrently at the same origin!
    var pc = ycrdt::YDoc { .. }; ycrdt::ydoc_init(pc, 30);
    assert(ycrdt::ydoc_apply_update_v1(pc, u0[..]));
    ycrdt::ydoc_text_insert(pc, "aster.office.markdown.source", " [C]");
    var uc: u8[>..] = []; ycrdt::ydoc_encode_update_v1(pc, sv0, uc);

    // Apply all 6 permutations of (ua, ub, uc) and assert Strong Eventual Consistency!
    let orders: i64[18] = [
        0, 1, 2,  0, 2, 1,  1, 0, 2,
        1, 2, 0,  2, 0, 1,  2, 1, 0,
    ];
    var expected: u8[>..] = [];
    for oi in 6 {
        var d = ycrdt::YDoc { .. };
        ycrdt::ydoc_init(d, 99);
        assert(ycrdt::ydoc_apply_update_v1(d, u0[..]));
        for step in 3 {
            let pick = orders[oi * 3 + step];
            if pick == 0 { assert(ycrdt::ydoc_apply_update_v1(d, ua[..])); }
            else if pick == 1 { assert(ycrdt::ydoc_apply_update_v1(d, ub[..])); }
            else { assert(ycrdt::ydoc_apply_update_v1(d, uc[..])); }
        }
        // Idempotent duplicate replay must be a no-op!
        assert(ycrdt::ydoc_apply_update_v1(d, ub[..]));
        var txt: u8[>..] = [];
        ycrdt::ydoc_read_text(d, "aster.office.markdown.source", txt);
        if oi == 0 {
            expected.append(txt[..]);
            assert(expected[..] == "Hello World [A] [B] [C]");
        } else {
            assert(txt[..] == expected[..]);
        }
    }
}

fn test_yjs_mid_string_splice_and_cjk_emoji_utf16() {
    var d1 = ycrdt::YDoc { .. };
    ycrdt::ydoc_init(d1, 77);
    ycrdt::bootstrap_canonical(d1, "aster.office", "utf16-1", "markdown", "你好🚀World!");
    assert(ycrdt::ydoc_is_bootstrapped(d1, "aster.office"));

    // "你好" = 2 u16, "🚀" = 2 u16 -> "World" starts at u16=4, len=5
    var sv1 = yjs::StateVector { .. };
    ycrdt::ydoc_state_vector(d1, sv1);
    var empty_sv = yjs::StateVector { .. };
    var snap1: u8[>..] = [];
    ycrdt::ydoc_encode_update_v1(d1, empty_sv, snap1);

    // Peer 2 syncs snap1, then splices "World" -> "KOffice"
    var d2 = ycrdt::YDoc { .. };
    ycrdt::ydoc_init(d2, 88);
    assert(ycrdt::ydoc_apply_update_v1(d2, snap1[..]));
    ycrdt::ydoc_text_splice(d2, "aster.office.markdown.source", 4, 5, "KOffice");
    var txt2: u8[>..] = [];
    ycrdt::ydoc_read_text(d2, "aster.office.markdown.source", txt2);
    assert(txt2[..] == "你好🚀KOffice!");

    // Export delta from d2 relative to d1's state vector and apply back to d1!
    var delta2: u8[>..] = [];
    ycrdt::ydoc_encode_update_v1(d2, sv1, delta2);
    assert(ycrdt::ydoc_apply_update_v1(d1, delta2[..]));
    var txt1: u8[>..] = [];
    ycrdt::ydoc_read_text(d1, "aster.office.markdown.source", txt1);
    assert(txt1[..] == "你好🚀KOffice!");

    // Check metadata fields survived canonical bootstrap
    var proto: u8[>..] = [];
    assert(ycrdt::ydoc_read_map_str(d1, "aster.office.metadata", "protocol", proto));
    assert(proto[..] == "aster.office.collaboration");
    var kind: u8[>..] = [];
    assert(ycrdt::ydoc_read_map_str(d1, "aster.office.metadata", "kind", kind));
    assert(kind[..] == "markdown");
}
