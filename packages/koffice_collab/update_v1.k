// Translate Yjs v1 binary updates to and from the ordered document items.
namespace ycrdt;
import std;
import json;
import dictionary;
import text.unicode;
import koffice_grapheme;
import .crdt;
import .containers;
import .xml_items;
import .yjs_v1;
import .yjs_any;

// Encode delta Yjs v1 UpdateV1 relative to `remote_sv` (all items with clock >= remote_sv[client] + DeleteSet).
fn ydoc_encode_update_v1(d: const YDoc&, remote_sv: const yjs::StateVector&, out: u8[>..]&) -> bool {
    out.clear();
    // Wire order is by descending client, then ascending clock. Sorting
    // once avoids scanning the full item list for every client.
    var order: i64[>..] = [];
    for it,i in d.items {
        if it.clock+it.len_u16 > yjs::sv_get(remote_sv,it.client) { order.push(i); }
    }
    sort(order[..]) { a,b =>
        let left = d.items[a];
        let right = d.items[b];
        left.client > right.client || (left.client == right.client && left.clock < right.clock)
    }
    var clients = 0;
    for index,i in order {
        if i == 0 || d.items[order[i-1]].client != d.items[index].client { clients++; }
    }
    if clients > yjs::MAX_VECTOR_CLIENTS { return false; }
    yjs::write_var_uint(out,clients);
    var start = 0;
    while start < order.len {
        let cid = d.items[order[start]].client;
        let rclk = yjs::sv_get(remote_sv,cid);
        var limit = start+1;
        while limit < order.len && d.items[order[limit]].client == cid { limit++; }
        if limit-start > yjs::MAX_CLIENT_STRUCTS { out.clear(); return false; }
        var groups: i64[>..] = [];
        groups.push(start);
        for i in start+1..limit {
            if !packed_neighbors(d,order[i-1],order[i]) { groups.push(i); }
        }
        yjs::write_var_uint(out,groups.len);
        yjs::write_var_uint(out,cid);
        yjs::write_var_uint(out,max(rclk,d.items[order[start]].clock));
        groups.push(limit);
        for g in groups.len-1 {
            let at = groups[g];
            let stop = groups[g+1];
            var it = d.items[order[at]];
            if !skip_known(d,it,rclk) { out.clear(); return false; }
            if it.tag == yjs::TAG_GC {
                out.push(0);
                yjs::write_var_uint(out,it.len_u16);
                continue;
            }
            // Deleted payloads retain their clock span and integration anchors.
            // Sending the original UTF-8 here exposes removed text to new peers.
            let tag = if it.deleted { yjs::TAG_DELETED } else { it.tag };
            var info: i64 = tag & 31;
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
                if it.parent_client >= 0 {
                    out.push(0);
                    yjs::write_var_uint(out,it.parent_client);
                    yjs::write_var_uint(out,it.parent_clock);
                } else {
                    if it.parent_name.len > 64 { out.clear(); return false; }
                    out.push(1);
                    yjs::write_var_string(out,it.parent_name[..]);
                }
                if it.has_sub { yjs::write_var_string(out,map_key(d,it)); }
            }
            if tag == yjs::TAG_STRING && stop-at > 1 {
                var size = it.val_len;
                for index in order[at+1..stop] { size += d.items[index].val_len; }
                yjs::write_var_uint(out,size);
                out.append(d.val_pool[it.val_off..it.val_off+it.val_len]);
                for index in order[at+1..stop] {
                    let fragment = d.items[index];
                    out.append(d.val_pool[fragment.val_off..fragment.val_off+fragment.val_len]);
                }
            } else if tag == yjs::TAG_STRING || tag == yjs::TAG_FORMAT || tag == yjs::TAG_EMBED {
                if tag == yjs::TAG_FORMAT { yjs::write_var_string(out,map_key(d,it)); }
                yjs::write_var_string(out, d.val_pool[it.val_off..it.val_off + it.val_len]);
            } else if tag == yjs::TAG_ANY {
                yjs::write_var_uint(out,stop-at);
                for index in order[at..stop] {
                    let value = d.items[index];
                    if value.raw_len > 0 {
                        out.append(d.val_pool[value.raw_off..value.raw_off+value.raw_len]);
                    } else if value.any_kind == 125 {
                        if !yjs::write_any_int(value.int_val,out) { out.clear(); return false; }
                    } else {
                        out.push(value.any_kind as! u8);
                        if value.any_kind == 119 {
                            yjs::write_var_string(out,d.val_pool[value.val_off..value.val_off+value.val_len]);
                        }
                    }
                }
            } else if tag == yjs::TAG_TYPE {
                yjs::write_var_uint(out,it.type_kind);
                if it.type_kind == 3 { yjs::write_var_string(out,d.val_pool[it.val_off..it.val_off+it.val_len]); }
            } else if tag == yjs::TAG_DELETED {
                let last = d.items[order[stop-1]];
                yjs::write_var_uint(out,last.clock+last.len_u16-it.clock);
            }
        }
        start = limit;
    }

    // Delete spans are kept in client/clock order and coalesced when
    // applied. Forwarding duplicate updates must leave this set unchanged.
    var clients_with_deletes = 0;
    for span,index in d.deletes {
        if index == 0 || d.deletes[index-1].client != span.client { clients_with_deletes++; }
    }
    if clients_with_deletes > yjs::MAX_VECTOR_CLIENTS { out.clear(); return false; }
    yjs::write_var_uint(out,clients_with_deletes);
    // Yrs writes its DeleteSet in ascending client order. The in-memory
    // spans use descending clients and ascending clocks within each group.
    var end = d.deletes.len;
    while end > 0 {
        let cid = d.deletes[end-1].client;
        var first = end-1;
        while first > 0 && d.deletes[first-1].client == cid { first--; }
        yjs::write_var_uint(out,cid);
        yjs::write_var_uint(out,end-first);
        for j in first..end {
            yjs::write_var_uint(out,d.deletes[j].clock);
            yjs::write_var_uint(out,d.deletes[j].len);
        }
        end = first;
    }
    return true;
}

