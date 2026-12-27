// Full Pure-K Yjs v1 CRDT Document Engine (YATA Item List, Real DeleteSet Tombstoning,
// Delta State Encoding, and Canonical `aster.office.collaboration` v1 5-Format Bootstrap).
// The replica adapter accepts the Yjs v1 item types it can persist and resend.
namespace ycrdt;
import std;
import text.unicode;
import koffice_policy;
import koffice_grapheme;
import .yjs_v1;
import .containers;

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
    parent_name: u8[..96] = "",
    parent_client: i64 = -1,
    parent_clock: i64 = 0,
    key_off: i64 = 0,
    key_len: i64 = 0,
    raw_off: i64 = 0,
    raw_len: i64 = 0,
    type_kind: i64 = -1,
    parent_sub: u8[..64] = "",
    has_sub: bool = false,
    tag: i64 = yjs::TAG_STRING,
    any_kind: i64 = 0,         // 119=str, 125=int, 120=true, 121=false
    int_val: i64 = 0,
    val_off: i64 = 0,
    val_len: i64 = 0,
    deleted: bool = false,
    superseded: bool = false,
}

struct DelSpan {
    client: i64 = 0,
    clock: i64 = 0,
    len: i64 = 1,
}

root struct YDoc {
    client_id: i64 = 1,
    items: YItem[>..] = [],     // Ordered YATA sequence per parent
    last_insert: i64 = -1,
    val_pool: u8[>..] = [],
    deletes: DelSpan[>..] = [],
}

