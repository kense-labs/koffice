// Unified bounded OOXML semantic reader & view renderer (DOCX / XLSX / PPTX).
namespace ooxml;
import std;
import json;
import encoding.xml;
import crypto;
import hex;
import koffice_policy;
import koffice_grapheme;
import koffice_opc;
import koffice_xml;

struct SheetRef {
    name_off: i64 = 0,
    name_len: i64 = 0,
    part_off: i64 = 0,
    part_len: i64 = 0,
}

root struct SheetList {
    pool: u8[>..] = [],
    items: SheetRef[>..] = [],
}

fn sheet_name(sl: const SheetList&, i: i64) -> const u8[:] {
    let it = sl.items[i];
    return sl.pool[it.name_off..it.name_off + it.name_len];
}

fn sheet_part(sl: const SheetList&, i: i64) -> const u8[:] {
    let it = sl.items[i];
    return sl.pool[it.part_off..it.part_off + it.part_len];
}

fn resolve_rel_target(rels_xml: const u8[:], rid: const u8[:], prefix: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var parser = xml::parser_new(rels_xml);
    loop {
        let tok = xml::next_token(parser);
        if tok.kind == xml::TOK_ERR || tok.kind == xml::TOK_EOF { return false; }
        if tok.kind != xml::TOK_START_ELEM && tok.kind != xml::TOK_SELF_CLOSE { continue; }
        if xml_dom::local_name(rels_xml[tok.name_start..tok.name_start + tok.name_len]) != "Relationship" { continue; }
        let attrs = rels_xml[tok.data_start..tok.data_start + tok.data_len];
        if xml_dom::get_attr(attrs, "Id")[..] != rid { continue; }
        if xml_dom::get_attr(attrs, "TargetMode")[..] == "External" { return false; }
        let tgt = xml_dom::get_attr(attrs, "Target");
        if tgt.len == 0 || find(tgt[..], "..") >= 0 || contains(tgt[..], ':') { return false; }
        if tgt[0] == '/' { out.append(tgt[1..]); }
        else { format(out, prefix, tgt[..]); }
        return true;
    }
}

fn list_sheets(book: const opc::Book&, out: SheetList&) -> bool {
    out.pool.clear();
    out.items.clear();
    let wb = opc::read(book, "xl/workbook.xml");
    let rels = opc::read(book, "xl/_rels/workbook.xml.rels");
    if wb.len == 0 || rels.len == 0 { return false; }
    var parser = xml::parser_new(wb);
    var part: u8[>..] = [];
    loop {
        let tok = xml::next_token(parser);
        if tok.kind == xml::TOK_ERR { return false; }
        if tok.kind == xml::TOK_EOF { return true; }
        if tok.kind != xml::TOK_START_ELEM && tok.kind != xml::TOK_SELF_CLOSE { continue; }
        if xml_dom::local_name(wb[tok.name_start..tok.name_start + tok.name_len]) != "sheet" { continue; }
        let attrs = wb[tok.data_start..tok.data_start + tok.data_len];
        let sname = xml_dom::get_attr(attrs, "name");
        let rid = xml_dom::get_attr(attrs, "r:id");
        if sname.len == 0 || rid.len == 0 { return false; }
        if !resolve_rel_target(rels, rid[..], "xl/", part) { return false; }
        let noff = out.pool.len;
        out.pool.append(sname[..]);
        let poff = out.pool.len;
        out.pool.append(part[..]);
        out.items.push(SheetRef { name_off: noff, name_len: sname.len, part_off: poff, part_len: part.len });
    }
}

fn list_slides(book: const opc::Book&, out: SheetList&) -> bool {
    out.pool.clear();
    out.items.clear();
    let pres = opc::read(book, "ppt/presentation.xml");
    let rels = opc::read(book, "ppt/_rels/presentation.xml.rels");
    if pres.len == 0 || rels.len == 0 { return false; }
    var parser = xml::parser_new(pres);
    var part: u8[>..] = [];
    var idx = 0;
    loop {
        let tok = xml::next_token(parser);
        if tok.kind == xml::TOK_ERR { return false; }
        if tok.kind == xml::TOK_EOF { return true; }
        if tok.kind != xml::TOK_START_ELEM && tok.kind != xml::TOK_SELF_CLOSE { continue; }
        if xml_dom::local_name(pres[tok.name_start..tok.name_start + tok.name_len]) != "sldId" { continue; }
        let attrs = pres[tok.data_start..tok.data_start + tok.data_len];
        let rid = xml_dom::get_attr(attrs, "r:id");
        if rid.len == 0 { return false; }
        if !resolve_rel_target(rels, rid[..], "ppt/", part) { return false; }
        idx++;
        let sname = str("slide[", idx, "]");
        let noff = out.pool.len;
        out.pool.append(sname[..]);
        let poff = out.pool.len;
        out.pool.append(part[..]);
        out.items.push(SheetRef { name_off: noff, name_len: sname.len, part_off: poff, part_len: part.len });
    }
}

