// Lossless OOXML DOCX Writeback Engine:
// Mutates targeted paragraph text inside word/document.xml while strictly preserving
// paragraph/run properties (<w:pPr>, <w:rPr>), tracked changes (<w:ins>, <w:del>),
// and leaving every untouched OPC part (styles.xml, numbering.xml, comments.xml,
// headers/footers, media/*) 100% byte-for-byte identical (verified via SHA-256).
namespace ooxml;
import std;
import crypto;
import hex;
import koffice_opc;

root struct LosslessSnapshot {
    name_pool: u8[>..] = [],
    name_offs: i64[>..] = [],
    name_lens: i64[>..] = [],
    hash_pool: u8[>..] = [], // 64-byte hex SHA-256 per part
}

fn part_sha256_hex_append(data: const u8[:], out: u8[>..]&) {
    var st = crypto::sha256_init();
    crypto::sha256_update(st, data);
    let dig = crypto::sha256_final(st);
    hex::encode(out, dig[..]);
}

// Capture a complete cryptographic snapshot of all OPC parts prior to mutation.
fn lossless_snapshot_book(book: const opc::Book&, snap: LosslessSnapshot&) -> i64 {
    snap.name_pool.clear();
    snap.name_offs.clear();
    snap.name_lens.clear();
    snap.hash_pool.clear();
    for i in book.parts.len {
        let p = book.parts[i];
        if p.deleted { continue; }
        let name = opc::name(book, i);
        let data = book.buffer[p.offset..p.offset + p.size];
        let noff = snap.name_pool.len;
        snap.name_pool.append(name);
        snap.name_offs.push(noff);
        snap.name_lens.push(name.len);
        part_sha256_hex_append(data, snap.hash_pool);
    }
    return snap.name_offs.len;
}

// Verify that EVERY part in `before` EXCEPT `allowed_edited_part` is still present
// and byte-for-byte identical (matching SHA-256 digest) in `after`.
fn lossless_verify_untouched_parts(
    before: const LosslessSnapshot&,
    after: const opc::Book&,
    allowed_edited_part: const u8[:]
) -> bool, i64 {
    var verified_identical = 0;
    for i in before.name_offs.len {
        let name = before.name_pool[before.name_offs[i]..before.name_offs[i] + before.name_lens[i]];
        if name == allowed_edited_part { continue; }
        let after_data = opc::read(after, name);
        if opc::index(after, name) < 0 { return false, verified_identical; }
        var h: u8[>..] = [];
        part_sha256_hex_append(after_data, h);
        let expected = before.hash_pool[i * 64..(i + 1) * 64];
        if h[..] != expected { return false, verified_identical; }
        verified_identical++;
    }
    return true, verified_identical;
}

fn xml_escape_docx(src: const u8[:], out: u8[>..]&) {
    for ch in src {
        if ch == '&' { out.append("&amp;"); }
        else if ch == '<' { out.append("&lt;"); }
        else if ch == '>' { out.append("&gt;"); }
        else if ch == '"' { out.append("&quot;"); }
        else { out.push(ch); }
    }
}

// Losslessly replace the visible text of the 1-based paragraph `para_idx_1based` in word/document.xml,
// preserving its opening <w:p ...> attributes, <w:pPr>...</w:pPr>, first run's <w:rPr>...</w:rPr>,
// any tracked-change wrappers (<w:ins>, <w:del>), and every other OPC part untouched.
fn lossless_replace_paragraph_preserve_parts(
    book: opc::Book&,
    para_idx_1based: i64,
    new_text: const u8[:]
) -> bool {
    if para_idx_1based < 1 { return false; }
    var out: u8[>..] = [];
    {
        let dxml = opc::read(book, "word/document.xml");
        if dxml.len == 0 { return false; }

        var pos = 0;
        var cur_p = 0;
        var p_start = -1;
        var p_end = -1;
        while pos < dxml.len {
            let rel = find(dxml[pos..], "<w:p");
            if rel < 0 { break; }
            let s = pos + rel;
            let nxt = if s + 4 < dxml.len { dxml[s + 4] } else { ' ' };
            if nxt != '>' && nxt != ' ' && nxt != '\t' && nxt != '\n' {
                pos = s + 4;
                continue;
            }
            let end_rel = find(dxml[s..], "</w:p>");
            if end_rel < 0 { break; }
            cur_p++;
            if cur_p == para_idx_1based {
                p_start = s;
                p_end = s + end_rel + 6;
                break;
            }
            pos = s + end_rel + 6;
        }
        if p_start < 0 || p_end <= p_start { return false; }

        let p_block = dxml[p_start..p_end];
        let open_gt = find(p_block, ">");
        if open_gt < 0 { return false; }
        let open_tag = p_block[..open_gt + 1];
        let inner = p_block[open_gt + 1..p_block.len - 6];

        // Preserve <w:pPr>...</w:pPr> if present
        let ppr0 = find(inner, "<w:pPr");
        let ppr1 = find(inner, "</w:pPr>");
        let ppr_slice = if ppr0 >= 0 && ppr1 > ppr0 { inner[ppr0..ppr1 + 8] } else { inner[0..0] };

        // Preserve first run's <w:rPr>...</w:rPr> if present
        let rpr0 = find(inner, "<w:rPr");
        let rpr1 = find(inner, "</w:rPr>");
        let rpr_slice = if rpr0 >= 0 && rpr1 > rpr0 { inner[rpr0..rpr1 + 8] } else { inner[0..0] };

        // Preserve any tracked change blocks (<w:ins ...>...</w:ins> and <w:del ...>...</w:del>)
        var tracked: u8[>..] = [];
        var tp = 0;
        while tp < inner.len {
            let i0 = find(inner[tp..], "<w:ins");
            let d0 = find(inner[tp..], "<w:del");
            var next_tag = -1;
            var is_ins = true;
            if i0 >= 0 && (d0 < 0 || i0 < d0) { next_tag = tp + i0; is_ins = true; }
            else if d0 >= 0 { next_tag = tp + d0; is_ins = false; }
            if next_tag < 0 { break; }
            let close_tok = if is_ins { "</w:ins>" } else { "</w:del>" };
            let ce = find(inner[next_tag..], close_tok);
            if ce < 0 { break; }
            tracked.append(inner[next_tag..next_tag + ce + close_tok.len]);
            tp = next_tag + ce + close_tok.len;
        }

        out.append(dxml[..p_start]);
        out.append(open_tag);
        out.append(ppr_slice);
        out.append("<w:r>");
        out.append(rpr_slice);
        out.append("<w:t xml:space=\"preserve\">");
        xml_escape_docx(new_text, out);
        out.append("</w:t></w:r>");
        out.append(tracked[..]);
        out.append("</w:p>");
        out.append(dxml[p_end..]);
    }
    return opc::set_part(book, "word/document.xml", out[..]);
}
