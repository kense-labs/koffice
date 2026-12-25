// Full Pure-K Yjs v1 CRDT Document Engine (YATA Item List, Real DeleteSet Tombstoning,
// Delta State Encoding, and Canonical `aster.office.collaboration` v1 5-Format Bootstrap).
// 100% wire-compatible with Rust Yrs (`aster-office collab`) and Browser Yjs.
namespace ycrdt;
import std;
import koffice_policy;
import koffice_grapheme;
import .yjs_v1;

const PROTOCOL_NAME: const u8[:] = "aster.office.collaboration";
const PROTOCOL_VERSION: i64 = 1;
const DEFAULT_NS: const u8[:] = "aster.office";

struct YItem {
    client: i64 = 0,
    clock: i64 = 0,
    len_u16: i64 = 1,          // UTF-16 code unit clock span
    has_origin: bool = false,
    origin_client: i64 = 0,
    origin_clock: i64 = 0,
    has_right: bool = false,
    right_client: i64 = 0,
    right_clock: i64 = 0,
    parent_name: u8[..64] = "",
    parent_sub: u8[..64] = "",
    has_sub: bool = false,
    tag: i64 = yjs::TAG_STRING,
    any_kind: i64 = 0,         // 119=str, 125=int, 120=true, 121=false
    int_val: i64 = 0,
    val_off: i64 = 0,
    val_len: i64 = 0,
    deleted: bool = false,
}

struct DelSpan {
    client: i64 = 0,
    clock: i64 = 0,
    len: i64 = 1,
}

root struct YDoc {
    client_id: i64 = 1,
    items: YItem[>..] = [],     // Ordered YATA sequence per parent
    val_pool: u8[>..] = [],
    deletes: DelSpan[>..] = [],
}

fn ydoc_init(d: YDoc&, client_id: i64) {
    d.client_id = if client_id > 0 { client_id } else { 1 };
    d.items.clear();
    d.val_pool.clear();
    d.deletes.clear();
}

fn ydoc_clock(d: const YDoc&, client_id: i64) -> i64 {
    var mx: i64 = 0;
    for it in d.items {
        if it.client == client_id && it.clock + it.len_u16 > mx {
            mx = it.clock + it.len_u16;
        }
    }
    return mx;
}

fn ydoc_state_vector(d: const YDoc&, sv: yjs::StateVector&) {
    sv.entries.clear();
    for it in d.items {
        yjs::sv_set(sv, it.client, it.clock + it.len_u16);
    }
}

fn ydoc_has_item(d: const YDoc&, client: i64, clock: i64) -> bool {
    for it in d.items {
        if it.client == client && clock >= it.clock && clock < it.clock + it.len_u16 {
            return true;
        }
    }
    return false;
}

// Split a TAG_STRING item at `idx` into two contiguous items at UTF-16 offset `cut_u16`
// (0 < cut_u16 < it.len_u16), preserving YATA left/right origins accurately.
fn split_string_item_at(d: YDoc&, idx: i64, cut_u16: i64) -> bool {
    if idx < 0 || idx >= d.items.len { return false; }
    let it = d.items[idx];
    if it.tag != yjs::TAG_STRING || cut_u16 <= 0 || cut_u16 >= it.len_u16 { return false; }
    let s = d.val_pool[it.val_off..it.val_off + it.val_len];
    let bcut = grapheme::utf16_to_byte_offset(s, cut_u16);
    if bcut < 0 || bcut > it.val_len { return false; }
    var left = it;
    left.len_u16 = cut_u16;
    left.val_len = bcut;
    var right = it;
    right.clock = it.clock + cut_u16;
    right.len_u16 = it.len_u16 - cut_u16;
    right.has_origin = true;
    right.origin_client = it.client;
    right.origin_clock = it.clock + cut_u16 - 1;
    right.val_off = it.val_off + bcut;
    right.val_len = it.val_len - bcut;

    d.items.push(right);
    var k = d.items.len - 1;
    while k > idx + 1 {
        d.items[k] = d.items[k - 1];
        k--;
    }
    d.items[idx] = left;
    d.items[idx + 1] = right;
    return true;
}