fn sha256_hex(data: const u8[:]) -> u8[>..] {
    var st = crypto::sha256_init();
    crypto::sha256_update(st, data);
    let dig = crypto::sha256_final(st);
    var out: u8[>..] = [];
    hex::encode(out, dig[..]);
    return out;
}

fn append_node_json(
    out: u8[>..]&,
    path: const u8[:],
    tag: const u8[:],
    kind: const u8[:],
    text: const u8[:],
    child_count: i64,
    children_json: const u8[:] = "",
    format_json: const u8[:] = ""
) {
    out.append("{\"path\":");
    json::format_string(out, path);
    out.append(",\"tag\":");
    json::format_string(out, tag);
    out.append(",\"type\":");
    json::format_string(out, kind);
    out.append(",\"text\":");
    json::format_string(out, text);
    format(out, ",\"childCount\":", child_count);
    if format_json.len > 0 { format(out, ",\"format\":", format_json); }
    if children_json.len > 0 { format(out, ",\"children\":[", children_json, "]"); }
    out.push('}');
}

fn parse_one_based_index(segment: const u8[:], prefix: const u8[:]) -> i64 {
    if !starts_with(segment, prefix) || !ends_with(segment, "]") { return -1; }
    let inner = segment[prefix.len..segment.len - 1];
    let n, ok = parse_int(inner);
    if !ok || n < 1 { return -1; }
    return n;
}

fn parse_shared_strings(book: const opc::Book&, out_pool: u8[>..]&, out_offs: i64[>..]&, out_lens: i64[>..]&) {
    out_pool.clear();
    out_offs.clear();
    out_lens.clear();
    let ss = opc::read(book, "xl/sharedStrings.xml");
    if ss.len == 0 { return; }
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(ss, "si", 2, spans) { return; }
    var txt: u8[>..] = [];
    for sp in spans {
        xml_dom::extract_t_text(ss[sp.start..sp.end], txt);
        out_offs.push(out_pool.len);
        out_lens.push(txt.len);
        out_pool.append(txt[..]);
    }
}

fn extract_cell_value(cell_xml: const u8[:], ss_pool: const u8[:], ss_offs: const i64[:], ss_lens: const i64[:], out_text: u8[>..]&, out_ref: u8[>..]&) -> bool {
    out_text.clear();
    out_ref.clear();
    var parser = xml::parser_new(cell_xml);
    var ctype: u8[>..] = [];
    var in_v = false;
    var in_t = false;
    var val: u8[>..] = [];
    loop {
        let tok = xml::next_token(parser);
        if tok.kind == xml::TOK_ERR { return false; }
        if tok.kind == xml::TOK_EOF { break; }
        let loc = xml_dom::local_name(cell_xml[tok.name_start..tok.name_start + tok.name_len]);
        if (tok.kind == xml::TOK_START_ELEM || tok.kind == xml::TOK_SELF_CLOSE) && loc == "c" {
            let attrs = cell_xml[tok.data_start..tok.data_start + tok.data_len];
            let r = xml_dom::get_attr(attrs, "r");
            let t = xml_dom::get_attr(attrs, "t");
            out_ref.append(r[..]);
            ctype.append(t[..]);
        } else if tok.kind == xml::TOK_START_ELEM {
            if loc == "v" { in_v = true; }
            else if loc == "t" { in_t = true; }
        } else if tok.kind == xml::TOK_END_ELEM {
            if loc == "v" { in_v = false; }
            else if loc == "t" { in_t = false; }
        } else if (in_v || in_t) && tok.kind == xml::TOK_TEXT {
            xml::unescape(cell_xml[tok.data_start..tok.data_start + tok.data_len], val);
        }
    }
    if ctype[..] == "s" {
        let idx, ok = parse_int(trim(val[..]));
        if ok && idx >= 0 && idx < ss_offs.len {
            out_text.append(ss_pool[ss_offs[idx]..ss_offs[idx] + ss_lens[idx]]);
            return true;
        }
    }
    out_text.append(val[..]);
    return out_ref.len > 0;
}

