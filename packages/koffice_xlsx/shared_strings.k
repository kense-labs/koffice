// Enterprise OOXML Spreadsheet Shared String Table (xl/sharedStrings.xml) & Styles (xl/styles.xml).
// Pure Layer 1 (zero host I/O), guarded by Z3-verified bounds contracts.
namespace xlsx_ops;
import std;
import fmt;
import koffice_policy;
import koffice_opc;

root struct SharedStringTable {
    pool: u8[>..] = [],
    offs: i64[>..] = [],
    lens: i64[>..] = [],
}

fn sst_unescape_append(src: const u8[:], out: u8[>..]&) {
    var i = 0;
    while i < src.len {
        if src[i] == '&' {
            if i + 5 <= src.len && src[i..i + 5] == "&amp;" { out.push('&'); i += 5; continue; }
            if i + 4 <= src.len && src[i..i + 4] == "&lt;" { out.push('<'); i += 4; continue; }
            if i + 4 <= src.len && src[i..i + 4] == "&gt;" { out.push('>'); i += 4; continue; }
            if i + 6 <= src.len && src[i..i + 6] == "&quot;" { out.push('"'); i += 6; continue; }
            if i + 6 <= src.len && src[i..i + 6] == "&apos;" { out.push('\''); i += 6; continue; }
        }
        out.push(src[i]);
        i++;
    }
}

fn sst_escape_append(src: const u8[:], out: u8[>..]&) {
    for ch in src {
        if ch == '&' { out.append("&amp;"); }
        else if ch == '<' { out.append("&lt;"); }
        else if ch == '>' { out.append("&gt;"); }
        else if ch == '"' { out.append("&quot;"); }
        else if ch == '\'' { out.append("&apos;"); }
        else { out.push(ch); }
    }
}

// Parse xl/sharedStrings.xml supporting both plain <si><t>...</t></si> and rich <si><r><t>...</t></r>...</si>.
fn sst_parse(book: const opc::Book&, sst: SharedStringTable&) -> i64 {
    sst.pool.clear();
    sst.offs.clear();
    sst.lens.clear();
    let xml = opc::read(book, "xl/sharedStrings.xml");
    if xml.len == 0 { return 0; }
    var pos = 0;
    while pos < xml.len {
        let s0 = find(xml[pos..], "<si");
        if s0 < 0 { break; }
        let start = pos + s0;
        let gt = find(xml[start..], ">");
        if gt < 0 { break; }
        let self_close = gt >= 1 && xml[start + gt - 1] == '/';
        let off = sst.pool.len;
        if self_close {
            sst.offs.push(off);
            sst.lens.push(0);
            pos = start + gt + 1;
            continue;
        }
        let body_start = start + gt + 1;
        let si_end = find(xml[body_start..], "</si>");
        if si_end < 0 { break; }
        let body = xml[body_start..body_start + si_end];
        var tp = 0;
        while tp < body.len {
            let t0 = find(body[tp..], "<t");
            if t0 < 0 { break; }
            let ts = tp + t0;
            // Ensure tag is <t> or <t ...>, not <tbl>
            let nxt = if ts + 2 < body.len { body[ts + 2] } else { ' ' };
            if nxt != '>' && nxt != ' ' && nxt != '/' && nxt != '\t' && nxt != '\n' {
                tp = ts + 2;
                continue;
            }
            let tgt = find(body[ts..], ">");
            if tgt < 0 { break; }
            if tgt >= 1 && body[ts + tgt - 1] == '/' {
                tp = ts + tgt + 1;
                continue;
            }
            let tend = find(body[ts + tgt + 1..], "</t>");
            if tend < 0 { break; }
            sst_unescape_append(body[ts + tgt + 1..ts + tgt + 1 + tend], sst.pool);
            tp = ts + tgt + 1 + tend + 4;
        }
        sst.offs.push(off);
        sst.lens.push(sst.pool.len - off);
        pos = body_start + si_end + 5;
    }
    return sst.offs.len;
}

// Bounds-checked lookup into SharedStringTable guarded by Z3 contract.
fn sst_get(sst: const SharedStringTable&, idx: i64) -> const u8[:], bool {
    if !policy::shared_string_idx_valid(idx, sst.offs.len) {
        return "", false;
    }
    let off = sst.offs[idx];
    let len = sst.lens[idx];
    return sst.pool[off..off + len], true;
}