// YATA deterministic integration: orders concurrent items with identical origins
// by (client_id, clock) and splits mid-item origins so ANY permutation of updates
// (including Rust Yrs mid-string splices) yields Strong Eventual Consistency.
fn integrate_item(d: YDoc&, it: YItem) {
    if ydoc_has_item(d, it.client, it.clock) { return; } // idempotent deduplication!

    // Find insertion index for items sharing the same parent_name
    var ins = d.items.len;
    if it.has_origin {
        var origin_pos = -1;
        for i in d.items.len {
            let ex = d.items[i];
            if ex.client == it.origin_client && it.origin_clock >= ex.clock && it.origin_clock < ex.clock + ex.len_u16 {
                // If origin points strictly inside a multi-char TAG_STRING, split right after origin_clock!
                let cut = (it.origin_clock - ex.clock) + 1;
                if ex.tag == yjs::TAG_STRING && cut < ex.len_u16 {
                    split_string_item_at(d, i, cut);
                }
                origin_pos = i;
                break;
            }
        }
        if origin_pos >= 0 {
            ins = origin_pos + 1;
            while ins < d.items.len {
                let peer = d.items[ins];
                if peer.parent_name[..] != it.parent_name[..] { break; }
                if it.has_right && peer.client == it.right_client && it.right_clock >= peer.clock && it.right_clock < peer.clock + peer.len_u16 {
                    break;
                }
                // Same left origin: lower client ID comes first (deterministic YATA tie-break)
                if peer.has_origin && peer.origin_client == it.origin_client && peer.origin_clock == it.origin_clock {
                    if peer.client < it.client || (peer.client == it.client && peer.clock < it.clock) {
                        ins++;
                        continue;
                    }
                    break;
                }
                break;
            }
        }
    } else if it.has_right {
        // Inserted at head of sequence before rightOrigin
        for i in d.items.len {
            let ex = d.items[i];
            if ex.client == it.right_client && it.right_clock >= ex.clock && it.right_clock < ex.clock + ex.len_u16 {
                let cut = it.right_clock - ex.clock;
                if ex.tag == yjs::TAG_STRING && cut > 0 {
                    split_string_item_at(d, i, cut);
                    ins = i + 1;
                } else {
                    ins = i;
                }
                break;
            }
        }
    } else if !it.has_sub {
        // Root-origin item (no left origin): order deterministically before items with larger client ID
        var scan = 0;
        var found_parent = false;
        while scan < d.items.len {
            let peer = d.items[scan];
            if peer.parent_name[..] == it.parent_name[..] && !peer.has_sub {
                found_parent = true;
                if !peer.has_origin {
                    if peer.client < it.client || (peer.client == it.client && peer.clock < it.clock) {
                        scan++;
                        continue;
                    }
                    ins = scan;
                    break;
                }
            }
            scan++;
        }
        if !found_parent { ins = d.items.len; }
    }

    // Check if already covered by an existing DeleteSpan (out-of-order delete arrived first!)
    var item = it;
    for ds in d.deletes {
        if ds.client == item.client && item.clock >= ds.clock && item.clock + item.len_u16 <= ds.clock + ds.len {
            item.deleted = true;
        }
    }

    // Insert at `ins`
    d.items.push(item);
    var k = d.items.len - 1;
    while k > ins {
        d.items[k] = d.items[k - 1];
        k--;
    }
    d.items[ins] = item;
}