// Consecutive text, deleted spans and ContentAny array items share a
// wire struct only when the next origin and right anchor are implicit.
fn packed_neighbors(d: const YDoc&, left: i64, right: i64) -> bool {
    if left+1 != right { return false; }
    let a = d.items[left];
    let b = d.items[right];
    if a.deleted != b.deleted || a.tag == yjs::TAG_GC || b.tag == yjs::TAG_GC { return false; }
    if !a.deleted && (a.tag != b.tag || (a.tag != yjs::TAG_STRING && a.tag != yjs::TAG_ANY)) { return false; }
    return !a.has_sub && !b.has_sub && a.client == b.client && b.clock == a.clock+a.len_u16 &&
           b.has_origin && b.origin_client == a.client && b.origin_clock == b.clock-1 &&
           b.has_right == a.has_right && (!a.has_right ||
               (b.right_client == a.right_client && b.right_clock == a.right_clock)) && same_branch(d,a,b);
}

// A complete snapshot can coalesce a string already partly known to
// its recipient. Delta encoding and snapshot merging need the same suffix.
fn skip_known(d: const YDoc&, it: YItem&, known: i64) -> bool {
    if it.clock >= known { return true; }
    let skip = known-it.clock;
    if skip >= it.len_u16 { return false; }
    if !it.deleted && it.tag == yjs::TAG_STRING {
        let cut = grapheme::utf16_to_byte_offset(d.val_pool[it.val_off..it.val_off+it.val_len],skip);
        if cut < 0 { return false; }
        it.val_off += cut;
        it.val_len -= cut;
    }
    it.len_u16 -= skip;
    it.clock = known;
    it.has_origin = true;
    it.origin_client = it.client;
    it.origin_clock = known-1;
    return true;
}

// Wire order groups clients by ID, not by dependency. An item with an
// origin omits its parent on the wire, even when that origin is a tombstone.
fn integrate_decoded(d: YDoc&, item: YItem, fresh_key: bool = false) -> i64, i64 {
    var it = item;
    var anchor = -1;
    if it.has_origin {
        anchor = item_index(d,it.origin_client,it.origin_clock);
        if anchor < 0 { return it.origin_client,it.origin_clock; }
    }
    if it.has_right {
        let right = item_index(d,it.right_client,it.right_clock);
        if right < 0 { return it.right_client,it.right_clock; }
        if anchor >= 0 && !same_branch(d,d.items[anchor],d.items[right]) { return -2,0; }
        if anchor < 0 { anchor = right; }
    }
    if anchor >= 0 {
        let prior = d.items[anchor];
        it.parent_name = prior.parent_name;
        it.parent_client = prior.parent_client;
        it.parent_clock = prior.parent_clock;
        it.has_sub = prior.has_sub;
        if it.has_sub {
            it.parent_sub = prior.parent_sub;
            it.key_off = prior.key_off;
            it.key_len = prior.key_len;
        }
    } else if it.parent_client >= 0 {
        let parent = item_index(d,it.parent_client,it.parent_clock);
        if parent < 0 { return it.parent_client,it.parent_clock; }
        if d.items[parent].tag != yjs::TAG_TYPE && !d.items[parent].deleted { return -2,0; }
    }
    // queue_item skipped the known prefix, and the pending resolver
    // rechecks duplicate clocks before trying a deferred insertion.
    integrate_new(d,it,fresh_key);
    return -1,0;
}