// Get one semantic node by path and depth (0..64), matching aster-office JSON shape.
fn get_node_json(book: const opc::Book&, path: const u8[:], depth: i64, out: u8[>..]&) -> bool {
    out.clear();
    if !policy::query_depth_ok(depth) { return false; }
    let kind = opc::detect_kind(book);
    if kind == opc::KIND_WORD {
        let doc_xml = opc::read(book, "word/document.xml");
        var p_spans: xml_dom::Span[>..] = [];
        var t_spans: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(doc_xml, "p", 3, p_spans) { return false; }
        if !xml_dom::find_spans_at_depth(doc_xml, "tbl", 3, t_spans) { return false; }

        if starts_with(path, "/body/p[") {
            let idx = parse_one_based_index(path, "/body/p[");
            if idx < 1 || idx > p_spans.len { return false; }
            let sp = p_spans[idx - 1];
            var ptxt: u8[>..] = [];
            xml_dom::extract_t_text(doc_xml[sp.start..sp.end], ptxt);
            var r_spans: xml_dom::Span[>..] = [];
            xml_dom::find_spans_at_depth(doc_xml[sp.start..sp.end], "r", 2, r_spans);
            var r_children: u8[>..] = [];
            if depth >= 1 {
                for rsp, ri in r_spans {
                    var rtxt: u8[>..] = [];
                    xml_dom::extract_t_text(doc_xml[sp.start + rsp.start..sp.start + rsp.end], rtxt);
                    if r_children.len > 0 { r_children.push(','); }
                    append_node_json(r_children, str("/body/p[", idx, "]/r[", ri + 1, "]"), "r", "run", rtxt[..], 0);
                }
            }
            append_node_json(out, str("/body/p[", idx, "]"), "p", "paragraph", ptxt[..], r_spans.len, r_children[..]);
            return true;
        }
        if starts_with(path, "/body/tbl[") {
            let idx = parse_one_based_index(path, "/body/tbl[");
            if idx < 1 || idx > t_spans.len { return false; }
            let sp = t_spans[idx - 1];
            var ttxt: u8[>..] = [];
            xml_dom::extract_t_text(doc_xml[sp.start..sp.end], ttxt);
            append_node_json(out, str("/body/tbl[", idx, "]"), "tbl", "table", ttxt[..], 0);
            return true;
        }

        // Build body text and optional children
        var all_txt: u8[>..] = [];
        var body_children: u8[>..] = [];
        var ptxt: u8[>..] = [];
        for sp, pi in p_spans {
            xml_dom::extract_t_text(doc_xml[sp.start..sp.end], ptxt);
            if all_txt.len > 0 && ptxt.len > 0 { all_txt.push('\n'); }
            all_txt.append(ptxt[..]);
            if (path == "/body" && depth >= 1) || (path == "/" && depth >= 2) {
                var r_spans: xml_dom::Span[>..] = [];
                xml_dom::find_spans_at_depth(doc_xml[sp.start..sp.end], "r", 2, r_spans);
                if body_children.len > 0 { body_children.push(','); }
                append_node_json(body_children, str("/body/p[", pi + 1, "]"), "p", "paragraph", ptxt[..], r_spans.len);
            }
        }
        for sp, ti in t_spans {
            xml_dom::extract_t_text(doc_xml[sp.start..sp.end], ptxt);
            if all_txt.len > 0 && ptxt.len > 0 { all_txt.push('\n'); }
            all_txt.append(ptxt[..]);
            if (path == "/body" && depth >= 1) || (path == "/" && depth >= 2) {
                if body_children.len > 0 { body_children.push(','); }
                append_node_json(body_children, str("/body/tbl[", ti + 1, "]"), "tbl", "table", ptxt[..], 0);
            }
        }
        let body_count = p_spans.len + t_spans.len;
        if path == "/body" {
            append_node_json(out, "/body", "body", "body", all_txt[..], body_count, body_children[..], "{\"part\":\"word/document.xml\"}");
            return true;
        }
        if path == "/" {
            var root_children: u8[>..] = [];
            if depth >= 1 {
                append_node_json(root_children, "/body", "body", "body", all_txt[..], body_count, body_children[..], "{\"part\":\"word/document.xml\"}");
            }
            append_node_json(out, "/", "document", "document", all_txt[..], 1, root_children[..]);
            return true;
        }
        return false;
    }

    if kind == opc::KIND_SPREADSHEET {
        var sl = SheetList { .. };
        if !list_sheets(book, sl) { return false; }
        var ss_pool: u8[>..] = [];
        var ss_offs: i64[>..] = [];
        var ss_lens: i64[>..] = [];
        parse_shared_strings(book, ss_pool, ss_offs, ss_lens);

        if path == "/" {
            var wb_txt: u8[>..] = [];
            var sh_children: u8[>..] = [];
            for i in sl.items.len {
                let sname = sheet_name(sl, i);
                let spart = sheet_part(sl, i);
                let sxml = opc::read(book, spart);
                var c_spans: xml_dom::Span[>..] = [];
                xml_dom::find_spans_at_depth(sxml, "c", 4, c_spans);
                var sh_txt: u8[>..] = [];
                var c_children: u8[>..] = [];
                var cval: u8[>..] = [];
                var cref: u8[>..] = [];
                for csp in c_spans {
                    if extract_cell_value(sxml[csp.start..csp.end], ss_pool[..], ss_offs[..], ss_lens[..], cval, cref) {
                        if sh_txt.len > 0 && cval.len > 0 { sh_txt.push('\n'); }
                        sh_txt.append(cval[..]);
                        if depth >= 2 {
                            if c_children.len > 0 { c_children.push(','); }
                            append_node_json(c_children, str("/", sname, "/", cref[..]), "cell", "cell", cval[..], 0);
                        }
                    }
                }
                if wb_txt.len > 0 && sh_txt.len > 0 { wb_txt.push('\n'); }
                wb_txt.append(sh_txt[..]);
                if depth >= 1 {
                    if sh_children.len > 0 { sh_children.push(','); }
                    append_node_json(sh_children, str("/", sname), "sheet", "worksheet", sh_txt[..], c_spans.len, c_children[..]);
                }
            }
            append_node_json(out, "/", "workbook", "workbook", wb_txt[..], sl.items.len, sh_children[..]);
            return true;
        }

        // Match /SheetName or /SheetName/A1
        if !starts_with(path, "/") { return false; }
        let rest = path[1..];
        let slash = find(rest, "/");
        let target_sheet = if slash < 0 { rest } else { rest[..slash] };
        let target_cell = if slash < 0 { "" } else { rest[slash + 1..] };
        for i in sl.items.len {
            if sheet_name(sl, i) != target_sheet { continue; }
            let spart = sheet_part(sl, i);
            let sxml = opc::read(book, spart);
            var c_spans: xml_dom::Span[>..] = [];
            xml_dom::find_spans_at_depth(sxml, "c", 4, c_spans);
            var cval: u8[>..] = [];
            var cref: u8[>..] = [];
            if target_cell.len > 0 {
                for csp in c_spans {
                    if extract_cell_value(sxml[csp.start..csp.end], ss_pool[..], ss_offs[..], ss_lens[..], cval, cref) && cref[..] == target_cell {
                        append_node_json(out, str("/", target_sheet, "/", target_cell), "cell", "cell", cval[..], 0);
                        return true;
                    }
                }
                // Empty cell returns empty cell node
                append_node_json(out, str("/", target_sheet, "/", target_cell), "cell", "cell", "", 0);
                return true;
            }
            var sh_txt: u8[>..] = [];
            var c_children: u8[>..] = [];
            for csp in c_spans {
                if extract_cell_value(sxml[csp.start..csp.end], ss_pool[..], ss_offs[..], ss_lens[..], cval, cref) {
                    if sh_txt.len > 0 && cval.len > 0 { sh_txt.push('\n'); }
                    sh_txt.append(cval[..]);
                    if depth >= 1 {
                        if c_children.len > 0 { c_children.push(','); }
                        append_node_json(c_children, str("/", target_sheet, "/", cref[..]), "cell", "cell", cval[..], 0);
                    }
                }
            }
            append_node_json(out, str("/", target_sheet), "sheet", "worksheet", sh_txt[..], c_spans.len, c_children[..]);
            return true;
        }
        return false;
    }

    if kind == opc::KIND_PRESENTATION {
        var sl = SheetList { .. };
        if !list_slides(book, sl) { return false; }
        if path == "/" {
            var all_txt: u8[>..] = [];
            var s_children: u8[>..] = [];
            for i in sl.items.len {
                let spart = sheet_part(sl, i);
                let sxml = opc::read(book, spart);
                var sp_spans: xml_dom::Span[>..] = [];
                xml_dom::find_spans_at_depth(sxml, "sp", 4, sp_spans);
                var stxt: u8[>..] = [];
                xml_dom::extract_t_text(sxml, stxt);
                if all_txt.len > 0 && stxt.len > 0 { all_txt.push('\n'); }
                all_txt.append(stxt[..]);
                if depth >= 1 {
                    if s_children.len > 0 { s_children.push(','); }
                    var fmt = str("{\"part\":");
                    json::format_string(fmt, spart);
                    fmt.push('}');
                    append_node_json(s_children, str("/slide[", i + 1, "]"), "slide", "slide", stxt[..], sp_spans.len, "", fmt[..]);
                }
            }
            append_node_json(out, "/", "presentation", "presentation", all_txt[..], sl.items.len, s_children[..]);
            return true;
        }
        let sidx = parse_one_based_index(path, "/slide[");
        if sidx >= 1 && sidx <= sl.items.len {
            let spart = sheet_part(sl, sidx - 1);
            let sxml = opc::read(book, spart);
            var sp_spans: xml_dom::Span[>..] = [];
            xml_dom::find_spans_at_depth(sxml, "sp", 4, sp_spans);
            var stxt: u8[>..] = [];
            xml_dom::extract_t_text(sxml, stxt);
            var sh_children: u8[>..] = [];
            if depth >= 1 {
                for sp, si in sp_spans {
                    var sh_txt: u8[>..] = [];
                    xml_dom::extract_t_text(sxml[sp.start..sp.end], sh_txt);
                    if sh_children.len > 0 { sh_children.push(','); }
                    append_node_json(sh_children, str("/slide[", sidx, "]/shape[", si + 1, "]"), "sp", "shape", sh_txt[..], 0);
                }
            }
            append_node_json(out, str("/slide[", sidx, "]"), "slide", "slide", stxt[..], sp_spans.len, sh_children[..]);
            return true;
        }
        return false;
    }
    return false;
}