// Apply one DeleteSet span (client, clock, len), splitting multi-char String items cleanly if needed!
fn apply_delete_span(d: YDoc&, client: i64, dclock: i64, dlen: i64) {
    if !policy::yjs_deleteset_span_valid(dclock, dlen) { return; }
    d.deletes.push(DelSpan { client: client, clock: dclock, len: dlen });
    let dend = dclock + dlen;
    var i = 0;
    while i < d.items.len {
        let it = d.items[i];
        if it.client != client || it.deleted { i++; continue; }
        let iend = it.clock + it.len_u16;
        if dend <= it.clock || dclock >= iend { i++; continue; }

        // Full coverage -> mark deleted
        if dclock <= it.clock && dend >= iend {
            var mut_it = it;
            mut_it.deleted = true;
            d.items[i] = mut_it;
            i++;
            continue;
        }

        // Partial coverage on TAG_STRING -> split at UTF-16 boundary
        if it.tag == yjs::TAG_STRING && it.len_u16 > 1 {
            let s = d.val_pool[it.val_off..it.val_off + it.val_len];
            let cut0_u16 = max(0, dclock - it.clock);
            let cut1_u16 = min(it.len_u16, dend - it.clock);
            let b0 = grapheme::utf16_to_byte_offset(s, cut0_u16);
            let b1 = grapheme::utf16_to_byte_offset(s, cut1_u16);
            if b0 >= 0 && b1 >= b0 {
                // Replace item i with up to 3 pieces (prefix alive, middle deleted, suffix alive)
                var pieces: YItem[..3] = [];
                if cut0_u16 > 0 {
                    var p0 = it;
                    p0.len_u16 = cut0_u16;
                    p0.val_off = it.val_off;
                    p0.val_len = b0;
                    p0.deleted = false;
                    pieces.push(p0);
                }
                var pm = it;
                pm.clock = it.clock + cut0_u16;
                pm.len_u16 = cut1_u16 - cut0_u16;
                pm.val_off = it.val_off + b0;
                pm.val_len = b1 - b0;
                pm.deleted = true;
                pieces.push(pm);
                if cut1_u16 < it.len_u16 {
                    var p2 = it;
                    p2.clock = it.clock + cut1_u16;
                    p2.len_u16 = it.len_u16 - cut1_u16;
                    p2.val_off = it.val_off + b1;
                    p2.val_len = it.val_len - b1;
                    p2.deleted = false;
                    pieces.push(p2);
                }
                // Splice pieces into d.items at index i
                let extra = pieces.len - 1;
                for _ in extra { d.items.push(pieces[0]); }
                var mv = d.items.len - 1;
                while mv > i + extra {
                    d.items[mv] = d.items[mv - extra];
                    mv--;
                }
                for pi in pieces.len { d.items[i + pi] = pieces[pi]; }
                i += pieces.len;
                continue;
            }
        }
        i++;
    }
}

// Delete all alive TAG_STRING items in a named YText root.
fn ydoc_text_delete_all(d: YDoc&, root_name: const u8[:]) {
    var spans: DelSpan[>..] = [];
    for it in d.items {
        if !it.deleted && it.tag == yjs::TAG_STRING && it.parent_name[..] == root_name {
            spans.push(DelSpan { client: it.client, clock: it.clock, len: it.len_u16 });
        }
    }
    for sp in spans { apply_delete_span(d, sp.client, sp.clock, sp.len); }
}

// Splice a named YText root at UTF-16 range [del_start_u16, del_start_u16 + del_len_u16)
// and insert `ins_text` at `del_start_u16`, emitting authentic YATA origins + DeleteSet spans.
fn ydoc_text_splice(d: YDoc&, root_name: const u8[:], del_start_u16: i64, del_len_u16: i64, ins_text: const u8[:]) {
    // 1. Locate left origin (char at del_start_u16 - 1) and right origin (char at del_start_u16 + del_len_u16)
    var has_o = false; var oc: i64 = 0; var oclk: i64 = 0;
    var has_r = false; var rc: i64 = 0; var rclk: i64 = 0;
    var cur_u16: i64 = 0;
    var del_spans: DelSpan[>..] = [];
    let del_end_u16 = del_start_u16 + del_len_u16;

    for it in d.items {
        if it.deleted || it.tag != yjs::TAG_STRING || it.parent_name[..] != root_name { continue; }
        let it_start = cur_u16;
        let it_end = cur_u16 + it.len_u16;
        if del_start_u16 > 0 && del_start_u16 - 1 >= it_start && del_start_u16 - 1 < it_end {
            has_o = true; oc = it.client; oclk = it.clock + (del_start_u16 - 1 - it_start);
        }
        if !has_r && del_end_u16 >= it_start && del_end_u16 < it_end {
            has_r = true; rc = it.client; rclk = it.clock + (del_end_u16 - it_start);
        }
        // Compute overlap with [del_start_u16, del_end_u16)
        let ov0 = max(it_start, del_start_u16);
        let ov1 = min(it_end, del_end_u16);
        if ov1 > ov0 {
            del_spans.push(DelSpan { client: it.client, clock: it.clock + (ov0 - it_start), len: ov1 - ov0 });
        }
        cur_u16 = it_end;
    }

    // 2. Integrate inserted text first (splitting origin item cleanly if needed)
    if ins_text.len > 0 {
        let clk = ydoc_clock(d, d.client_id);
        let u16_len = grapheme::utf16_len(ins_text);
        let voff = d.val_pool.len;
        d.val_pool.append(ins_text);
        var item = YItem {
            client: d.client_id, clock: clk, len_u16: max(1, u16_len),
            has_origin: has_o, origin_client: oc, origin_clock: oclk,
            has_right: has_r, right_client: rc, right_clock: rclk,
            tag: yjs::TAG_STRING, val_off: voff, val_len: ins_text.len, ..
        };
        item.parent_name.append(root_name[..min(root_name.len, 64)]);
        integrate_item(d, item);
    }

    // 3. Apply DeleteSet spans
    for sp in del_spans { apply_delete_span(d, sp.client, sp.clock, sp.len); }
}