// Intern a string into SharedStringTable (deduplicating existing entries), returning its 0-based index.
fn sst_intern(sst: SharedStringTable&, text: const u8[:]) -> i64 {
    for i in sst.offs.len {
        let off = sst.offs[i];
        let len = sst.lens[i];
        if sst.pool[off..off + len] == text { return i; }
    }
    let off = sst.pool.len;
    sst.pool.append(text);
    let idx = sst.offs.len;
    sst.offs.push(off);
    sst.lens.push(text.len);
    return idx;
}

// Serialize SharedStringTable back into xl/sharedStrings.xml inside OPC Book.
fn sst_write_to_book(book: opc::Book&, sst: const SharedStringTable&) -> bool {
    var out: u8[>..] = [];
    out.append("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>");
    out.append("<sst xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" count=\"");
    format(out, sst.offs.len);
    out.append("\" uniqueCount=\"");
    format(out, sst.offs.len);
    out.append("\">");
    for i in sst.offs.len {
        let off = sst.offs[i];
        let len = sst.lens[i];
        let s = sst.pool[off..off + len];
        let need_preserve = s.len > 0 && (s[0] == ' ' || s[s.len - 1] == ' ');
        if need_preserve {
            out.append("<si><t xml:space=\"preserve\">");
        } else {
            out.append("<si><t>");
        }
        sst_escape_append(s, out);
        out.append("</t></si>");
    }
    out.append("</sst>");
    return opc::set_part(book, "xl/sharedStrings.xml", out[..]);
}

// --- Workbook Styles (xl/styles.xml: numFmts + cellXfs) ---

root struct WorkbookStyles {
    custom_fmt_ids: i64[>..] = [],
    custom_fmt_pool: u8[>..] = [],
    custom_fmt_offs: i64[>..] = [],
    custom_fmt_lens: i64[>..] = [],
    xf_num_fmt_ids: i64[>..] = [],
    xf_font_ids: i64[>..] = [],
    xf_fill_ids: i64[>..] = [],
}

fn styles_attr(tag: const u8[:], key: const u8[:]) -> const u8[:] {
    var pat: u8[..48] = "";
    pat.append(key);
    pat.append("=\"");
    let p = find(tag, pat[..]);
    if p < 0 { return ""; }
    let s = p + pat.len;
    let e = find(tag[s..], "\"");
    if e < 0 { return ""; }
    return tag[s..s + e];
}

// Parse <numFmts> and <cellXfs> from xl/styles.xml.
fn styles_parse(book: const opc::Book&, st: WorkbookStyles&) -> i64 {
    st.custom_fmt_ids.clear();
    st.custom_fmt_pool.clear();
    st.custom_fmt_offs.clear();
    st.custom_fmt_lens.clear();
    st.xf_num_fmt_ids.clear();
    st.xf_font_ids.clear();
    st.xf_fill_ids.clear();
    let xml = opc::read(book, "xl/styles.xml");
    if xml.len == 0 { return 0; }

    // 1. Custom <numFmt numFmtId="164" formatCode="$#,##0.00"/>
    let nf0 = find(xml, "<numFmts");
    let nf1 = find(xml, "</numFmts>");
    if nf0 >= 0 && nf1 > nf0 {
        let blk = xml[nf0..nf1];
        var p = 0;
        while p < blk.len {
            let i0 = find(blk[p..], "<numFmt ");
            if i0 < 0 { break; }
            let s = p + i0;
            let gt = find(blk[s..], ">");
            if gt < 0 { break; }
            let tag = blk[s..s + gt + 1];
            let fid, ok = parse_int(styles_attr(tag, "numFmtId"));
            let code = styles_attr(tag, "formatCode");
            if ok && code.len > 0 {
                st.custom_fmt_ids.push(fid);
                let off = st.custom_fmt_pool.len;
                sst_unescape_append(code, st.custom_fmt_pool);
                st.custom_fmt_offs.push(off);
                st.custom_fmt_lens.push(st.custom_fmt_pool.len - off);
            }
            p = s + gt + 1;
        }
    }

    // 2. <cellXfs><xf numFmtId="..." fontId="..." fillId="..."/>...</cellXfs>
    let cx0 = find(xml, "<cellXfs");
    let cx1 = find(xml, "</cellXfs>");
    if cx0 >= 0 && cx1 > cx0 {
        let blk = xml[cx0..cx1];
        var p = 0;
        while p < blk.len {
            let i0 = find(blk[p..], "<xf");
            if i0 < 0 { break; }
            let s = p + i0;
            let gt = find(blk[s..], ">");
            if gt < 0 { break; }
            let tag = blk[s..s + gt + 1];
            let nfid, ok1 = parse_int(styles_attr(tag, "numFmtId"));
            let fnid, ok2 = parse_int(styles_attr(tag, "fontId"));
            let flid, ok3 = parse_int(styles_attr(tag, "fillId"));
            st.xf_num_fmt_ids.push(if ok1 { nfid } else { 0 });
            st.xf_font_ids.push(if ok2 { fnid } else { 0 });
            st.xf_fill_ids.push(if ok3 { flid } else { 0 });
            p = s + gt + 1;
        }
    }
    return st.xf_num_fmt_ids.len;
}