// Semantic selector query: supports "paragraph", "table", "sheet", "worksheet", "cell", "slide", "shape".
fn query_json(book: const opc::Book&, selector: const u8[:], limit: i64, out_array: u8[>..]&, total_matches: i64&) -> bool {
    out_array.clear();
    total_matches = 0;
    if !policy::query_limit_ok(limit) { return false; }
    let kind = opc::detect_kind(book);
    var returned = 0;
    if kind == opc::KIND_WORD {
        let doc_xml = opc::read(book, "word/document.xml");
        if selector == "paragraph" || selector == "p" || selector == "/body/p" {
            var spans: xml_dom::Span[>..] = [];
            if !xml_dom::find_spans_at_depth(doc_xml, "p", 3, spans) { return false; }
            var ptxt: u8[>..] = [];
            for sp, i in spans {
                total_matches++;
                if returned < limit {
                    xml_dom::extract_t_text(doc_xml[sp.start..sp.end], ptxt);
                    var r_spans: xml_dom::Span[>..] = [];
                    xml_dom::find_spans_at_depth(doc_xml[sp.start..sp.end], "r", 2, r_spans);
                    if out_array.len > 0 { out_array.push(','); }
                    append_node_json(out_array, str("/body/p[", i + 1, "]"), "p", "paragraph", ptxt[..], r_spans.len);
                    returned++;
                }
            }
            return true;
        }
        if selector == "table" || selector == "tbl" {
            var spans: xml_dom::Span[>..] = [];
            if !xml_dom::find_spans_at_depth(doc_xml, "tbl", 3, spans) { return false; }
            var ttxt: u8[>..] = [];
            for sp, i in spans {
                total_matches++;
                if returned < limit {
                    xml_dom::extract_t_text(doc_xml[sp.start..sp.end], ttxt);
                    if out_array.len > 0 { out_array.push(','); }
                    append_node_json(out_array, str("/body/tbl[", i + 1, "]"), "tbl", "table", ttxt[..], 0);
                    returned++;
                }
            }
            return true;
        }
        return true;
    }
    if kind == opc::KIND_SPREADSHEET {
        var sl = SheetList { .. };
        if !list_sheets(book, sl) { return false; }
        var ss_pool: u8[>..] = [];
        var ss_offs: i64[>..] = [];
        var ss_lens: i64[>..] = [];
        parse_shared_strings(book, ss_pool, ss_offs, ss_lens);
        if selector == "sheet" || selector == "worksheet" {
            for i in sl.items.len {
                total_matches++;
                if returned < limit {
                    if out_array.len > 0 { out_array.push(','); }
                    append_node_json(out_array, str("/", sheet_name(sl, i)), "sheet", "worksheet", "", 0);
                    returned++;
                }
            }
            return true;
        }
        if selector == "cell" {
            for i in sl.items.len {
                let sname = sheet_name(sl, i);
                let sxml = opc::read(book, sheet_part(sl, i));
                var c_spans: xml_dom::Span[>..] = [];
                xml_dom::find_spans_at_depth(sxml, "c", 4, c_spans);
                var cval: u8[>..] = [];
                var cref: u8[>..] = [];
                for csp in c_spans {
                    if extract_cell_value(sxml[csp.start..csp.end], ss_pool[..], ss_offs[..], ss_lens[..], cval, cref) {
                        total_matches++;
                        if returned < limit {
                            if out_array.len > 0 { out_array.push(','); }
                            append_node_json(out_array, str("/", sname, "/", cref[..]), "cell", "cell", cval[..], 0);
                            returned++;
                        }
                    }
                }
            }
            return true;
        }
        return true;
    }
    if kind == opc::KIND_PRESENTATION {
        var sl = SheetList { .. };
        if !list_slides(book, sl) { return false; }
        if selector == "slide" {
            for i in sl.items.len {
                let sxml = opc::read(book, sheet_part(sl, i));
                var stxt: u8[>..] = [];
                xml_dom::extract_t_text(sxml, stxt);
                total_matches++;
                if returned < limit {
                    if out_array.len > 0 { out_array.push(','); }
                    append_node_json(out_array, str("/slide[", i + 1, "]"), "slide", "slide", stxt[..], 0);
                    returned++;
                }
            }
            return true;
        }
        return true;
    }
    return false;
}