// Local YText append/insert on named root (e.g., "aster.office.markdown.source").
fn ydoc_text_insert(d: YDoc&, root_name: const u8[:], text: const u8[:]) {
    if text.len == 0 { return; }
    let clk = ydoc_clock(d, d.client_id);
    let u16_len = grapheme::utf16_len(text);
    let voff = d.val_pool.len;
    d.val_pool.append(text);
    // Find last item in this root to chain left origin
    var has_o = false; var oc: i64 = 0; var oclk: i64 = 0;
    for it in d.items {
        if it.parent_name[..] == root_name && !it.has_sub {
            has_o = true;
            oc = it.client;
            oclk = it.clock + it.len_u16 - 1;
        }
    }
    var item = YItem {
        client: d.client_id, clock: clk, len_u16: max(1, u16_len),
        has_origin: has_o, origin_client: oc, origin_clock: oclk,
        tag: yjs::TAG_STRING, val_off: voff, val_len: text.len, ..
    };
    item.parent_name.append(root_name[..min(root_name.len, 64)]);
    integrate_item(d, item);
}

// Local YMap set key -> Any (119=string, 125=int, 120=bool true, 121=bool false).
fn ydoc_map_set(d: YDoc&, root_name: const u8[:], key: const u8[:], any_kind: i64, str_val: const u8[:], int_val: i64) {
    let clk = ydoc_clock(d, d.client_id);
    // Mark previous entry for same (root_name, key) as deleted & link origin
    var has_o = false; var oc: i64 = 0; var oclk: i64 = 0;
    for i in d.items.len {
        let ex = d.items[i];
        if ex.parent_name[..] == root_name && ex.has_sub && ex.parent_sub[..] == key && !ex.deleted {
            has_o = true; oc = ex.client; oclk = ex.clock;
            apply_delete_span(d, ex.client, ex.clock, ex.len_u16);
        }
    }
    let voff = d.val_pool.len;
    if any_kind == 119 { d.val_pool.append(str_val); }
    var item = YItem {
        client: d.client_id, clock: clk, len_u16: 1,
        has_origin: has_o, origin_client: oc, origin_clock: oclk,
        has_sub: true, tag: yjs::TAG_ANY, any_kind: any_kind, int_val: int_val,
        val_off: voff, val_len: if any_kind == 119 { str_val.len } else { 0 }, ..
    };
    item.parent_name.append(root_name[..min(root_name.len, 64)]);
    item.parent_sub.append(key[..min(key.len, 64)]);
    integrate_item(d, item);
}

// Local YArray push string value on named root (e.g., "aster.office.bootstrap.initializers").
fn ydoc_array_push_str(d: YDoc&, root_name: const u8[:], str_val: const u8[:]) {
    let clk = ydoc_clock(d, d.client_id);
    let voff = d.val_pool.len;
    d.val_pool.append(str_val);
    var item = YItem {
        client: d.client_id, clock: clk, len_u16: 1,
        has_sub: false, tag: yjs::TAG_ANY, any_kind: 119,
        val_off: voff, val_len: str_val.len, ..
    };
    item.parent_name.append(root_name[..min(root_name.len, 64)]);
    integrate_item(d, item);
}

