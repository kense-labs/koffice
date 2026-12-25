// OOXML .xlsx Live Mutation Operations over opc::Book:
// recalculate, import (CSV/TSV), insert-rows, delete-rows,
// insert-columns, delete-columns, rename-sheet, copy-sheet, set-formula.
namespace xlsx_ops;
import std;
import fmt;
import koffice_policy;
import koffice_opc;
import koffice_formula;
import .shared_strings;
import .workbook;

fn tag_attr(tag: const u8[:], key: const u8[:]) -> const u8[:] {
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

fn escape_xml_into(s: const u8[:], out: u8[>..]&) {
    for ch in s {
        if ch == '&' { out.append("&amp;"); }
        else if ch == '<' { out.append("&lt;"); }
        else if ch == '>' { out.append("&gt;"); }
        else if ch == '"' { out.append("&quot;"); }
        else { out.push(ch); }
    }
}

fn unescape_xml_into(s: const u8[:], out: u8[>..]&) {
    out.clear();
    var i = 0;
    while i < s.len {
        if s[i] == '&' {
            if starts_with(s[i..], "&lt;") { out.push('<'); i += 4; continue; }
            if starts_with(s[i..], "&gt;") { out.push('>'); i += 4; continue; }
            if starts_with(s[i..], "&quot;") { out.push('"'); i += 6; continue; }
            if starts_with(s[i..], "&apos;") { out.push('\''); i += 6; continue; }
            if starts_with(s[i..], "&amp;") { out.push('&'); i += 5; continue; }
        }
        out.push(s[i]);
        i++;
    }
}

fn col_to_letters(col_in: i64, out: u8[>..]&) {
    var c = col_in;
    var tmp: u8[..8] = [];
    loop {
        tmp.push(('A' + (c % 26)) as! u8);
        c = c / 26 - 1;
        if c < 0 { break; }
    }
    var i = tmp.len - 1;
    while i >= 0 {
        out.push(tmp[i]);
        i--;
    }
}

fn make_a1(row0: i64, col0: i64, out: u8[>..]&) {
    col_to_letters(col0, out);
    format(out, row0 + 1);
}

// Resolve a sheet name (with or without leading '/') to its worksheet XML part path and 0-based index.
fn find_sheet_part(book: const opc::Book&, sheet_selector: const u8[:], part_out: u8[>..]&) -> i64 {
    part_out.clear();
    var target = sheet_selector;
    if starts_with(target, "/") { target = target[1..]; }
    let wb_xml = opc::read(book, "xl/workbook.xml");
    if wb_xml.len == 0 { return -1; }
    var pos = 0;
    var sidx = 0;
    while pos < wb_xml.len {
        let rel = find(wb_xml[pos..], "<sheet ");
        if rel < 0 { break; }
        let s0 = pos + rel;
        let re = find(wb_xml[s0..], ">");
        if re < 0 { break; }
        let tag = wb_xml[s0..s0 + re + 1];
        let name = tag_attr(tag, "name");
        if name == target || target.len == 0 {
            let p = str("xl/worksheets/sheet", sidx + 1, ".xml");
            if opc::index(book, p[..]) >= 0 {
                part_out.append(p[..]);
                return sidx;
            }
        }
        sidx++;
        pos = s0 + re + 1;
    }
    return -1;
}

// Parse cells from all worksheet XML parts into a formula::Workbook, evaluate all formulas,
// and write cached <v> values back into each worksheet XML part.
fn recalculate_book(book: opc::Book&) -> i64, bool {
    let wb_xml = opc::read(book, "xl/workbook.xml");
    if wb_xml.len == 0 { return 0, false; }

    var calc = formula::Workbook { .. };
    var sheet_parts: u8[>..] = [];
    var sp_offs: i64[>..] = [];
    var sp_lens: i64[>..] = [];

    var pos = 0;
    var sidx = 0;
    while pos < wb_xml.len {
        let rel = find(wb_xml[pos..], "<sheet ");
        if rel < 0 { break; }
        let s0 = pos + rel;
        let re = find(wb_xml[s0..], ">");
        if re < 0 { break; }
        let tag = wb_xml[s0..s0 + re + 1];
        let name = tag_attr(tag, "name");
        formula::add_sheet(calc, name);
        let p = str("xl/worksheets/sheet", sidx + 1, ".xml");
        let off = sheet_parts.len;
        sheet_parts.append(p[..]);
        sp_offs.push(off);
        sp_lens.push(p.len);
        sidx++;
        pos = s0 + re + 1;
    }

    var sst = SharedStringTable { .. };
    let _ = sst_parse(book, sst);

    for si in sp_offs.len {
        let ppath = sheet_parts[sp_offs[si]..sp_offs[si] + sp_lens[si]];
        let sxml = opc::read(book, ppath);
        if sxml.len == 0 { continue; }
        var cp = 0;
        while cp < sxml.len {
            let cr = find(sxml[cp..], "<c ");
            if cr < 0 { break; }
            let c0 = cp + cr;
            let ce_gt = find(sxml[c0..], ">");
            if ce_gt < 0 { break; }
            let open_tag = sxml[c0..c0 + ce_gt + 1];
            let rref = tag_attr(open_tag, "r");
            let ctype = tag_attr(open_tag, "t");
            let row, col, ok_r = formula::parse_a1(rref);
            let self_close = ce_gt >= 1 && sxml[c0 + ce_gt - 1] == '/';
            let body_end = c0 + ce_gt + 1;
            if !self_close {
                let end_c = find(sxml[body_end..], "</c>");
                if end_c < 0 { break; }
                let inner = sxml[body_end..body_end + end_c];
                if ok_r {
                    let f0 = find(inner, "<f");
                    if f0 >= 0 {
                        let fgt = find(inner[f0..], ">");
                        let fend = find(inner[f0..], "</f>");
                        if fgt >= 0 && fend > fgt {
                            var fdec: u8[>..] = [];
                            unescape_xml_into(inner[f0 + fgt + 1..f0 + fend], fdec);
                            formula::set_cell_formula(calc, si, row, col, fdec[..]);
                        }
                    } else if ctype == "s" {
                        let v0 = find(inner, "<v>");
                        let vend = find(inner, "</v>");
                        if v0 >= 0 && vend > v0 + 3 {
                            let sidx_val, ok_s = parse_int(trim(inner[v0 + 3..vend]));
                            if ok_s {
                                let txt, ok_t = sst_get(sst, sidx_val);
                                if ok_t { formula::set_cell_value(calc, si, row, col, formula::val_text(txt)); }
                            }
                        }
                    } else if ctype == "b" {
                        let v0 = find(inner, "<v>");
                        let vend = find(inner, "</v>");
                        if v0 >= 0 && vend > v0 + 3 {
                            formula::set_cell_value(calc, si, row, col, formula::val_bool(trim(inner[v0 + 3..vend]) == "1"));
                        }
                    } else if ctype == "inlineStr" {
                        let t0 = find(inner, "<t");
                        if t0 >= 0 {
                            let tgt = find(inner[t0..], ">");
                            let tend = find(inner[t0..], "</t>");
                            if tgt >= 0 && tend > tgt {
                                var tdec: u8[>..] = [];
                                unescape_xml_into(inner[t0 + tgt + 1..t0 + tend], tdec);
                                formula::set_cell_value(calc, si, row, col, formula::val_text(tdec[..]));
                            }
                        }
                    } else {
                        let v0 = find(inner, "<v>");
                        let vend = find(inner, "</v>");
                        if v0 >= 0 && vend > v0 + 3 {
                            let vs = inner[v0 + 3..vend];
                            let n, nok = formula::parse_f64_strict(vs);
                            if nok { formula::set_cell_value(calc, si, row, col, formula::val_num(n)); }
                            else { formula::set_cell_value(calc, si, row, col, formula::val_text(vs)); }
                        }
                    }
                }
                cp = body_end + end_c + 4;
            } else {
                cp = body_end;
            }
        }
    }

    let evaluated = formula::recalculate_all(calc);

    var sst = SharedStringTable { .. };
    let _ = sst_parse(book, sst);

    for si in sp_offs.len {
        let ppath = sheet_parts[sp_offs[si]..sp_offs[si] + sp_lens[si]];
        let sxml = opc::read(book, ppath);
        if sxml.len == 0 { continue; }
        var out: u8[>..] = [];
        var cp = 0;
        var modified = false;
        while cp < sxml.len {
            let cr = find(sxml[cp..], "<c ");
            if cr < 0 { out.append(sxml[cp..]); break; }
            let c0 = cp + cr;
            out.append(sxml[cp..c0]);
            let ce_gt = find(sxml[c0..], ">");
            if ce_gt < 0 { out.append(sxml[c0..]); break; }
            let open_tag = sxml[c0..c0 + ce_gt + 1];
            let rref = tag_attr(open_tag, "r");
            let self_close = ce_gt >= 1 && sxml[c0 + ce_gt - 1] == '/';
            if self_close {
                out.append(open_tag);
                cp = c0 + ce_gt + 1;
                continue;
            }
            let end_c = find(sxml[c0 + ce_gt + 1..], "</c>");
            if end_c < 0 { out.append(sxml[c0..]); break; }
            let inner = sxml[c0 + ce_gt + 1..c0 + ce_gt + 1 + end_c];
            let row, col, ok_r = formula::parse_a1(rref);
            let f0 = find(inner, "<f");
            if ok_r && f0 >= 0 {
                let ci = formula::find_cell(calc, si, row, col);
                if ci >= 0 && calc.cells[ci].has_formula {
                    let fend = find(inner[f0..], "</f>");
                    if fend >= 0 {
                        let fpart = inner[f0..f0 + fend + 4];
                        let val = calc.cells[ci].cached;
                        if val.kind == formula::VAL_TEXT {
                            out.append("<c r=\""); out.append(rref); out.append("\" t=\"str\">");
                            out.append(fpart);
                            out.append("<v>"); out.append(val.text[..]); out.append("</v></c>");
                        } else if val.kind == formula::VAL_ERROR {
                            out.append("<c r=\""); out.append(rref); out.append("\" t=\"e\">");
                            out.append(fpart);
                            out.append("<v>"); out.append(val.text[..]); out.append("</v></c>");
                        } else if val.kind == formula::VAL_BOOL {
                            out.append("<c r=\""); out.append(rref); out.append("\" t=\"b\">");
                            out.append(fpart);
                            out.append("<v>"); out.push(if val.flag { '1' } else { '0' }); out.append("</v></c>");
                        } else {
                            out.append("<c r=\""); out.append(rref); out.append("\">");
                            out.append(fpart);
                            out.append("<v>");
                            var vbuf: u8[>..] = [];
                            xlsx::format_number(val.num, "General", xlsx::DATE_1900, vbuf);
                            out.append(vbuf[..]);
                            out.append("</v></c>");
                        }
                        modified = true;
                        cp = c0 + ce_gt + 1 + end_c + 4;
                        continue;
                    }
                }
            }
            out.append(sxml[c0..c0 + ce_gt + 1 + end_c + 4]);
            cp = c0 + ce_gt + 1 + end_c + 4;
        }
        if modified { opc::set_part(book, ppath, out[..]); }
    }
    return evaluated, true;
}

// Set a formula expression on cell <sheet>/<A1> and persist inside worksheet XML.
fn set_cell_formula(book: opc::Book&, sheet_sel: const u8[:], a1: const u8[:], expr: const u8[:]) -> bool {
    var ppath: u8[>..] = [];
    if find_sheet_part(book, sheet_sel, ppath) < 0 { return false; }
    let row0, col0, ok = formula::parse_a1(a1);
    if !ok { return false; }
    let sxml = opc::read(book, ppath[..]);
    if sxml.len == 0 { return false; }
    var clean_expr = expr;
    if starts_with(clean_expr, "=") { clean_expr = clean_expr[1..]; }
    var a1_norm: u8[>..] = [];
    make_a1(row0, col0, a1_norm);
    var cell_xml: u8[>..] = [];
    cell_xml.append("<c r=\""); cell_xml.append(a1_norm[..]); cell_xml.append("\"><f>");
    escape_xml_into(clean_expr, cell_xml);
    cell_xml.append("</f><v>0</v></c>");

    var pat: u8[>..] = [];
    pat.append("<c r=\""); pat.append(a1_norm[..]); pat.append("\"");
    let ex = find(sxml, pat[..]);
    var out: u8[>..] = [];
    if ex >= 0 {
        let gt = find(sxml[ex..], ">");
        if gt < 0 { return false; }
        let self_close = gt >= 1 && sxml[ex + gt - 1] == '/';
        var end_pos = ex + gt + 1;
        if !self_close {
            let ec = find(sxml[end_pos..], "</c>");
            if ec < 0 { return false; }
            end_pos = end_pos + ec + 4;
        }
        out.append(sxml[..ex]);
        out.append(cell_xml[..]);
        out.append(sxml[end_pos..]);
        opc::set_part(book, ppath[..], out[..]);
        return true;
    }

    var row_pat: u8[>..] = [];
    row_pat.append("<row r=\""); format(row_pat, row0 + 1); row_pat.append("\"");
    let rex = find(sxml, row_pat[..]);
    if rex >= 0 {
        let erow = find(sxml[rex..], "</row>");
        if erow >= 0 {
            out.append(sxml[..rex + erow]);
            out.append(cell_xml[..]);
            out.append(sxml[rex + erow..]);
            opc::set_part(book, ppath[..], out[..]);
            return true;
        }
    }
    let sd_empty = find(sxml, "<sheetData/>");
    if sd_empty >= 0 {
        out.append(sxml[..sd_empty]);
        out.append("<sheetData><row r=\""); format(out, row0 + 1); out.append("\">");
        out.append(cell_xml[..]);
        out.append("</row></sheetData>");
        out.append(sxml[sd_empty + 12..]);
        opc::set_part(book, ppath[..], out[..]);
        return true;
    }
    let sd_end = find(sxml, "</sheetData>");
    if sd_end < 0 { return false; }
    out.append(sxml[..sd_end]);
    out.append("<row r=\""); format(out, row0 + 1); out.append("\">");
    out.append(cell_xml[..]);
    out.append("</row>");
    out.append(sxml[sd_end..]);
    opc::set_part(book, ppath[..], out[..]);
    return true;
}

// Rename a worksheet in xl/workbook.xml (validates Excel 31-char limit & forbidden characters).
fn rename_sheet(book: opc::Book&, old_sel: const u8[:], new_name: const u8[:]) -> bool {
    if !xlsx::is_valid_sheet_name(new_name) { return false; }
    var old_name = old_sel;
    if starts_with(old_name, "/") { old_name = old_name[1..]; }
    let wb_xml = opc::read(book, "xl/workbook.xml");
    if wb_xml.len == 0 { return false; }

    var dup_pat: u8[>..] = [];
    dup_pat.append("name=\""); escape_xml_into(new_name, dup_pat); dup_pat.append("\"");
    if find(wb_xml, dup_pat[..]) >= 0 && old_name != new_name { return false; }

    var pat: u8[>..] = [];
    pat.append("name=\""); escape_xml_into(old_name, pat); pat.append("\"");
    let pos = find(wb_xml, pat[..]);
    if pos < 0 { return false; }
    var out: u8[>..] = [];
    out.append(wb_xml[..pos]);
    out.append(dup_pat[..]);
    out.append(wb_xml[pos + pat.len..]);
    opc::set_part(book, "xl/workbook.xml", out[..]);
    return true;
}

// Copy an existing worksheet to a new sheet in workbook.xml, workbook.xml.rels, and [Content_Types].xml.
fn copy_sheet(book: opc::Book&, src_sel: const u8[:], new_name: const u8[:]) -> bool {
    if !xlsx::is_valid_sheet_name(new_name) { return false; }
    var src_part: u8[>..] = [];
    if find_sheet_part(book, src_sel, src_part) < 0 { return false; }
    let src_ws = opc::read(book, src_part[..]);
    let wb_xml = opc::read(book, "xl/workbook.xml");
    let rels_xml = opc::read(book, "xl/_rels/workbook.xml.rels");
    let ct_xml = opc::read(book, "[Content_Types].xml");
    if src_ws.len == 0 || wb_xml.len == 0 || rels_xml.len == 0 || ct_xml.len == 0 { return false; }

    var dup_pat: u8[>..] = [];
    dup_pat.append("name=\""); escape_xml_into(new_name, dup_pat); dup_pat.append("\"");
    if find(wb_xml, dup_pat[..]) >= 0 { return false; }

    var sheet_cnt = 0;
    var p = 0;
    while p < wb_xml.len {
        let r = find(wb_xml[p..], "<sheet ");
        if r < 0 { break; }
        sheet_cnt++;
        p += r + 7;
    }
    let next_id = sheet_cnt + 1;
    let new_part = str("xl/worksheets/sheet", next_id, ".xml");
    let new_rid = str("rIdSheet", next_id);

    var cloned_ws: u8[>..] = [];
    cloned_ws.append(src_ws);
    opc::set_part(book, new_part[..], cloned_ws[..]);

    let wb_end = find(wb_xml, "</sheets>");
    if wb_end < 0 { return false; }
    var new_wb: u8[>..] = [];
    new_wb.append(wb_xml[..wb_end]);
    new_wb.append("<sheet "); new_wb.append(dup_pat[..]);
    new_wb.append(" sheetId=\""); format(new_wb, next_id);
    new_wb.append("\" r:id=\""); new_wb.append(new_rid[..]); new_wb.append("\"/>");
    new_wb.append(wb_xml[wb_end..]);
    opc::set_part(book, "xl/workbook.xml", new_wb[..]);

    let r_end = find(rels_xml, "</Relationships>");
    if r_end < 0 { return false; }
    var new_rels: u8[>..] = [];
    new_rels.append(rels_xml[..r_end]);
    new_rels.append("<Relationship Id=\""); new_rels.append(new_rid[..]);
    new_rels.append("\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet");
    format(new_rels, next_id);
    new_rels.append(".xml\"/>");
    new_rels.append(rels_xml[r_end..]);
    opc::set_part(book, "xl/_rels/workbook.xml.rels", new_rels[..]);

    let ct_end = find(ct_xml, "</Types>");
    if ct_end < 0 { return false; }
    var new_ct: u8[>..] = [];
    new_ct.append(ct_xml[..ct_end]);
    new_ct.append("<Override PartName=\"/xl/worksheets/sheet");
    format(new_ct, next_id);
    new_ct.append(".xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>");
    new_ct.append(ct_xml[ct_end..]);
    opc::set_part(book, "[Content_Types].xml", new_ct[..]);
    return true;
}

// Import CSV or TSV bytes into target worksheet starting at (start_row0, start_col0).
fn import_delimited(book: opc::Book&, sheet_sel: const u8[:], raw: const u8[:], is_tsv: bool, start_row0: i64, start_col0: i64) -> i64, bool {
    var ppath: u8[>..] = [];
    if find_sheet_part(book, sheet_sel, ppath) < 0 { return 0, false; }
    let sxml = opc::read(book, ppath[..]);
    if sxml.len == 0 { return 0, false; }
    let delim: u8 = if is_tsv { '\t' } else { ',' };

    var rows_xml: u8[>..] = [];
    var pos = 0;
    var row_idx = start_row0;
    var imported_rows = 0;
    while pos <= raw.len {
        var e = pos;
        while e < raw.len && raw[e] != '\n' { e++; }
        var ce = e;
        if ce > pos && raw[ce - 1] == '\r' { ce--; }
        let line = raw[pos..ce];
        if line.len > 0 {
            var pool: u8[>..] = [];
            var fields: xlsx::ParsedField[>..] = [];
            xlsx::parse_delimited_line(line, delim, pool, fields);
            rows_xml.append("<row r=\""); format(rows_xml, row_idx + 1); rows_xml.append("\">");
            for fi in fields.len {
                let fv = pool[fields[fi].off..fields[fi].off + fields[fi].len];
                var a1: u8[>..] = [];
                make_a1(row_idx, start_col0 + fi, a1);
                let n, nok = formula::parse_f64_strict(trim(fv));
                if nok && trim(fv).len > 0 {
                    rows_xml.append("<c r=\""); rows_xml.append(a1[..]); rows_xml.append("\"><v>");
                    var nb: u8[>..] = [];
                    xlsx::format_number(n, "General", xlsx::DATE_1900, nb);
                    rows_xml.append(nb[..]);
                    rows_xml.append("</v></c>");
                } else {
                    rows_xml.append("<c r=\""); rows_xml.append(a1[..]); rows_xml.append("\" t=\"inlineStr\"><is><t>");
                    escape_xml_into(fv, rows_xml);
                    rows_xml.append("</t></is></c>");
                }
            }
            rows_xml.append("</row>");
            row_idx++;
            imported_rows++;
        }
        if e >= raw.len { break; }
        pos = e + 1;
    }

    var out: u8[>..] = [];
    let sd0 = find(sxml, "<sheetData");
    if sd0 < 0 { return 0, false; }
    let sd_empty = find(sxml, "<sheetData/>");
    if sd_empty >= 0 {
        out.append(sxml[..sd_empty]);
        out.append("<sheetData>");
        out.append(rows_xml[..]);
        out.append("</sheetData>");
        out.append(sxml[sd_empty + 12..]);
    } else {
        let sd_end = find(sxml, "</sheetData>");
        if sd_end < 0 { return 0, false; }
        out.append(sxml[..sd0]);
        out.append("<sheetData>");
        out.append(rows_xml[..]);
        out.append(sxml[sd_end..]);
    }
    opc::set_part(book, ppath[..], out[..]);
    return imported_rows, true;
}

// Shift rows in a worksheet by delta (+count for insert-rows, -count for delete-rows) starting at 1-based start_row.
fn shift_rows(book: opc::Book&, sheet_sel: const u8[:], start_row1: i64, delta: i64) -> bool {
    if start_row1 < 1 || delta == 0 { return false; }
    var ppath: u8[>..] = [];
    if find_sheet_part(book, sheet_sel, ppath) < 0 { return false; }
    let sxml = opc::read(book, ppath[..]);
    if sxml.len == 0 { return false; }

    var out: u8[>..] = [];
    var pos = 0;
    while pos < sxml.len {
        let rr = find(sxml[pos..], "<row ");
        if rr < 0 { out.append(sxml[pos..]); break; }
        let r0 = pos + rr;
        out.append(sxml[pos..r0]);
        let rgt = find(sxml[r0..], ">");
        if rgt < 0 { out.append(sxml[r0..]); break; }
        let rend = find(sxml[r0..], "</row>");
        if rend < 0 { out.append(sxml[r0..]); break; }
        let row_tag = sxml[r0..r0 + rgt + 1];
        let rnum, rok = parse_int(tag_attr(row_tag, "r"));
        let row_full = sxml[r0..r0 + rend + 6];
        if !rok {
            out.append(row_full);
            pos = r0 + rend + 6;
            continue;
        }
        if delta < 0 && rnum >= start_row1 && rnum < start_row1 - delta {
            pos = r0 + rend + 6;
            continue;
        }
        if rnum >= start_row1 {
            let new_r = rnum + delta;
            out.append("<row r=\""); format(out, new_r); out.append("\">");
            let inner = sxml[r0 + rgt + 1..r0 + rend];
            var cp = 0;
            while cp < inner.len {
                let cr = find(inner[cp..], "r=\"");
                if cr < 0 { out.append(inner[cp..]); break; }
                out.append(inner[cp..cp + cr + 3]);
                let qend = find(inner[cp + cr + 3..], "\"");
                if qend < 0 { out.append(inner[cp + cr + 3..]); break; }
                let old_ref = inner[cp + cr + 3..cp + cr + 3 + qend];
                let r_i, c_i, ok_a = formula::parse_a1(old_ref);
                if ok_a && r_i + 1 == rnum {
                    var na1: u8[>..] = [];
                    make_a1(new_r - 1, c_i, na1);
                    out.append(na1[..]);
                } else {
                    out.append(old_ref);
                }
                out.push('"');
                cp = cp + cr + 3 + qend + 1;
            }
            out.append("</row>");
        } else {
            out.append(row_full);
        }
        pos = r0 + rend + 6;
    }
    opc::set_part(book, ppath[..], out[..]);
    return true;
}

// Shift columns in a worksheet by delta (+count for insert-columns, -count for delete-columns) starting at 0-based start_col.
fn shift_columns(book: opc::Book&, sheet_sel: const u8[:], start_col0: i64, delta: i64) -> bool {
    if start_col0 < 0 || delta == 0 { return false; }
    var ppath: u8[>..] = [];
    if find_sheet_part(book, sheet_sel, ppath) < 0 { return false; }
    let sxml = opc::read(book, ppath[..]);
    if sxml.len == 0 { return false; }

    var out: u8[>..] = [];
    var pos = 0;
    while pos < sxml.len {
        let cr = find(sxml[pos..], "<c ");
        if cr < 0 { out.append(sxml[pos..]); break; }
        let c0 = pos + cr;
        out.append(sxml[pos..c0]);
        let gt = find(sxml[c0..], ">");
        if gt < 0 { out.append(sxml[c0..]); break; }
        let self_close = gt >= 1 && sxml[c0 + gt - 1] == '/';
        var cend = c0 + gt + 1;
        if !self_close {
            let ec = find(sxml[cend..], "</c>");
            if ec < 0 { out.append(sxml[c0..]); break; }
            cend = cend + ec + 4;
        }
        let open_tag = sxml[c0..c0 + gt + 1];
        let old_ref = tag_attr(open_tag, "r");
        let r_i, c_i, ok_a = formula::parse_a1(old_ref);
        if ok_a {
            if delta < 0 && c_i >= start_col0 && c_i < start_col0 - delta {
                pos = cend;
                continue;
            }
            if c_i >= start_col0 {
                let rq = find(open_tag, "r=\"");
                if rq >= 0 {
                    let q2 = find(open_tag[rq + 3..], "\"");
                    if q2 >= 0 {
                        var na1: u8[>..] = [];
                        make_a1(r_i, c_i + delta, na1);
                        out.append(open_tag[..rq + 3]);
                        out.append(na1[..]);
                        out.append(open_tag[rq + 3 + q2..]);
                        out.append(sxml[c0 + gt + 1..cend]);
                        pos = cend;
                        continue;
                    }
                }
            }
        }
        out.append(sxml[c0..cend]);
        pos = cend;
    }
    opc::set_part(book, ppath[..], out[..]);
    return true;
}

// Reorder a worksheet inside xl/workbook.xml to 1-based position `target_pos1`.
fn move_sheet(book: opc::Book&, sheet_sel: const u8[:], target_pos1: i64) -> bool {
    if target_pos1 < 1 { return false; }
    var target_name = sheet_sel;
    if starts_with(target_name, "/") { target_name = target_name[1..]; }
    let wb_xml = opc::read(book, "xl/workbook.xml");
    let s_open = find(wb_xml, "<sheets>");
    let s_close = find(wb_xml, "</sheets>");
    if s_open < 0 || s_close < s_open { return false; }
    let inner = wb_xml[s_open + 8..s_close];

    var starts: i64[>..] = [];
    var ends: i64[>..] = [];
    var match_idx = -1;
    var p = 0;
    while p < inner.len {
        let r = find(inner[p..], "<sheet ");
        if r < 0 { break; }
        let s0 = p + r;
        let gt = find(inner[s0..], ">");
        if gt < 0 { break; }
        let tag = inner[s0..s0 + gt + 1];
        if tag_attr(tag, "name") == target_name { match_idx = starts.len; }
        starts.push(s0);
        ends.push(s0 + gt + 1);
        p = s0 + gt + 1;
    }
    if match_idx < 0 { return false; }
    var order: i64[>..] = [];
    for i in starts.len { if i != match_idx { order.push(i); } }
    let ins = clamp(target_pos1 - 1, 0, order.len);
    var out: u8[>..] = [];
    out.append(wb_xml[..s_open + 8]);
    for i in ins { out.append(inner[starts[order[i]]..ends[order[i]]]); }
    out.append(inner[starts[match_idx]..ends[match_idx]]);
    var j = ins;
    while j < order.len { out.append(inner[starts[order[j]]..ends[order[j]]]); j++; }
    out.append(wb_xml[s_close..]);
    return opc::set_part(book, "xl/workbook.xml", out[..]);
}

// Add a workbook-scoped <definedName> into xl/workbook.xml.
fn add_named_range(book: opc::Book&, name: const u8[:], ref_expr: const u8[:]) -> bool {
    if name.len == 0 || name.len > 64 || ref_expr.len == 0 { return false; }
    let wb_xml = opc::read(book, "xl/workbook.xml");
    if wb_xml.len == 0 { return false; }
    var entry: u8[>..] = [];
    entry.append("<definedName name=\""); escape_xml_into(name, entry);
    entry.append("\">"); escape_xml_into(ref_expr, entry); entry.append("</definedName>");
    let dn_end = find(wb_xml, "</definedNames>");
    var out: u8[>..] = [];
    if dn_end >= 0 {
        out.append(wb_xml[..dn_end]);
        out.append(entry[..]);
        out.append(wb_xml[dn_end..]);
    } else {
        let sh_end = find(wb_xml, "</sheets>");
        if sh_end < 0 { return false; }
        out.append(wb_xml[..sh_end + 9]);
        out.append("<definedNames>"); out.append(entry[..]); out.append("</definedNames>");
        out.append(wb_xml[sh_end + 9..]);
    }
    return opc::set_part(book, "xl/workbook.xml", out[..]);
}

// Add <autoFilter ref="A1:C10"/> into target worksheet XML.
fn add_auto_filter(book: opc::Book&, sheet_sel: const u8[:], ref_range: const u8[:]) -> bool {
    if ref_range.len == 0 { return false; }
    var ppath: u8[>..] = [];
    if find_sheet_part(book, sheet_sel, ppath) < 0 { return false; }
    let sxml = opc::read(book, ppath[..]);
    let sd_end = find(sxml, "</sheetData>");
    let pos = if sd_end >= 0 { sd_end + 12 } else { find(sxml, "</worksheet>") };
    if pos < 0 { return false; }
    var out: u8[>..] = [];
    out.append(sxml[..pos]);
    out.append("<autoFilter ref=\""); escape_xml_into(ref_range, out); out.append("\"/>");
    out.append(sxml[pos..]);
    return opc::set_part(book, ppath[..], out[..]);
}

// Add <mergeCell ref="A1:B2"/> into target worksheet XML.
fn add_merge_cells(book: opc::Book&, sheet_sel: const u8[:], ref_range: const u8[:]) -> bool {
    if ref_range.len == 0 { return false; }
    var ppath: u8[>..] = [];
    if find_sheet_part(book, sheet_sel, ppath) < 0 { return false; }
    let sxml = opc::read(book, ppath[..]);
    let mc_end = find(sxml, "</mergeCells>");
    var out: u8[>..] = [];
    if mc_end >= 0 {
        out.append(sxml[..mc_end]);
        out.append("<mergeCell ref=\""); escape_xml_into(ref_range, out); out.append("\"/>");
        out.append(sxml[mc_end..]);
    } else {
        let ws_end = find(sxml, "</worksheet>");
        if ws_end < 0 { return false; }
        out.append(sxml[..ws_end]);
        out.append("<mergeCells count=\"1\"><mergeCell ref=\""); escape_xml_into(ref_range, out); out.append("\"/></mergeCells>");
        out.append(sxml[ws_end..]);
    }
    return opc::set_part(book, ppath[..], out[..]);
}

// Sort rows in a worksheet by key column `key_col0` (0-based, numeric-aware), preserving optional header row.
fn sort_sheet_rows(book: opc::Book&, sheet_sel: const u8[:], key_col0: i64, ascending: bool, has_header: bool) -> bool {
    if !policy::sort_key_valid(key_col0) { return false; }
    var ppath: u8[>..] = [];
    if find_sheet_part(book, sheet_sel, ppath) < 0 { return false; }
    let sxml = opc::read(book, ppath[..]);
    let sd0 = find(sxml, "<sheetData>");
    let sd1 = find(sxml, "</sheetData>");
    if sd0 < 0 || sd1 <= sd0 { return false; }
    let body = sxml[sd0 + 11..sd1];

    var rstarts: i64[>..] = [];
    var rends: i64[>..] = [];
    var rnums: i64[>..] = [];
    var knums: f64[>..] = [];
    var kisnum: bool[>..] = [];
    var ktext_pool: u8[>..] = [];
    var ktoff: i64[>..] = [];
    var ktlen: i64[>..] = [];

    var pos = 0;
    while pos < body.len {
        let rr = find(body[pos..], "<row ");
        if rr < 0 { break; }
        let r0 = pos + rr;
        let rgt = find(body[r0..], ">");
        let re = find(body[r0..], "</row>");
        if rgt < 0 || re < 0 { break; }
        let rtag = body[r0..r0 + rgt + 1];
        let rnum, _ = parse_int(tag_attr(rtag, "r"));
        let rinner = body[r0 + rgt + 1..r0 + re];

        // Extract sort key cell at (rnum-1, key_col0)
        var target_a1: u8[>..] = [];
        make_a1(max(0, rnum - 1), key_col0, target_a1);
        var pat: u8[>..] = [];
        pat.append("<c r=\""); pat.append(target_a1[..]); pat.append("\"");
        var kn = 0.0;
        var isn = false;
        let toff = ktext_pool.len;
        let cp = find(rinner, pat[..]);
        if cp >= 0 {
            let ce = find(rinner[cp..], "</c>");
            if ce > 0 {
                let cblk = rinner[cp..cp + ce];
                let v0 = find(cblk, "<v>");
                let ve = find(cblk, "</v>");
                let t0 = find(cblk, "<t>");
                let te = find(cblk, "</t>");
                if v0 >= 0 && ve > v0 + 3 {
                    let vs = cblk[v0 + 3..ve];
                    let nv, nok = formula::parse_f64_strict(vs);
                    if nok { kn = nv; isn = true; }
                    ktext_pool.append(vs);
                } else if t0 >= 0 && te > t0 + 3 {
                    ktext_pool.append(cblk[t0 + 3..te]);
                }
            }
        }
        rstarts.push(r0);
        rends.push(r0 + re + 6);
        rnums.push(rnum);
        knums.push(kn);
        kisnum.push(isn);
        ktoff.push(toff);
        ktlen.push(ktext_pool.len - toff);
        pos = r0 + re + 6;
    }

    let start_i = if has_header && rstarts.len > 1 { 1 } else { 0 };
    var perm: i64[>..] = [];
    for i in rstarts.len { perm.push(i); }

    // Stable insertion sort on perm[start_i..perm.len]
    var i = start_i + 1;
    while i < perm.len {
        let cur = perm[i];
        var j = i - 1;
        while j >= start_i {
            let prev = perm[j];
            var swap_needed = false;
            if kisnum[prev] && kisnum[cur] {
                swap_needed = if ascending { knums[prev] > knums[cur] } else { knums[prev] < knums[cur] };
            } else {
                let sa = ktext_pool[ktoff[prev]..ktoff[prev] + ktlen[prev]];
                let sb = ktext_pool[ktoff[cur]..ktoff[cur] + ktlen[cur]];
                // Lexicographical byte compare
                var cmp = 0;
                for ci in min(sa.len, sb.len) {
                    if sa[ci] < sb[ci] { cmp = -1; break; }
                    if sa[ci] > sb[ci] { cmp = 1; break; }
                }
                if cmp == 0 { cmp = if sa.len < sb.len { -1 } else if sa.len > sb.len { 1 } else { 0 }; }
                swap_needed = if ascending { cmp > 0 } else { cmp < 0 };
            }
            if !swap_needed { break; }
            perm[j + 1] = perm[j];
            j--;
        }
        perm[j + 1] = cur;
        i++;
    }

    // Rewrite rows in sorted order with renumbered 1-based r="..." & cell refs
    var out: u8[>..] = [];
    out.append(sxml[..sd0 + 11]);
    for pi in perm.len {
        let src_i = perm[pi];
        let target_r = rnums[pi];
        let old_r = rnums[src_i];
        let rfull = body[rstarts[src_i]..rends[src_i]];
        let rgt = find(rfull, ">");
        let rend = find(rfull, "</row>");
        if rgt < 0 || rend < 0 { out.append(rfull); continue; }
        out.append("<row r=\""); format(out, target_r); out.append("\">");
        let inner = rfull[rgt + 1..rend];
        var cp = 0;
        while cp < inner.len {
            let cr = find(inner[cp..], "r=\"");
            if cr < 0 { out.append(inner[cp..]); break; }
            out.append(inner[cp..cp + cr + 3]);
            let qend = find(inner[cp + cr + 3..], "\"");
            if qend < 0 { out.append(inner[cp + cr + 3..]); break; }
            let old_ref = inner[cp + cr + 3..cp + cr + 3 + qend];
            let ri, ci, oka = formula::parse_a1(old_ref);
            if oka && ri + 1 == old_r {
                var na1: u8[>..] = [];
                make_a1(target_r - 1, ci, na1);
                out.append(na1[..]);
            } else {
                out.append(old_ref);
            }
            out.push('"');
            cp = cp + cr + 3 + qend + 1;
        }
        out.append("</row>");
    }
    out.append(sxml[sd1..]);
    return opc::set_part(book, ppath[..], out[..]);
}