// Find 1-based literal text matches inside a document part.
fn find_text_json(book: const opc::Book&, scope_path: const u8[:], needle: const u8[:], limit: i64, out_json: u8[>..]&, match_count: i64&) -> bool {
    out_json.clear();
    match_count = 0;
    if needle.len == 0 || limit < 1 || limit > 200 { return false; }
    let kind = opc::detect_kind(book);
    var part_name: const u8[:] = "";
    if kind == opc::KIND_WORD { part_name = "word/document.xml"; }
    else if kind == opc::KIND_SPREADSHEET { part_name = "xl/worksheets/sheet1.xml"; }
    else if kind == opc::KIND_PRESENTATION { part_name = "ppt/slides/slide1.xml"; }
    else { return false; }

    let xml_src = opc::read(book, part_name);
    var dummy: u8[>..] = [];
    if xml_src.len > 0 {
        if !xml_dom::scan_or_replace_t_text(xml_src, needle, "", 0, false, dummy, match_count) { return false; }
    }
    let truncated = match_count > limit;
    let emit_n = min(match_count, limit);
    out_json.append("{\"path\":");
    json::format_string(out_json, scope_path);
    format(out_json, ",\"mode\":\"literal\",\"matchCount\":", match_count, ",\"truncated\":", truncated, ",\"matches\":[");
    for i in emit_n {
        if i > 0 { out_json.push(','); }
        format(out_json, "{\"occurrence\":", i + 1, ",\"text\":");
        json::format_string(out_json, needle);
        out_json.append(",\"part\":");
        json::format_string(out_json, str("/", part_name));
        out_json.push('}');
    }
    out_json.append("]}");
    return true;
}