fn styles_lookup_code(st: const WorkbookStyles&, num_fmt_id: i64) -> const u8[:] {
    for i in st.custom_fmt_ids.len {
        if st.custom_fmt_ids[i] == num_fmt_id {
            let off = st.custom_fmt_offs[i];
            let len = st.custom_fmt_lens[i];
            return st.custom_fmt_pool[off..off + len];
        }
    }
    // Standard ECMA-376 built-in numFmtId table
    if num_fmt_id == 1 { return "0"; }
    if num_fmt_id == 2 { return "0.00"; }
    if num_fmt_id == 3 { return "#,##0"; }
    if num_fmt_id == 4 { return "#,##0.00"; }
    if num_fmt_id == 9 { return "0%"; }
    if num_fmt_id == 10 { return "0.00%"; }
    if num_fmt_id == 14 { return "yyyy-mm-dd"; }
    if num_fmt_id == 44 { return "$#,##0.00"; }
    return "General";
}

// Format a numeric value according to its xl/styles.xml cellXfs style index (s="...").
fn styles_format_number(st: const WorkbookStyles&, xf_idx: i64, val: f64, out: u8[>..]&) -> bool {
    out.clear();
    if !policy::style_xf_idx_valid(xf_idx, st.xf_num_fmt_ids.len) {
        format(out, val);
        return false;
    }
    let nfid = st.xf_num_fmt_ids[xf_idx];
    let code = styles_lookup_code(st, nfid);
    if find(code, "%") >= 0 {
        let pct = val * 100.0;
        let scaled = (pct * 100.0 + (if pct >= 0.0 { 0.5 } else { -0.5 })) as i64;
        let whole = scaled / 100;
        let frac = abs(scaled % 100);
        if find(code, ".00") >= 0 {
            format(out, whole, ".", if frac < 10 { "0" } else { "" }, frac, "%");
        } else if find(code, ".0") >= 0 {
            format(out, whole, ".", frac / 10, "%");
        } else {
            format(out, (pct + (if pct >= 0.0 { 0.5 } else { -0.5 })) as i64, "%");
        }
        return true;
    }
    if find(code, "$") >= 0 {
        let neg = val < 0.0;
        let av = if neg { -val } else { val };
        let cents = (av * 100.0 + 0.5) as i64;
        let whole = cents / 100;
        let frac = cents % 100;
        if neg { out.push('-'); }
        out.push('$');
        // Insert thousands comma separators
        var digits: u8[>..] = [];
        format(digits, whole);
        for i in digits.len {
            let rem = digits.len - i;
            if i > 0 && rem % 3 == 0 { out.push(','); }
            out.push(digits[i]);
        }
        out.push('.');
        if frac < 10 { out.push('0'); }
        format(out, frac);
        return true;
    }
    if find(code, "0.00") >= 0 {
        let neg = val < 0.0;
        let av = if neg { -val } else { val };
        let cents = (av * 100.0 + 0.5) as i64;
        if neg { out.push('-'); }
        format(out, cents / 100, ".", if (cents % 100) < 10 { "0" } else { "" }, cents % 100);
        return true;
    }
    let iv = val as i64;
    if val == iv { format(out, iv); } else { format(out, val); }
    return true;
}
