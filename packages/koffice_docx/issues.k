// Pure K OOXML Quality & Accessibility Issue Scanner.
// Aligned with crates/office/crates/core/src/issues.rs:
// - missing-alt-text (DOCX/PPTX pictures without descr)
// - broken-relationship (dangling r:id / r:embed targets)
// - formula-error (#REF!, #DIV/0!, #VALUE!, #NAME?, #N/A, #NUM!, #CIRC!, #SPILL!)
// - missing-sheet-reference (Sheet!A1 referencing unknown worksheet)
// - low-contrast (WCAG 2.1 AA relative luminance contrast < 4.5:1)
namespace ooxml_issues;
import std;
import math;
import json;
import koffice_policy;
import koffice_opc;

fn hex_nibble(ch: u8) -> i64 {
    if ch >= '0' && ch <= '9' { return ch - '0'; }
    if ch >= 'a' && ch <= 'f' { return ch - 'a' + 10; }
    if ch >= 'A' && ch <= 'F' { return ch - 'A' + 10; }
    return -1;
}

fn parse_rgb_hex(s: const u8[:]) -> i64, i64, i64, bool {
    var clean = s;
    if starts_with(clean, "#") { clean = clean[1..]; }
    if clean.len != 6 { return 0, 0, 0, false; }
    let r0 = hex_nibble(clean[0]); let r1 = hex_nibble(clean[1]);
    let g0 = hex_nibble(clean[2]); let g1 = hex_nibble(clean[3]);
    let b0 = hex_nibble(clean[4]); let b1 = hex_nibble(clean[5]);
    if r0 < 0 || r1 < 0 || g0 < 0 || g1 < 0 || b0 < 0 || b1 < 0 { return 0, 0, 0, false; }
    return r0 * 16 + r1, g0 * 16 + g1, b0 * 16 + b1, true;
}

fn srgb_linear(ch: i64) -> f64 {
    let c = (ch as f64) / 255.0;
    if c <= 0.03928 { return c / 12.92; }
    return pow((c + 0.055) / 1.055, 2.4);
}

// Compute WCAG 2.1 contrast ratio * 100 (e.g., black on white == 2100 = 21.00:1).
fn wcag_contrast_x100(fg_hex: const u8[:], bg_hex: const u8[:]) -> i64, bool {
    let fr, fg, fb, ok1 = parse_rgb_hex(fg_hex);
    let br, bg, bb, ok2 = parse_rgb_hex(bg_hex);
    if !ok1 || !ok2 { return 0, false; }
    let l1 = 0.2126 * srgb_linear(fr) + 0.7152 * srgb_linear(fg) + 0.0722 * srgb_linear(fb);
    let l2 = 0.2126 * srgb_linear(br) + 0.7152 * srgb_linear(bg) + 0.0722 * srgb_linear(bb);
    let hi = if l1 > l2 { l1 } else { l2 };
    let lo = if l1 > l2 { l2 } else { l1 };
    let ratio = (hi + 0.05) / (lo + 0.05);
    return floor(ratio * 100.0 + 0.5) as i64, true;
}

fn attr_of(tag: const u8[:], key: const u8[:]) -> const u8[:] {
    var pat: u8[..64] = "";
    pat.append(" ");
    pat.append(key[..min(key.len, 60)]);
    pat.append("=\"");
    let p = find(tag, pat[..]);
    if p < 0 { return ""; }
    let v0 = p + pat.len;
    let q = find(tag[v0..], "\"");
    if q < 0 { return ""; }
    return tag[v0..v0 + q];
}

struct IssueRecord {
    subtype: u8[..32] = "",
    severity: u8[..16] = "warning",
    path: u8[..96] = "",
    message: u8[..160] = "",
}

fn push_issue(list: IssueRecord[>..]&, filter: const u8[:], limit: i64, subtype: const u8[:], severity: const u8[:], path: const u8[:], msg: const u8[:], total: i64&) {
    if filter.len > 0 && filter != subtype && filter != "all" { return; }
    total++;
    if list.len >= limit { return; }
    var rec = IssueRecord { .. };
    rec.subtype.append(subtype[..min(subtype.len, 32)]);
    rec.severity.append(severity[..min(severity.len, 16)]);
    rec.path.append(path[..min(path.len, 96)]);
    rec.message.append(msg[..min(msg.len, 160)]);
    list.push(rec);
}