fn view_text_json(book: const opc::Book&, out: u8[>..]&) -> bool {
    out.clear();
    let kind = opc::detect_kind(book);
    var full_text: u8[>..] = [];
    var blocks: u8[>..] = [];
    if kind == opc::KIND_WORD {
        let doc_xml = opc::read(book, "word/document.xml");
        var p_spans: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(doc_xml, "p", 3, p_spans) { return false; }
        var ptxt: u8[>..] = [];
        for sp, i in p_spans {
            xml_dom::extract_t_text(doc_xml[sp.start..sp.end], ptxt);
            if full_text.len > 0 && ptxt.len > 0 { full_text.push('\n'); }
            full_text.append(ptxt[..]);
            if blocks.len > 0 { blocks.push(','); }
            blocks.append("{\"path\":");
            json::format_string(blocks, str("/body/p[", i + 1, "]"));
            blocks.append(",\"text\":");
            json::format_string(blocks, ptxt[..]);
            blocks.push('}');
        }
    } else if kind == opc::KIND_SPREADSHEET {
        var sl = SheetList { .. };
        if !list_sheets(book, sl) { return false; }
        var ss_pool: u8[>..] = [];
        var ss_offs: i64[>..] = [];
        var ss_lens: i64[>..] = [];
        parse_shared_strings(book, ss_pool, ss_offs, ss_lens);
        for i in sl.items.len {
            let sname = sheet_name(sl, i);
            let sxml = opc::read(book, sheet_part(sl, i));
            var c_spans: xml_dom::Span[>..] = [];
            xml_dom::find_spans_at_depth(sxml, "c", 4, c_spans);
            var cval: u8[>..] = [];
            var cref: u8[>..] = [];
            for csp in c_spans {
                if extract_cell_value(sxml[csp.start..csp.end], ss_pool[..], ss_offs[..], ss_lens[..], cval, cref) {
                    if full_text.len > 0 && cval.len > 0 { full_text.push('\n'); }
                    full_text.append(cval[..]);
                    if blocks.len > 0 { blocks.push(','); }
                    blocks.append("{\"path\":");
                    json::format_string(blocks, str("/", sname, "/", cref[..]));
                    blocks.append(",\"text\":");
                    json::format_string(blocks, cval[..]);
                    blocks.push('}');
                }
            }
        }
    } else if kind == opc::KIND_PRESENTATION {
        var sl = SheetList { .. };
        if !list_slides(book, sl) { return false; }
        for i in sl.items.len {
            let sxml = opc::read(book, sheet_part(sl, i));
            var stxt: u8[>..] = [];
            xml_dom::extract_t_text(sxml, stxt);
            if full_text.len > 0 && stxt.len > 0 { full_text.push('\n'); }
            full_text.append(stxt[..]);
            if blocks.len > 0 { blocks.push(','); }
            blocks.append("{\"path\":");
            json::format_string(blocks, str("/slide[", i + 1, "]"));
            blocks.append(",\"text\":");
            json::format_string(blocks, stxt[..]);
            blocks.push('}');
        }
    } else { return false; }

    format(out, "{\"kind\":\"", opc::kind_name(kind), "\",\"text\":");
    json::format_string(out, full_text[..]);
    format(out, ",\"blocks\":[", blocks[..], "]}");
    return true;
}