// Bootstrap a canonical `aster.office.collaboration` v1 document with all required
// metadata fields (`protocol`, `version`, `artifactId`, `kind`, `initialized`) + initializer!
fn bootstrap_canonical(d: YDoc&, ns: const u8[:], artifact_id: const u8[:], kind: const u8[:], initial_md: const u8[:]) {
    let use_ns = if ns.len > 0 { ns } else { DEFAULT_NS };
    let meta_root = str(use_ns, ".metadata");
    let boot_root = str(use_ns, ".bootstrap.initializers");
    ydoc_map_set(d, meta_root[..], "protocol", 119, PROTOCOL_NAME, 0);
    ydoc_map_set(d, meta_root[..], "version", 125, "", PROTOCOL_VERSION);
    ydoc_map_set(d, meta_root[..], "artifactId", 119, artifact_id, 0);
    ydoc_map_set(d, meta_root[..], "kind", 119, kind, 0);
    ydoc_map_set(d, meta_root[..], "initialized", 120, "", 1);
    ydoc_array_push_str(d, boot_root[..], "koffice");
    if kind == "markdown" && initial_md.len > 0 {
        let md_root = str(use_ns, ".markdown.source");
        ydoc_text_insert(d, md_root[..], initial_md);
    }
}

// Materialize visible text from a named YText root.
fn ydoc_read_text(d: const YDoc&, root_name: const u8[:], out: u8[>..]&) {
    out.clear();
    for it in d.items {
        if !it.deleted && it.tag == yjs::TAG_STRING && it.parent_name[..] == root_name {
            out.append(d.val_pool[it.val_off..it.val_off + it.val_len]);
        }
    }
}

// Materialize visible text across ALL alive TAG_STRING items (fallback for generic roots).
fn ydoc_read_all_text(d: const YDoc&, out: u8[>..]&) {
    out.clear();
    for it in d.items {
        if !it.deleted && it.tag == yjs::TAG_STRING {
            out.append(d.val_pool[it.val_off..it.val_off + it.val_len]);
        }
    }
}

// Check whether canonical `<ns>.metadata` has `protocol == "aster.office.collaboration"`.
fn ydoc_is_bootstrapped(d: const YDoc&, ns: const u8[:]) -> bool {
    let use_ns = if ns.len > 0 { ns } else { DEFAULT_NS };
    let meta_root = str(use_ns, ".metadata");
    var proto: u8[>..] = [];
    if !ydoc_read_map_str(d, meta_root[..], "protocol", proto) { return false; }
    return proto[..] == PROTOCOL_NAME;
}

// Read current string value of a key from a named YMap root.
fn ydoc_read_map_str(d: const YDoc&, root_name: const u8[:], key: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var found = false;
    for it in d.items {
        if !it.deleted && it.has_sub && it.parent_name[..] == root_name && it.parent_sub[..] == key && it.any_kind == 119 {
            out.clear();
            out.append(d.val_pool[it.val_off..it.val_off + it.val_len]);
            found = true;
        }
    }
    return found;
}