fn ydoc_init(d: YDoc&, client_id: i64) {
    d.client_id = if client_id > 0 { client_id } else { 1 };
    d.items.clear();
    d.last_insert = -1;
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

fn item_index(d: const YDoc&, client: i64, clock: i64) -> i64 {
    // Consecutive Y.Array clocks often precede another map in the
    // item list. Cuts can move the index, so confirm the ID on every hit.
    let recent = d.last_insert;
    if recent >= 0 && recent < d.items.len {
        let item = d.items[recent];
        if item.client == client && clock >= item.clock && clock < item.clock+item.len_u16 { return recent; }
    }
    for it,i in d.items {
        if it.client == client && clock >= it.clock && clock < it.clock + it.len_u16 {
            return i;
        }
    }
    return -1;
}

fn ydoc_has_item(d: const YDoc&, client: i64, clock: i64) -> bool {
    return item_index(d,client,clock) >= 0;
}

// A remote anchor may point into a string or into an already deleted span.
// Both have UTF-16 clocks. Only a live payload needs a byte offset.
fn split_item_at(d: YDoc&, idx: i64, cut_u16: i64) -> bool {
    if idx < 0 || idx >= d.items.len { return false; }
    let it = d.items[idx];
    if cut_u16 <= 0 || cut_u16 >= it.len_u16 { return false; }
    var bcut = 0;
    if it.tag == yjs::TAG_STRING {
        let s = d.val_pool[it.val_off..it.val_off + it.val_len];
        bcut = grapheme::utf16_to_byte_offset(s,cut_u16);
        if bcut < 0 || bcut > it.val_len { return false; }
    } else if it.tag != yjs::TAG_DELETED { return false; }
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

// Resolve concurrent insertions between the same two YATA anchors. The
// vector already orders the scanned items, so two index boundaries suffice:
// origins before first are outside this gap, origins before insert belong to
// an earlier writer whose subsequent keystrokes must stay together.
fn insertion_index(d: YDoc&, it: YItem) -> i64 {
    var first = 0;
    if it.has_origin {
        let index = item_index(d,it.origin_client,it.origin_clock);
        if index < 0 { return d.items.len; }
        let cut = it.origin_clock-d.items[index].clock+1;
        if cut < d.items[index].len_u16 { split_item_at(d,index,cut); }
        first = index+1;
    }
    var end = d.items.len;
    if it.has_right {
        let index = item_index(d,it.right_client,it.right_clock);
        if index >= 0 {
            end = index;
            let cut = it.right_clock-d.items[index].clock;
            if cut > 0 && split_item_at(d,index,cut) { end++; }
        }
    }
    if !it.has_origin {
        while first < end {
            let p = d.items[first];
            if same_branch(d,p,it) { break; }
            first++;
        }
    }
    var insert = first;
    for i in first..end {
        let p = d.items[i];
        if !same_branch(d,p,it) { continue; }
        let same_start = p.has_origin == it.has_origin &&
            (!p.has_origin || (p.origin_client == it.origin_client && p.origin_clock == it.origin_clock));
        if same_start {
            if p.client < it.client { insert = i+1; }
            else if p.has_right == it.has_right &&
                    (!p.has_right || (p.right_client == it.right_client && p.right_clock == it.right_clock)) { break; }
        } else {
            if !p.has_origin { break; }
            let predecessor = item_index(d,p.origin_client,p.origin_clock);
            if predecessor < first || predecessor >= i { break; }
            if predecessor < insert { insert = i+1; }
        }
    }
    return insert;
}

fn integrate_item(d: YDoc&, it: YItem) {
    if ydoc_has_item(d,it.client,it.clock) { return; }
    integrate_new(d,it,false);
}

fn integrate_new(d: YDoc&, it: YItem, append: bool) {
    let ins = if append { d.items.len } else { insertion_index(d,it) };
    d.items.push(it);
    var k = d.items.len-1;
    while k > ins {
        d.items[k] = d.items[k-1];
        k--;
    }
    d.items[ins] = it;
    d.last_insert = ins;
    if it.deleted || d.deletes.len == 0 { return; }
    // A DeleteSet can arrive before the text and cover only its middle.
    // Each cut leaves the next live suffix immediately after the tombstone.
    var part = ins;
    var i = first_delete(d,it.client,it.clock);
    while i < d.deletes.len {
        let span = d.deletes[i];
        if span.client != it.client || span.clock >= it.clock+it.len_u16 { break; }
        if span.clock+span.len > it.clock {
            part = delete_item_range(d,part,span.clock,span.clock+span.len);
        }
        i++;
    }
}

fn first_delete(d: const YDoc&, client: i64, start: i64) -> i64 {
    var index = 0;
    var upper = d.deletes.len;
    while index < upper {
        let mid = index+(upper-index)/2;
        let s = d.deletes[mid];
        if s.client > client || (s.client == client && s.clock+s.len < start) { index = mid+1; }
        else { upper = mid; }
    }
    return index;
}

// DeleteSet is a union of half-open clock intervals, not an event log.
// Clients sort descending and spans sort ascending within each client.
fn record_delete(d: YDoc&, client: i64, clock: i64, length: i64) {
    var start = clock;
    var end = clock+length;
    let index = first_delete(d,client,start);
    var next = index;
    while next < d.deletes.len {
        let span = d.deletes[next];
        if span.client != client || span.clock > end { break; }
        start = min(start,span.clock);
        end = max(end,span.clock+span.len);
        next++;
    }
    let merged = DelSpan { client:client,clock:start,len:end-start };
    if index == next {
        d.deletes.push(merged);
        var i = d.deletes.len-1;
        while i > index { d.deletes[i] = d.deletes[i-1]; i--; }
    } else if next > index+1 {
        let removed = next-index-1;
        for i in next..d.deletes.len { d.deletes[i-removed] = d.deletes[i]; }
        for _ in removed { d.deletes.pop(); }
    }
    d.deletes[index] = merged;
}

fn deleted_clocks(d: const YDoc&) -> i64 {
    var count = 0;
    for span in d.deletes { count += span.len; }
    return count;
}

fn apply_delete_span(d: YDoc&, client: i64, dclock: i64, dlen: i64) {
    if !policy::yjs_deleteset_span_valid(dclock, dlen) { return; }
    record_delete(d,client,dclock,dlen);
    let dend = dclock + dlen;
    var i = 0;
    while i < d.items.len {
        let it = d.items[i];
        if it.client != client || it.deleted { i++; continue; }
        let iend = it.clock + it.len_u16;
        if dend <= it.clock || dclock >= iend { i++; continue; }

        i = delete_item_range(d,i,dclock,dend);
    }
}

// Keep the predecessor clock on both pieces after a cut. Treating
// the suffix as a new root insertion changes its order in Yrs.
fn delete_item_range(d: YDoc&, index: i64, start: i64, end: i64) -> i64 {
    let it = d.items[index];
    var i = index;
    if end < it.clock+it.len_u16 && !split_item_at(d,i,end-it.clock) { return i+1; }
    if start > it.clock {
        if !split_item_at(d,i,start-it.clock) { return i+1; }
        i++;
    }
    d.items[i].deleted = true;
    return i+1;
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
    if root_name.len > 96 { return; }
    var parent = Container { .. };
    parent.name.append(root_name);
    text_splice(d,parent,del_start_u16,del_len_u16,ins_text);
}

fn text_splice(d: YDoc&, parent: Container, del_start_u16: i64, del_len_u16: i64,
               ins_text: const u8[:], xml: bool = false) -> bool {
    if del_start_u16 < 0 || del_len_u16 < 0 || del_start_u16 > 4294967295-del_len_u16 { return false; }
    var has_o = false; var oc: i64 = 0; var oclk: i64 = 0;
    var has_r = false; var rc: i64 = 0; var rclk: i64 = 0;
    var cur_u16: i64 = 0;
    var del_spans: DelSpan[>..] = [];
    let del_end_u16 = del_start_u16 + del_len_u16;
    let right_at = if xml { del_start_u16 } else { del_end_u16 };

    for it in d.items {
        if !belongs(it,parent) { continue; }
        if it.deleted {
            // Y.Text inserts after a removed range and skips any tombstones
            // already between the two surviving characters.
            if !xml && cur_u16 == right_at {
                has_o = true; oc = it.client; oclk = it.clock + it.len_u16 - 1;
            }
            continue;
        }
        if xml && it.tag == yjs::TAG_FORMAT {
            // Format markers occupy clocks but no UTF-16 units. Replacement
            // takes the first deleted character's marks. Typing at a span
            // boundary keeps the preceding character's marks.
            if cur_u16 == del_start_u16 {
                if del_len_u16 > 0 || cur_u16 == 0 {
                    has_o = true; oc = it.client; oclk = it.clock;
                } else if !has_r {
                    has_r = true; rc = it.client; rclk = it.clock;
                }
            }
            continue;
        }
        if it.has_sub || it.tag != yjs::TAG_STRING { return false; }
        let it_start = cur_u16;
        let it_end = cur_u16 + it.len_u16;
        if right_at > it_start && right_at <= it_end {
            if right_at < it_end && grapheme::utf16_to_byte_offset(
                d.val_pool[it.val_off..it.val_off+it.val_len],right_at-it_start) < 0 { return false; }
            has_o = true; oc = it.client; oclk = it.clock + (right_at - 1 - it_start);
        }
        if !has_r && right_at >= it_start && right_at < it_end {
            has_r = true; rc = it.client; rclk = it.clock + (right_at - it_start);
        }
        // Compute overlap with [del_start_u16, del_end_u16)
        let ov0 = max(it_start, del_start_u16);
        let ov1 = min(it_end, del_end_u16);
        if ov1 > ov0 {
            let txt = d.val_pool[it.val_off..it.val_off+it.val_len];
            if (ov0 > it_start && grapheme::utf16_to_byte_offset(txt,ov0-it_start) < 0) ||
               (ov1 < it_end && grapheme::utf16_to_byte_offset(txt,ov1-it_start) < 0) { return false; }
            del_spans.push(DelSpan { client: it.client, clock: it.clock + (ov0 - it_start), len: ov1 - ov0 });
        }
        cur_u16 = it_end;
    }

    if del_end_u16 > cur_u16 { return false; }
    if ins_text.len > 0 {
        let clk = ydoc_clock(d, d.client_id);
        let u16_len = grapheme::utf16_len(ins_text);
        let voff = d.val_pool.len;
        d.val_pool.append(ins_text);
        var item = YItem {
            client: d.client_id, clock: clk, len_u16: max(1, u16_len),
            has_origin: has_o, origin_client: oc, origin_clock: oclk,
            has_right: has_r, right_client: rc, right_clock: rclk,
            parent_name:parent.name,parent_client:parent.client,parent_clock:parent.clock,
            tag: yjs::TAG_STRING, val_off: voff, val_len: ins_text.len, ..
        };
        integrate_item(d, item);
    }

    for sp in del_spans { apply_delete_span(d, sp.client, sp.clock, sp.len); }
    return true;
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