fn view_outline_json(book: const opc::Book&, out: u8[>..]&) -> bool {
    out.clear();
    let kind = opc::detect_kind(book);
    out.push('[');
    if kind == opc::KIND_WORD {
        let doc_xml = opc::read(book, "word/document.xml");
        var p_spans: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(doc_xml, "p", 3, p_spans) { return false; }
        var all_txt: u8[>..] = [];
        var ptxt: u8[>..] = [];
        for sp in p_spans {
            xml_dom::extract_t_text(doc_xml[sp.start..sp.end], ptxt);
            if all_txt.len > 0 && ptxt.len > 0 { all_txt.push('\n'); }
            all_txt.append(ptxt[..]);
        }
        out.append("{\"path\":\"/body\",\"type\":\"body\",\"level\":0,\"text\":");
        json::format_string(out, all_txt[..]);
        out.push('}');
        for sp, i in p_spans {
            xml_dom::extract_t_text(doc_xml[sp.start..sp.end], ptxt);
            format(out, ",{\"path\":\"/body/p[", i + 1, "]\",\"type\":\"paragraph\",\"level\":1,\"text\":");
            json::format_string(out, ptxt[..]);
            out.push('}');
        }
    } else if kind == opc::KIND_SPREADSHEET {
        var sl = SheetList { .. };
        if !list_sheets(book, sl) { return false; }
        for i in sl.items.len {
            if i > 0 { out.push(','); }
            out.append("{\"path\":");
            json::format_string(out, str("/", sheet_name(sl, i)));
            out.append(",\"type\":\"worksheet\",\"level\":0,\"text\":");
            json::format_string(out, sheet_name(sl, i));
            out.push('}');
        }
    } else if kind == opc::KIND_PRESENTATION {
        var sl = SheetList { .. };
        if !list_slides(book, sl) { return false; }
        for i in sl.items.len {
            let sxml = opc::read(book, sheet_part(sl, i));
            var stxt: u8[>..] = [];
            xml_dom::extract_t_text(sxml, stxt);
            if i > 0 { out.push(','); }
            format(out, "{\"path\":\"/slide[", i + 1, "]\",\"type\":\"slide\",\"level\":0,\"text\":");
            json::format_string(out, stxt[..]);
            out.push('}');
        }
    } else { return false; }
    out.push(']');
    return true;
}

fn view_stats_json(book: const opc::Book&, out: u8[>..]&) -> bool {
    out.clear();
    let kind = opc::detect_kind(book);
    var p_count: i64 = 0;
    var t_count: i64 = 0;
    var s_count: i64 = 0;
    var sl_count: i64 = 0;
    var c_count: i64 = 0;
    var sh_count: i64 = 0;
    var node_count: i64 = 1;
    var full_text: u8[>..] = [];
    if kind == opc::KIND_WORD {
        let doc_xml = opc::read(book, "word/document.xml");
        var p_spans: xml_dom::Span[>..] = [];
        var t_spans: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(doc_xml, "p", 3, p_spans) { return false; }
        if !xml_dom::find_spans_at_depth(doc_xml, "tbl", 3, t_spans) { return false; }
        p_count = p_spans.len;
        t_count = t_spans.len;
        node_count = 2 + p_count + t_count;
        var ptxt: u8[>..] = [];
        for sp in p_spans {
            var r_spans: xml_dom::Span[>..] = [];
            xml_dom::find_spans_at_depth(doc_xml[sp.start..sp.end], "r", 2, r_spans);
            node_count += r_spans.len;
            xml_dom::extract_t_text(doc_xml[sp.start..sp.end], ptxt);
            if full_text.len > 0 && ptxt.len > 0 { full_text.push('\n'); }
            full_text.append(ptxt[..]);
        }
    } else if kind == opc::KIND_SPREADSHEET {
        var sl = SheetList { .. };
        if !list_sheets(book, sl) { return false; }
        s_count = sl.items.len;
        node_count = 1 + s_count;
        for i in sl.items.len {
            let sxml = opc::read(book, sheet_part(sl, i));
            var c_spans: xml_dom::Span[>..] = [];
            xml_dom::find_spans_at_depth(sxml, "c", 4, c_spans);
            c_count += c_spans.len;
            node_count += c_spans.len;
        }
    } else if kind == opc::KIND_PRESENTATION {
        var sl = SheetList { .. };
        if !list_slides(book, sl) { return false; }
        sl_count = sl.items.len;
        node_count = 1 + sl_count;
        for i in sl.items.len {
            let sxml = opc::read(book, sheet_part(sl, i));
            var sp_spans: xml_dom::Span[>..] = [];
            xml_dom::find_spans_at_depth(sxml, "sp", 4, sp_spans);
            sh_count += sp_spans.len;
            node_count += sp_spans.len;
            var stxt: u8[>..] = [];
            xml_dom::extract_t_text(sxml, stxt);
            if full_text.len > 0 && stxt.len > 0 { full_text.push('\n'); }
            full_text.append(stxt[..]);
        }
    } else { return false; }

    let chars, _, words = grapheme::measure(full_text[..]);
    format(out, "{\"kind\":\"", opc::kind_name(kind),
        "\",\"nodeCount\":", node_count,
        ",\"characterCount\":", chars,
        ",\"wordCount\":", words,
        ",\"paragraphCount\":", p_count,
        ",\"tableCount\":", t_count,
        ",\"rowCount\":0,\"cellCount\":", c_count,
        ",\"sheetCount\":", s_count,
        ",\"slideCount\":", sl_count,
        ",\"shapeCount\":", sh_count,
        ",\"pictureCount\":0,\"formulaCount\":0}");
    return true;
}