root struct DecodeState {
    pending: YItem[>..] = [],
    keys: dictionary<u64,i64> = dictionary<u64,i64> { .. },
    repeated_keys: bool = false,
}

fn key_hash(d: const YDoc&, it: YItem) -> u64 {
    return hash(map_key(d,it)) ^ hash(it.parent_name[..]) ^ hash(it.parent_client) ^ hash(it.parent_clock);
}

fn queue_item(d: YDoc&, source: YItem, known: i64, state: DecodeState&) -> bool {
    if source.clock+source.len_u16 <= known { return true; }
    var it = source;
    if !skip_known(d,it,known) { return false; }
    // Only a previously unseen map entry has no competing placement.
    // A hash collision takes the normal path with exact key comparisons.
    let fresh = it.has_sub && !it.has_origin && !it.has_right && insert(state.keys,key_hash(d,it),1);
    if it.has_sub && !fresh { state.repeated_keys = true; }
    let missing,_ = integrate_decoded(d,it,fresh);
    if missing >= 0 { state.pending.push(it); }
    return missing != -2;
}

// Each Y.Map entry selects the last item in its integrated branch, even
// if that item has since been deleted. Peers writing the same key cannot
// include the concurrent loser in either of their own DeleteSets.
fn resolve_map_writes(d: YDoc&, state: DecodeState&) -> bool {
    clear(state.keys);
    var i = d.items.len;
    while i > 0 {
        i--;
        let it = d.items[i];
        if !it.has_sub { continue; }
        let latest = get_or_insert(state.keys,key_hash(d,it),i);
        if latest == i || it.deleted { continue; }
        if !same_branch(d,it,d.items[latest]) {
            // Distinct keys can share a hash. Only exact matches suppress a value.
            var equal = false;
            for j in i+1..d.items.len {
                if same_branch(d,it,d.items[j]) { equal = true; break; }
            }
            if !equal { continue; }
        }
        if it.tag == yjs::TAG_TYPE {
            if !delete_shared_type(d,child(it)) { return false; }
        } else {
            d.items[i].deleted = true;
            record_delete(d,it.client,it.clock,it.len_u16);
        }
        d.items[i].superseded = true;
    }
    return true;
}

// Resolve forward references iteratively. Each item waits on at most two
// anchors. Missing or cyclic anchors cannot be persisted as detached text.
fn resolve_pending(d: YDoc&, pending: const YItem[:]) -> bool {
    var stack: i64[>..] = [];
    for i in pending.len {
        stack.push(i);
        while stack.len > 0 {
            let item = pending[stack[stack.len-1]];
            if ydoc_has_item(d,item.client,item.clock) { stack.pop(); continue; }
            let client,clock = integrate_decoded(d,item);
            if client == -2 { return false; }
            if client < 0 { stack.pop(); continue; }
            if stack.len >= pending.len { return false; }
            var next = -1;
            for anchor,j in pending {
                if anchor.client == client && clock >= anchor.clock && clock < anchor.clock+anchor.len_u16 {
                    next = j;
                    break;
                }
            }
            if next < 0 { return false; }
            stack.push(next);
        }
    }
    return true;
}