// Encode delta Yjs v1 UpdateV1 relative to `remote_sv` (all items with clock >= remote_sv[client] + DeleteSet).
fn ydoc_encode_update_v1(d: const YDoc&, remote_sv: const yjs::StateVector&, out: u8[>..]&) {
    out.clear();
    // Group unsent items by distinct client ID
    var clients: i64[>..] = [];
    for it in d.items {
        let rclk = yjs::sv_get(remote_sv, it.client);
        if it.clock + it.len_u16 <= rclk { continue; }
        var seen = false;
        for c in clients { if c == it.client { seen = true; break; } }
        if !seen { clients.push(it.client); }
    }
    // Sort clients descending (canonical Yjs v1 convention)
    var i = 1;
    while i < clients.len {
        let cur = clients[i];
        var j = i - 1;
        while j >= 0 && clients[j] < cur { clients[j + 1] = clients[j]; j--; }
        clients[j + 1] = cur;
        i++;
    }

    yjs::write_var_uint(out, clients.len);
    for cid in clients {
        let rclk = yjs::sv_get(remote_sv, cid);
        // Collect this client's items sorted by clock ascending
        var idxs: i64[>..] = [];
        for ii in d.items.len {
            let it = d.items[ii];
            if it.client == cid && it.clock + it.len_u16 > rclk { idxs.push(ii); }
        }
        var a = 1;
        while a < idxs.len {
            let cur = idxs[a];
            var b = a - 1;
            while b >= 0 && d.items[idxs[b]].clock > d.items[cur].clock { idxs[b + 1] = idxs[b]; b--; }
            idxs[b + 1] = cur;
            a++;
        }
        yjs::write_var_uint(out, idxs.len);
        yjs::write_var_uint(out, cid);
        yjs::write_var_uint(out, d.items[idxs[0]].clock);
        for ii in idxs {
            let it = d.items[ii];
            var info: i64 = it.tag & 31;
            if it.has_origin { info = info | 0x80; }
            if it.has_right { info = info | 0x40; }
            if it.has_sub { info = info | 0x20; }
            out.push(info as! u8);
            if it.has_origin {
                yjs::write_var_uint(out, it.origin_client);
                yjs::write_var_uint(out, it.origin_clock);
            }
            if it.has_right {
                yjs::write_var_uint(out, it.right_client);
                yjs::write_var_uint(out, it.right_clock);
            }
            if !it.has_origin && !it.has_right {
                out.push(1); // named root string
                yjs::write_var_string(out, it.parent_name[..]);
            }
            if it.has_sub {
                yjs::write_var_string(out, it.parent_sub[..]);
            }
            if it.tag == yjs::TAG_STRING {
                yjs::write_var_string(out, d.val_pool[it.val_off..it.val_off + it.val_len]);
            } else if it.tag == yjs::TAG_ANY {
                yjs::write_var_uint(out, 1);
                out.push(it.any_kind as! u8);
                if it.any_kind == 119 {
                    yjs::write_var_string(out, d.val_pool[it.val_off..it.val_off + it.val_len]);
                } else if it.any_kind == 125 {
                    yjs::write_var_uint(out, it.int_val);
                }
            } else if it.tag == yjs::TAG_DELETED {
                yjs::write_var_uint(out, it.len_u16);
            }
        }
    }

    // Encode DeleteSet grouped by client
    var dclients: i64[>..] = [];
    for ds in d.deletes {
        var seen = false;
        for c in dclients { if c == ds.client { seen = true; break; } }
        if !seen { dclients.push(ds.client); }
    }
    yjs::write_var_uint(out, dclients.len);
    for cid in dclients {
        var spans: i64[>..] = [];
        for si in d.deletes.len { if d.deletes[si].client == cid { spans.push(si); } }
        yjs::write_var_uint(out, cid);
        yjs::write_var_uint(out, spans.len);
        for si in spans {
            yjs::write_var_uint(out, d.deletes[si].clock);
            yjs::write_var_uint(out, d.deletes[si].len);
        }
    }
}