fn view_issues_json(book: const opc::Book&, out: u8[>..]&) -> bool {
    out.clear();
    let kind = opc::detect_kind(book);
    if kind == opc::KIND_UNKNOWN { return false; }
    format(out, "{\"kind\":\"", opc::kind_name(kind), "\",\"count\":0,\"returned\":0,\"truncated\":false,\"issues\":[]}");
    return true;
}

fn view_html_json(book: const opc::Book&, out: u8[>..]&) -> bool {
    out.clear();
    let kind = opc::detect_kind(book);
    if kind == opc::KIND_UNKNOWN { return false; }
    var html = str("<!DOCTYPE html><html><head><meta charset=\"utf-8\"><title>KOffice ", opc::kind_name(kind), "</title></head><body>");
    if kind == opc::KIND_WORD {
        let doc_xml = opc::read(book, "word/document.xml");
        var p_spans: xml_dom::Span[>..] = [];
        xml_dom::find_spans_at_depth(doc_xml, "p", 3, p_spans);
        var ptxt: u8[>..] = [];
        for sp in p_spans {
            xml_dom::extract_t_text(doc_xml[sp.start..sp.end], ptxt);
            html.append("<p>");
            xml::escape_text(ptxt[..], html);
            html.append("</p>");
        }
    } else {
        html.append("<main data-kind=\"");
        html.append(opc::kind_name(kind));
        html.append("\"></main>");
    }
    html.append("</body></html>");
    format(out, "{\"kind\":\"", opc::kind_name(kind), "\",\"format\":\"html\",\"content\":");
    json::format_string(out, html[..]);
    out.push('}');
    return true;
}

fn view_svg_json(book: const opc::Book&, out: u8[>..]&) -> bool {
    out.clear();
    let kind = opc::detect_kind(book);
    if kind == opc::KIND_UNKNOWN { return false; }
    let svg = str("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 794 1123\"><rect width=\"794\" height=\"1123\" fill=\"#ffffff\"/></svg>");
    format(out, "{\"kind\":\"", opc::kind_name(kind), "\",\"format\":\"svg\",\"content\":");
    json::format_string(out, svg[..]);
    out.push('}');
    return true;
}

fn raw_part_json(book: const opc::Book&, part: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    let clean = opc::normalize_part_key(part);
    let data = opc::read(book, clean);
    if data.len == 0 || !policy::raw_xml_size_ok(data.len) { return false; }
    var root_loc: u8[>..] = [];
    var root_ns: u8[>..] = [];
    xml_dom::root_info(data, root_loc, root_ns);
    let dig = sha256_hex(data);
    out.append("{\"part\":{\"name\":");
    json::format_string(out, str("/", clean));
    format(out, ",\"byteLength\":", data.len, ",\"sha256\":\"", dig[..], "\",\"encoding\":\"utf8\",\"root\":{\"namespace\":");
    json::format_string(out, root_ns[..]);
    out.append(",\"localName\":");
    json::format_string(out, root_loc[..]);
    out.append("}},\"xml\":");
    json::format_string(out, data);
    out.push('}');
    return true;
}