fn is_formula_err_lit(s: const u8[:]) -> bool {
    return s == "#REF!" || s == "#DIV/0!" || s == "#VALUE!" || s == "#NAME?" ||
           s == "#N/A" || s == "#NUM!" || s == "#CIRC!" || s == "#SPILL!";
}

// Run all native OOXML issue detectors and serialize JSON report.
fn scan_issues_json(book: const opc::Book&, filter_type: const u8[:], limit_in: i64, out: u8[>..]&) -> i64 {
    out.clear();
    let lim = clamp(limit_in, 1, 200);
    if !policy::issue_limit_bounded(lim) { return 0; }
    let kind = opc::detect_kind(book);
    var issues: IssueRecord[>..] = [];
    var total = 0;

    if kind == opc::KIND_WORD {
        let dxml = opc::read(book, "word/document.xml");
        let rels = opc::read(book, "word/_rels/document.xml.rels");

        // 1. Missing alt text on <wp:docPr .../>
        var pos = 0;
        var pic_n = 0;
        while pos < dxml.len {
            let r = find(dxml[pos..], "<wp:docPr ");
            if r < 0 { break; }
            let s0 = pos + r;
            let gt = find(dxml[s0..], ">");
            if gt < 0 { break; }
            pic_n++;
            let tag = dxml[s0..s0 + gt + 1];
            let descr = trim(attr_of(tag, "descr"));
            if descr.len == 0 {
                push_issue(issues, filter_type, lim, "missing-alt-text", "warning",
                    str("/body/picture[", pic_n, "]")[..],
                    "Picture has no alternative text.", total);
            }
            pos = s0 + gt + 1;
        }

        // 2. Broken relationships on r:embed="..." / r:id="..."
        pos = 0;
        while pos < dxml.len {
            let r = find(dxml[pos..], "r:embed=\"");
            if r < 0 { break; }
            let v0 = pos + r + 9;
            let q = find(dxml[v0..], "\"");
            if q < 0 { break; }
            let rid = dxml[v0..v0 + q];
            let pat = str("Id=\"", rid, "\"");
            if find(rels, pat[..]) < 0 {
                push_issue(issues, filter_type, lim, "broken-relationship", "error",
                    str("/word/document.xml#", rid)[..],
                    "Embedded relationship ID is missing from document.xml.rels.", total);
            }
            pos = v0 + q + 1;
        }

        // 3. Low contrast text color <w:color w:val="..."/> against white page
        pos = 0;
        var col_n = 0;
        while pos < dxml.len {
            let r = find(dxml[pos..], "<w:color ");
            if r < 0 { break; }
            let s0 = pos + r;
            let gt = find(dxml[s0..], ">");
            if gt < 0 { break; }
            col_n++;
            let tag = dxml[s0..s0 + gt + 1];
            let fg = attr_of(tag, "w:val");
            let ratio, ok = wcag_contrast_x100(fg, "FFFFFF");
            if ok && !policy::wcag_contrast_passes(ratio, false) {
                push_issue(issues, filter_type, lim, "low-contrast", "warning",
                    str("/body/run[", col_n, "]")[..],
                    "Text color fails WCAG 2.1 AA contrast threshold (< 4.5:1).", total);
            }
            pos = s0 + gt + 1;
        }
    } else if kind == opc::KIND_SPREADSHEET {
        let wb_xml = opc::read(book, "xl/workbook.xml");
        // Scan all worksheets for formula errors and missing sheet references
        for pi in book.parts.len {
            if book.parts[pi].deleted { continue; }
            let pname = opc::name(book, pi);
            if !starts_with(pname, "xl/worksheets/sheet") || !ends_with(pname, ".xml") { continue; }
            let sxml = opc::read(book, pname);
            var pos = 0;
            while pos < sxml.len {
                let cr = find(sxml[pos..], "<c ");
                if cr < 0 { break; }
                let c0 = pos + cr;
                let gt = find(sxml[c0..], ">");
                if gt < 0 { break; }
                let tag = sxml[c0..c0 + gt + 1];
                let cref = attr_of(tag, "r");
                let self_c = gt >= 1 && sxml[c0 + gt - 1] == '/';
                if self_c { pos = c0 + gt + 1; continue; }
                let ec = find(sxml[c0 + gt + 1..], "</c>");
                if ec < 0 { break; }
                let inner = sxml[c0 + gt + 1..c0 + gt + 1 + ec];
                let v0 = find(inner, "<v>");
                let ve = find(inner, "</v>");
                if v0 >= 0 && ve > v0 + 3 {
                    let vtxt = inner[v0 + 3..ve];
                    if is_formula_err_lit(vtxt) {
                        push_issue(issues, filter_type, lim, "formula-error", "error",
                            str("/", pname, "/", cref)[..],
                            str("Cell evaluates to formula error ", vtxt)[..], total);
                    }
                }
                let f0 = find(inner, "<f>");
                let fe = find(inner, "</f>");
                if f0 >= 0 && fe > f0 + 3 {
                    let fexpr = inner[f0 + 3..fe];
                    let bang = find(fexpr, "!");
                    if bang > 0 {
                        var sref = fexpr[..bang];
                        let lp = find(sref, "(");
                        if lp >= 0 { sref = sref[lp + 1..]; }
                        if starts_with(sref, "'") && ends_with(sref, "'") && sref.len >= 2 { sref = sref[1..sref.len - 1]; }
                        let spat = str("name=\"", sref, "\"");
                        if sref.len > 0 && find(wb_xml, spat[..]) < 0 {
                            push_issue(issues, filter_type, lim, "missing-sheet-reference", "error",
                                str("/", pname, "/", cref)[..],
                                str("Formula references missing worksheet: ", sref)[..], total);
                        }
                    }
                }
                pos = c0 + gt + 1 + ec + 4;
            }
        }
    } else if kind == opc::KIND_PRESENTATION {
        for pi in book.parts.len {
            if book.parts[pi].deleted { continue; }
            let pname = opc::name(book, pi);
            if !starts_with(pname, "ppt/slides/slide") || !ends_with(pname, ".xml") { continue; }
            let sxml = opc::read(book, pname);
            var pos = 0;
            while pos < sxml.len {
                let pr = find(sxml[pos..], "<p:pic>");
                if pr < 0 { break; }
                let p0 = pos + pr;
                let pe = find(sxml[p0..], "</p:pic>");
                if pe < 0 { break; }
                let pic_blk = sxml[p0..p0 + pe];
                let nv = find(pic_blk, "<p:cNvPr ");
                if nv >= 0 {
                    let gt = find(pic_blk[nv..], ">");
                    if gt > 0 && trim(attr_of(pic_blk[nv..nv + gt + 1], "descr")).len == 0 {
                        push_issue(issues, filter_type, lim, "missing-alt-text", "warning",
                            str("/", pname)[..],
                            "Slide picture has no alternative text.", total);
                    }
                }
                pos = p0 + pe + 8;
            }
        }
    }

    out.append("{\"kind\":\""); out.append(opc::kind_name(kind));
    out.append("\",\"count\":"); format(out, total);
    out.append(",\"returned\":"); format(out, issues.len);
    out.append(",\"truncated\":"); out.append(if total > issues.len { "true" } else { "false" });
    out.append(",\"issues\":[");
    for i in issues.len {
        if i > 0 { out.push(','); }
        var stj: u8[>..] = []; json::format_string(stj, issues[i].subtype[..]);
        var svj: u8[>..] = []; json::format_string(svj, issues[i].severity[..]);
        var ptj: u8[>..] = []; json::format_string(ptj, issues[i].path[..]);
        var mgj: u8[>..] = []; json::format_string(mgj, issues[i].message[..]);
        out.append("{\"subtype\":"); out.append(stj[..]);
        out.append(",\"severity\":"); out.append(svj[..]);
        out.append(",\"path\":"); out.append(ptj[..]);
        out.append(",\"message\":"); out.append(mgj[..]); out.push('}');
    }
    out.append("]}");
    return total;
}