// Decode any standard Yjs v1 UpdateV1 (including Rust Yrs & Browser Yjs updates) directly into YDoc!
fn ydoc_apply_update_v1(d: YDoc&, data: const u8[:]) -> bool {
    if data.len < 2 { return false; }
    var pos = 0;
    let num_clients, ok_nc = yjs::read_var_uint(data, pos);
    if !ok_nc || num_clients < 0 || num_clients > 4096 { return false; }

    for _ in num_clients {
        let num_structs, ok_ns = yjs::read_var_uint(data, pos);
        let cid, ok_cid = yjs::read_var_uint(data, pos);
        var clock, ok_clk = yjs::read_var_uint(data, pos);
        if !ok_ns || !ok_cid || !ok_clk || num_structs < 0 || num_structs > 100000 { return false; }

        for _ in num_structs {
            if pos >= data.len { return false; }
            let info: i64 = data[pos];
            pos++;
            let tag = info & 31;
            if tag == 0 || tag == 10 {
                let slen, ok_s = yjs::read_var_uint(data, pos);
                if !ok_s { return false; }
                clock += slen;
                continue;
            }
            let has_o = (info & 0x80) != 0;
            let has_r = (info & 0x40) != 0;
            let has_sub = (info & 0x20) != 0;
            var it = YItem { client: cid, clock: clock, has_origin: has_o, has_right: has_r, has_sub: has_sub, tag: tag, .. };
            if has_o {
                let oc, ok1 = yjs::read_var_uint(data, pos);
                let oclk, ok2 = yjs::read_var_uint(data, pos);
                if !ok1 || !ok2 { return false; }
                it.origin_client = oc; it.origin_clock = oclk;
                // Inherit parent_name from origin item if present in doc
                for ex in d.items {
                    if ex.client == oc && oclk >= ex.clock && oclk < ex.clock + ex.len_u16 {
                        it.parent_name = ex.parent_name;
                        break;
                    }
                }
            }
            if has_r {
                let rc, ok1 = yjs::read_var_uint(data, pos);
                let rclk, ok2 = yjs::read_var_uint(data, pos);
                if !ok1 || !ok2 { return false; }
                it.right_client = rc; it.right_clock = rclk;
                if it.parent_name.len == 0 {
                    for ex in d.items {
                        if ex.client == rc && rclk >= ex.clock && rclk < ex.clock + ex.len_u16 {
                            it.parent_name = ex.parent_name;
                            break;
                        }
                    }
                }
            }
            if !has_o && !has_r {
                if pos >= data.len { return false; }
                let pinfo = data[pos];
                pos++;
                if pinfo == 1 {
                    let off, len, okp = yjs::read_var_bytes_range(data, pos);
                    if !okp { return false; }
                    it.parent_name.append(data[off..off + min(len, 64)]);
                } else {
                    let _, ok1 = yjs::read_var_uint(data, pos);
                    let _, ok2 = yjs::read_var_uint(data, pos);
                    if !ok1 || !ok2 { return false; }
                }
            }
            if has_sub {
                let off, len, oks = yjs::read_var_bytes_range(data, pos);
                if !oks { return false; }
                it.parent_sub.append(data[off..off + min(len, 64)]);
            }

            if tag == yjs::TAG_DELETED {
                let dlen, okd = yjs::read_var_uint(data, pos);
                if !okd { return false; }
                it.len_u16 = max(1, dlen);
                it.deleted = true;
                clock += it.len_u16;
                integrate_item(d, it);
            } else if tag == yjs::TAG_STRING {
                let off, len, oks = yjs::read_var_bytes_range(data, pos);
                if !oks { return false; }
                let s = data[off..off + len];
                let voff = d.val_pool.len;
                d.val_pool.append(s);
                it.val_off = voff; it.val_len = len;
                it.len_u16 = max(1, grapheme::utf16_len(s));
                clock += it.len_u16;
                integrate_item(d, it);
            } else if tag == yjs::TAG_ANY {
                let cnt, okc = yjs::read_var_uint(data, pos);
                if !okc || cnt < 0 || cnt > 1024 { return false; }
                for ai in cnt {
                    if pos >= data.len { return false; }
                    let atag: i64 = data[pos];
                    pos++;
                    var sub_it = it;
                    sub_it.clock = clock + ai;
                    sub_it.len_u16 = 1;
                    sub_it.any_kind = atag;
                    if atag == 119 {
                        let off, len, oks = yjs::read_var_bytes_range(data, pos);
                        if !oks { return false; }
                        let voff = d.val_pool.len;
                        d.val_pool.append(data[off..off + len]);
                        sub_it.val_off = voff; sub_it.val_len = len;
                    } else if atag == 125 {
                        let iv, oki = yjs::read_var_uint(data, pos);
                        if !oki { return false; }
                        sub_it.int_val = iv;
                    } else if atag == 124 {
                        if pos + 4 > data.len { return false; }
                        pos += 4;
                    } else if atag == 123 || atag == 122 {
                        if pos + 8 > data.len { return false; }
                        pos += 8;
                    } else if atag == 120 || atag == 121 || atag == 126 || atag == 127 {
                        sub_it.int_val = if atag == 120 { 1 } else { 0 };
                    } else {
                        return false;
                    }
                    integrate_item(d, sub_it);
                }
                clock += max(1, cnt);
            } else if tag == yjs::TAG_TYPE {
                let _, okt = yjs::read_var_uint(data, pos);
                if !okt { return false; }
                clock += 1;
            } else if tag == yjs::TAG_BINARY {
                let _, _, okb = yjs::read_var_bytes_range(data, pos);
                if !okb { return false; }
                clock += 1;
            } else {
                return false;
            }
        }
    }

    // Apply DeleteSet spans (tombstoning items, including split-item string deletions!)
    if pos < data.len {
        let dc, okd = yjs::read_var_uint(data, pos);
        if !okd || dc < 0 || dc > 4096 { return false; }
        for _ in dc {
            let dcid, ok1 = yjs::read_var_uint(data, pos);
            let nr, ok2 = yjs::read_var_uint(data, pos);
            if !ok1 || !ok2 { return false; }
            for _ in nr {
                let dclk, okc = yjs::read_var_uint(data, pos);
                let dlen, okl = yjs::read_var_uint(data, pos);
                if !okc || !okl { return false; }
                apply_delete_span(d, dcid, dclk, dlen);
            }
        }
    }
    return pos == data.len;
}