// Decode any standard Yjs v1 UpdateV1 (including Rust Yrs & Browser Yjs updates) directly into YDoc!
fn ydoc_apply_update_v1(d: YDoc&, data: const u8[:], strict: bool = false) -> bool {
    if data.len < 2 { return false; }
    var pos = 0;
    let num_clients, ok_nc = yjs::read_var_uint(data, pos);
    if !ok_nc || num_clients < 0 || num_clients > yjs::MAX_VECTOR_CLIENTS { return false; }

    var state = DecodeState { .. };
    if num_clients > 0 {
        for it in d.items {
            if it.has_sub { insert(state.keys,key_hash(d,it),1); }
        }
    }
    for _ in num_clients {
        let num_structs, ok_ns = yjs::read_var_uint(data, pos);
        let cid, ok_cid = yjs::read_var_uint(data, pos);
        var clock, ok_clk = yjs::read_var_uint(data, pos);
        if !ok_ns || !ok_cid || !ok_clk || num_structs < 0 || num_structs > yjs::MAX_CLIENT_STRUCTS { return false; }

        // A session must never acknowledge a gap that the compact YDoc
        // cannot retain, or truncate a parent/key while re-encoding it.
        let known = ydoc_clock(d,cid);
        if strict && (cid > yjs::MAX_CLIENT_ID || clock > known || num_structs == 0) { return false; }
        var expanded = num_structs;
        for _ in num_structs {
            if pos >= data.len { return false; }
            let info: i64 = data[pos];
            pos++;
            let tag = info & 31;
            if strict && tag != yjs::TAG_DELETED && tag != yjs::TAG_STRING &&
               tag != yjs::TAG_ANY && tag != yjs::TAG_TYPE && tag != yjs::TAG_GC &&
               tag != yjs::TAG_FORMAT && tag != yjs::TAG_EMBED { return false; }
            if tag == yjs::TAG_GC || tag == 10 {
                let length,ok = yjs::read_var_uint(data,pos);
                if !ok || length < 1 || length > 4294967295-clock || info != tag { return false; }
                // Compacted children have no parent or payload. They still
                // occupy clock space and must survive snapshot forwarding.
                if tag == yjs::TAG_GC {
                    let first = max(clock,known);
                    if first < clock+length {
                        d.items.push(YItem { client:cid,clock:first,len_u16:clock+length-first,
                            tag:yjs::TAG_GC,deleted:true,.. });
                    }
                }
                clock += length;
                continue;
            }
            let has_o = (info & 0x80) != 0;
            let has_r = (info & 0x40) != 0;
            let has_sub = (info & 0x20) != 0;
            var it = YItem { client: cid, clock: clock, has_origin: has_o, has_right: has_r, has_sub: has_sub, tag: tag, .. };
            if has_o {
                let oc, ok1 = yjs::read_var_uint(data, pos);
                let oclk, ok2 = yjs::read_var_uint(data, pos);
                if !ok1 || !ok2 || (strict && (oc > yjs::MAX_CLIENT_ID || oclk > 4294967295)) { return false; }
                it.origin_client = oc; it.origin_clock = oclk;
            }
            if has_r {
                let rc, ok1 = yjs::read_var_uint(data, pos);
                let rclk, ok2 = yjs::read_var_uint(data, pos);
                if !ok1 || !ok2 || (strict && (rc > yjs::MAX_CLIENT_ID || rclk > 4294967295)) { return false; }
                it.right_client = rc; it.right_clock = rclk;
            }
            if !has_o && !has_r {
                if pos >= data.len { return false; }
                let pinfo = data[pos];
                pos++;
                if pinfo == 1 {
                    let off, len, okp = yjs::read_var_bytes_range(data, pos);
                    if !okp || len > 64 || !unicode::valid_utf8(data[off..off+len]) { return false; }
                    it.parent_name.append(data[off..off+len]);
                } else if pinfo == 0 {
                    let pc,ok1 = yjs::read_var_uint(data,pos);
                    let pclock,ok2 = yjs::read_var_uint(data,pos);
                    if !ok1 || !ok2 || pc > yjs::MAX_CLIENT_ID || pclock > 4294967295 { return false; }
                    it.parent_client = pc;
                    it.parent_clock = pclock;
                } else { return false; }
                if has_sub {
                    let off,len,oks = yjs::read_var_bytes_range(data,pos);
                    if !oks || !unicode::valid_utf8(data[off..off+len]) { return false; }
                    set_key(d,it,data[off..off+len]);
                }
            }

            if tag == yjs::TAG_DELETED {
                let dlen, okd = yjs::read_var_uint(data, pos);
                if !okd || (strict && (dlen < 1 || dlen > 4294967295 - clock)) { return false; }
                it.len_u16 = max(1, dlen);
                it.deleted = true;
                clock += it.len_u16;
                if !queue_item(d,it,known,state) { return false; }
            } else if tag == yjs::TAG_STRING {
                let off, len, oks = yjs::read_var_bytes_range(data, pos);
                if !oks { return false; }
                let s = data[off..off + len];
                if strict && (len == 0 || !unicode::valid_utf8(s)) { return false; }
                let voff = d.val_pool.len;
                d.val_pool.append(s);
                it.val_off = voff; it.val_len = len;
                it.len_u16 = max(1, grapheme::utf16_len(s));
                clock += it.len_u16;
                if !queue_item(d,it,known,state) { return false; }
            } else if tag == yjs::TAG_ANY {
                let cnt, okc = yjs::read_var_uint(data, pos);
                // One ContentAny struct may contain many array entries. Each
                // value becomes an addressable clock in our next snapshot.
                if !okc || cnt < 1 || cnt > yjs::MAX_CLIENT_STRUCTS-expanded+1 { return false; }
                expanded += cnt-1;
                for ai in cnt {
                    var sub_it = it;
                    sub_it.clock = clock+ai;
                    if ai > 0 {
                        sub_it.has_origin = true;
                        sub_it.origin_client = cid;
                        sub_it.origin_clock = sub_it.clock-1;
                    }
                    if !decode_any(d,sub_it,data,pos) || !queue_item(d,sub_it,known,state) { return false; }
                }
                clock += max(1,cnt);
            } else if tag == yjs::TAG_TYPE {
                let kind,okt = yjs::read_var_uint(data,pos);
                if !okt || kind < 0 || kind > 6 || kind == 5 { return false; }
                it.type_kind = kind;
                if kind == 3 {
                    let off,len,ok = yjs::read_var_bytes_range(data,pos);
                    if !ok || len == 0 || !unicode::valid_utf8(data[off..off+len]) { return false; }
                    it.val_off = d.val_pool.len;
                    it.val_len = len;
                    d.val_pool.append(data[off..off+len]);
                }
                if !queue_item(d,it,known,state) { return false; }
                clock++;
            } else if tag == yjs::TAG_FORMAT || tag == yjs::TAG_EMBED {
                if has_sub { return false; }
                if tag == yjs::TAG_FORMAT {
                    let key,size,valid = yjs::read_var_bytes_range(data,pos);
                    if !valid || !unicode::valid_utf8(data[key..key+size]) { return false; }
                    set_key(d,it,data[key..key+size]);
                    it.has_sub = false;
                }
                let off,len,ok = yjs::read_var_bytes_range(data,pos);
                if !ok || !unicode::valid_utf8(data[off..off+len]) { return false; }
                var value = json::reader(data[off..off+len]);
                json::skip(value);
                if !json::finish(value) { return false; }
                it.val_off = d.val_pool.len;
                it.val_len = len;
                d.val_pool.append(data[off..off+len]);
                if !queue_item(d,it,known,state) { return false; }
                clock++;
            } else if tag == yjs::TAG_BINARY {
                let _, _, okb = yjs::read_var_bytes_range(data, pos);
                if !okb { return false; }
                clock += 1;
            } else {
                return false;
            }
            if strict && clock > 4294967295 { return false; }
        }
    }

    if !resolve_pending(d,state.pending[..]) { return false; }
    if strict && pos == data.len { return false; }
    // Apply DeleteSet spans (tombstoning items, including split-item string deletions!)
    if pos < data.len {
        let dc, okd = yjs::read_var_uint(data, pos);
        if !okd || dc < 0 || dc > yjs::MAX_VECTOR_CLIENTS { return false; }
        for _ in dc {
            let dcid, ok1 = yjs::read_var_uint(data, pos);
            let nr, ok2 = yjs::read_var_uint(data, pos);
            if !ok1 || !ok2 { return false; }
            for _ in nr {
                let dclk, okc = yjs::read_var_uint(data, pos);
                let dlen, okl = yjs::read_var_uint(data, pos);
                if !okc || !okl || (strict && (dcid > yjs::MAX_CLIENT_ID || dlen < 1 || dlen > 4294967295 - dclk)) { return false; }
                apply_delete_span(d, dcid, dclk, dlen);
            }
        }
    }
    return pos == data.len && (!state.repeated_keys || resolve_map_writes(d,state));
}
