// Lossless OOXML mutation engine: add, set, replace-text, remove, swap, move,
// copy, raw-set, template merge, and all-or-nothing atomic batch execution.
namespace ooxml_edit;
import std;
import json;
import encoding.xml;
import koffice_policy;
import koffice_opc;
import koffice_xml;
import .semantic;

// Insert a new <w:p> into word/document.xml before <w:sectPr> or </w:body>.
fn add_paragraph(book: opc::Book&, text: const u8[:], out_path: u8[>..]&, out_node: u8[>..]&) -> bool {
    out_path.clear();
    out_node.clear();
    let doc = opc::read(book, "word/document.xml");
    if doc.len == 0 { return false; }
    var p_spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(doc, "p", 3, p_spans) { return false; }

    var insert_at = find(doc, "<w:sectPr");
    if insert_at < 0 { insert_at = find(doc, "</w:body>"); }
    if insert_at < 0 { return false; }

    var new_p = str("<w:p><w:r><w:t xml:space=\"preserve\">");
    xml::escape_text(text, new_p);
    new_p.append("</w:t></w:r></w:p>");

    var updated: u8[>..] = [];
    updated.append(doc[..insert_at]);
    updated.append(new_p[..]);
    updated.append(doc[insert_at..]);
    if !opc::set_part(book, "word/document.xml", updated[..]) { return false; }

    let idx = p_spans.len + 1;
    format(out_path, "/body/p[", idx, "]");
    return ooxml::get_node_json(book, out_path[..], 1, out_node);
}

// Add a new blank slide to a PPTX presentation, updating relationships and content types.
fn add_slide(book: opc::Book&, out_path: u8[>..]&, out_node: u8[>..]&) -> bool {
    out_path.clear();
    out_node.clear();
    let pres = opc::read(book, "ppt/presentation.xml");
    let prels = opc::read(book, "ppt/_rels/presentation.xml.rels");
    let ctypes = opc::read(book, "[Content_Types].xml");
    if pres.len == 0 || prels.len == 0 || ctypes.len == 0 { return false; }

    var sl = ooxml::SheetList { .. };
    if !ooxml::list_slides(book, sl) { return false; }
    let next_idx = sl.items.len + 1;
    let slide_id = 255 + next_idx;
    let rid_num = next_idx + 10;
    let part_key = str("ppt/slides/slide", next_idx, ".xml");
    let rels_key = str("ppt/slides/_rels/slide", next_idx, ".xml.rels");

    let ns = str(" xmlns:p=\"", markup::PPT_NS, "\" xmlns:r=\"", opc::R, "\" xmlns:a=\"", markup::DRAW_NS, "\" ");
    let slide_xml = str(opc::XML, "<p:sld", ns[..], "><p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/></p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>");
    let slide_rels = opc::relations(opc::relation(1, "slideLayout", "../slideLayouts/slideLayout1.xml"));

    // Update ppt/presentation.xml <p:sldIdLst>
    var new_pres: u8[>..] = [];
    let empty_lst = find(pres, "<p:sldIdLst/>");
    let close_lst = find(pres, "</p:sldIdLst>");
    if empty_lst >= 0 {
        new_pres.append(pres[..empty_lst]);
        format(new_pres, "<p:sldIdLst><p:sldId id=\"", slide_id, "\" r:id=\"rId", rid_num, "\"/></p:sldIdLst>");
        new_pres.append(pres[empty_lst + 13..]);
    } else if close_lst >= 0 {
        new_pres.append(pres[..close_lst]);
        format(new_pres, "<p:sldId id=\"", slide_id, "\" r:id=\"rId", rid_num, "\"/>");
        new_pres.append(pres[close_lst..]);
    } else {
        return false;
    }

    // Update presentation.xml.rels
    let rel_close = find(prels, "</Relationships>");
    if rel_close < 0 { return false; }
    var new_prels: u8[>..] = [];
    new_prels.append(prels[..rel_close]);
    new_prels.append(opc::relation(rid_num, "slide", str("slides/slide", next_idx, ".xml"))[..]);
    new_prels.append(prels[rel_close..]);

    // Update [Content_Types].xml
    let ct_close = find(ctypes, "</Types>");
    if ct_close < 0 { return false; }
    var new_ct: u8[>..] = [];
    new_ct.append(ctypes[..ct_close]);
    new_ct.append(opc::override(part_key[..], "presentationml.slide")[..]);
    new_ct.append(ctypes[ct_close..]);

    if !opc::set_part(book, part_key[..], slide_xml[..]) ||
       !opc::set_part(book, rels_key[..], slide_rels[..]) ||
       !opc::set_part(book, "ppt/presentation.xml", new_pres[..]) ||
       !opc::set_part(book, "ppt/_rels/presentation.xml.rels", new_prels[..]) ||
       !opc::set_part(book, "[Content_Types].xml", new_ct[..]) {
        return false;
    }

    format(out_path, "/slide[", next_idx, "]");
    return ooxml::get_node_json(book, out_path[..], 1, out_node);
}

// Parse A1 cell address into 1-based row number (returns -1 if invalid).
fn parse_cell_row(addr: const u8[:]) -> i64 {
    if addr.len < 2 || addr.len > 12 { return -1; }
    var i = 0;
    while i < addr.len && ((addr[i] >= 'A' && addr[i] <= 'Z') || (addr[i] >= 'a' && addr[i] <= 'z')) { i++; }
    if i == 0 || i == addr.len { return -1; }
    let r, ok = parse_int(addr[i..]);
    if !ok || r < 1 || r > 1048576 { return -1; }
    return r;
}

// Set text or numeric value on a Word paragraph (/body/p[N]) or Spreadsheet cell (/Sheet/A1).
fn set_value(book: opc::Book&, path: const u8[:], value: const u8[:], is_number: bool, out_node: u8[>..]&) -> bool {
    out_node.clear();
    let kind = opc::detect_kind(book);
    if kind == opc::KIND_WORD {
        let idx = ooxml::parse_one_based_index(path, "/body/p[");
        if idx < 1 { return false; }
        let doc = opc::read(book, "word/document.xml");
        var p_spans: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(doc, "p", 3, p_spans) || idx > p_spans.len { return false; }
        var new_p = str("<w:p><w:r><w:t xml:space=\"preserve\">");
        xml::escape_text(value, new_p);
        new_p.append("</w:t></w:r></w:p>");
        var updated: u8[>..] = [];
        xml_dom::replace_span(doc, p_spans[idx - 1], new_p[..], updated);
        if !opc::set_part(book, "word/document.xml", updated[..]) { return false; }
        return ooxml::get_node_json(book, path, 1, out_node);
    }

    if kind == opc::KIND_SPREADSHEET {
        if !starts_with(path, "/") { return false; }
        let rest = path[1..];
        let slash = find(rest, "/");
        if slash <= 0 || slash + 1 >= rest.len { return false; }
        let sname = rest[..slash];
        let cell_ref = rest[slash + 1..];
        let row_num = parse_cell_row(cell_ref);
        if row_num < 1 { return false; }

        var sl = ooxml::SheetList { .. };
        if !ooxml::list_sheets(book, sl) { return false; }
        var spart: u8[>..] = [];
        for i in sl.items.len {
            if ooxml::sheet_name(sl, i) == sname {
                spart.append(ooxml::sheet_part(sl, i));
                break;
            }
        }
        if spart.len == 0 { return false; }
        let sxml = opc::read(book, spart[..]);
        if sxml.len == 0 { return false; }

        var cell_xml: u8[>..] = [];
        if is_number {
            format(cell_xml, "<c r=\"", cell_ref, "\" t=\"n\"><v>", value, "</v></c>");
        } else {
            format(cell_xml, "<c r=\"", cell_ref, "\" t=\"inlineStr\"><is><t xml:space=\"preserve\">");
            xml::escape_text(value, cell_xml);
            cell_xml.append("</t></is></c>");
        }

        // Replace existing cell if present
        var c_spans: xml_dom::Span[>..] = [];
        xml_dom::find_spans_at_depth(sxml, "c", 4, c_spans);
        for csp in c_spans {
            if find(sxml[csp.start..csp.end], str("r=\"", cell_ref, "\"")) >= 0 {
                var updated: u8[>..] = [];
                xml_dom::replace_span(sxml, csp, cell_xml[..], updated);
                if !opc::set_part(book, spart[..], updated[..]) { return false; }
                return ooxml::get_node_json(book, path, 1, out_node);
            }
        }

        // Insert new row + cell into <sheetData>
        var updated: u8[>..] = [];
        let empty_sd = find(sxml, "<sheetData/>");
        let close_sd = find(sxml, "</sheetData>");
        if empty_sd >= 0 {
            updated.append(sxml[..empty_sd]);
            format(updated, "<sheetData><row r=\"", row_num, "\">", cell_xml[..], "</row></sheetData>");
            updated.append(sxml[empty_sd + 12..]);
        } else if close_sd >= 0 {
            updated.append(sxml[..close_sd]);
            format(updated, "<row r=\"", row_num, "\">", cell_xml[..], "</row>");
            updated.append(sxml[close_sd..]);
        } else {
            return false;
        }
        if !opc::set_part(book, spart[..], updated[..]) { return false; }
        return ooxml::get_node_json(book, path, 1, out_node);
    }
    return false;
}

// Replace literal text inside <*:t> text runs while preserving all XML markup.
fn replace_text(book: opc::Book&, scope_path: const u8[:], needle: const u8[:], replacement: const u8[:], occurrence: i64, out_matches: i64&, out_part: u8[>..]&) -> bool {
    out_matches = 0;
    out_part.clear();
    let kind = opc::detect_kind(book);
    var part_key: const u8[:] = "";
    if kind == opc::KIND_WORD { part_key = "word/document.xml"; }
    else if kind == opc::KIND_SPREADSHEET { part_key = "xl/worksheets/sheet1.xml"; }
    else if kind == opc::KIND_PRESENTATION { part_key = "ppt/slides/slide1.xml"; }
    else { return false; }
    let src = opc::read(book, part_key);
    if src.len == 0 { return false; }
    var updated: u8[>..] = [];
    if !xml_dom::scan_or_replace_t_text(src, needle, replacement, occurrence, true, updated, out_matches) {
        return false;
    }
    if out_matches > 0 {
        if !opc::set_part(book, part_key, updated[..]) { return false; }
        format(out_part, "/", part_key);
    }
    return true;
}

// Remove a paragraph or table node from word/document.xml.
fn remove_node(book: opc::Book&, path: const u8[:]) -> bool {
    let kind = opc::detect_kind(book);
    if kind != opc::KIND_WORD { return false; }
    let doc = opc::read(book, "word/document.xml");
    var idx = ooxml::parse_one_based_index(path, "/body/p[");
    if idx >= 1 {
        var spans: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(doc, "p", 3, spans) || idx > spans.len { return false; }
        var updated: u8[>..] = [];
        xml_dom::replace_span(doc, spans[idx - 1], "", updated);
        return opc::set_part(book, "word/document.xml", updated[..]);
    }
    idx = ooxml::parse_one_based_index(path, "/body/tbl[");
    if idx >= 1 {
        var spans: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(doc, "tbl", 3, spans) || idx > spans.len { return false; }
        var updated: u8[>..] = [];
        xml_dom::replace_span(doc, spans[idx - 1], "", updated);
        return opc::set_part(book, "word/document.xml", updated[..]);
    }
    return false;
}

// Swap two paragraphs in word/document.xml.
fn swap_nodes(book: opc::Book&, path1: const u8[:], path2: const u8[:]) -> bool {
    let kind = opc::detect_kind(book);
    if kind != opc::KIND_WORD { return false; }
    let i1 = ooxml::parse_one_based_index(path1, "/body/p[");
    let i2 = ooxml::parse_one_based_index(path2, "/body/p[");
    if i1 < 1 || i2 < 1 || i1 == i2 { return false; }
    let doc = opc::read(book, "word/document.xml");
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(doc, "p", 3, spans) || i1 > spans.len || i2 > spans.len { return false; }
    var updated: u8[>..] = [];
    if !xml_dom::swap_spans(doc, spans[i1 - 1], spans[i2 - 1], updated) { return false; }
    return opc::set_part(book, "word/document.xml", updated[..]);
}

// Replace raw XML of an existing part after validating well-formedness and security rules.
fn raw_set_part(book: opc::Book&, part: const u8[:], new_xml: const u8[:]) -> bool {
    let clean = opc::normalize_part_key(part);
    if opc::index(book, clean) < 0 { return false; }
    if !xml_dom::validate(new_xml) { return false; }
    return opc::set_part(book, clean, new_xml);
}

// Merge flat or nested JSON object values into {{placeholder}} tokens across text parts.
fn merge_template_json(book: opc::Book&, data_json: const u8[:], out_replacements: i64&) -> bool {
    out_replacements = 0;
    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let root, err = json::parse(data_json, nodes, buf);
    if err.len > 0 { return false; }
    guard root else { return false; }
    match root.val { Obj => {}, _ => { return false; }, }

    var part_dummy: u8[>..] = [];
    json::each(root) { field =>
        let token = str("{{", field.key, "}}");
        var val_str: u8[>..] = [];
        var valid_val = true;
        match field.val {
            Str v => { val_str.append(v.s); },
            Int v => { format(val_str, v.v); },
            Num v => { json::format_number(val_str, v.v); },
            Bool v => { val_str.append(if v.v { "true" } else { "false" }); },
            _ => { valid_val = false; },
        }
        if valid_val {
            var m: i64 = 0;
            if replace_text(book, "/", token[..], val_str[..], 0, m, part_dummy) {
                out_replacements += m;
            }
        }
    }
    return true;
}

// All-or-nothing atomic batch execution over a staged clone of `book`.
// Supports typed mutations matching aster-office MCP & CLI batch contracts:
//   add-paragraph, add-slide, set-text, set-number, replace-text, remove, swap
fn apply_batch_json(book: opc::Book&, batch_json: const u8[:], out_applied: i64&) -> bool {
    out_applied = 0;
    if batch_json.len == 0 || batch_json.len > 8388608 { return false; }
    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let root, err = json::parse(batch_json, nodes, buf);
    if err.len > 0 { return false; }
    guard root else { return false; }

    var ops: json::Node? = root;
    match root.val {
        Arr => {},
        Obj => { ops .= json::member(root, "mutations"); },
        _ => { return false; },
    }
    guard ops else { return false; }
    match ops.val { Arr => {}, _ => { return false; }, }

    var total: i64 = 0;
    json::each(ops) { _ => total++; }
    if !policy::batch_request_ok(batch_json.len, total) { return false; }

    // Stage all mutations into a cloned Book for atomic rollback on any failure.
    var staged = opc::Book { .. };
    opc::clone_book(book, staged);
    var succeeded: i64 = 0;
    var tmp_path: u8[>..] = [];
    var tmp_node: u8[>..] = [];
    var tmp_part: u8[>..] = [];
    var failed = false;

    json::each(ops) { op =>
        if !failed {
        let kind, has_kind = json::as_string(json::member(op, "type"));
        var cmd: const u8[:] = kind;
        if !has_kind || cmd.len == 0 {
            let c2, _ = json::as_string(json::member(op, "command"));
            cmd = c2;
        }
        var ok = false;
        if cmd == "add-paragraph" || cmd == "addParagraph" {
            let txt, _ = json::as_string(json::member(op, "text"));
            ok = add_paragraph(staged, txt, tmp_path, tmp_node);
        } else if cmd == "add-slide" || cmd == "addSlide" {
            ok = add_slide(staged, tmp_path, tmp_node);
        } else if cmd == "set-text" || cmd == "setText" {
            let p, _ = json::as_string(json::member(op, "path"));
            let txt, _ = json::as_string(json::member(op, "text"));
            ok = set_value(staged, p, txt, false, tmp_node);
        } else if cmd == "set-number" || cmd == "setNumber" {
            let p, _ = json::as_string(json::member(op, "path"));
            var num_s: u8[>..] = [];
            let vn = json::member(op, "value");
            if vn {
                match vn.val {
                    Int v => { format(num_s, v.v); },
                    Num v => { json::format_number(num_s, v.v); },
                    Str v => { num_s.append(v.s); },
                    _ => {},
                }
            }
            if num_s.len > 0 { ok = set_value(staged, p, num_s[..], true, tmp_node); }
        } else if cmd == "replace-text" || cmd == "replaceText" {
            let p, _ = json::as_string(json::member(op, "path"));
            let fnd, _ = json::as_string(json::member(op, "find"));
            let rep, _ = json::as_string(json::member(op, "replace"));
            var m: i64 = 0;
            ok = replace_text(staged, if p.len > 0 { p } else { "/" }, fnd, rep, 0, m, tmp_part);
        } else if cmd == "remove" || cmd == "removeNode" {
            let p, _ = json::as_string(json::member(op, "path"));
            ok = remove_node(staged, p);
        } else if cmd == "swap" || cmd == "swapNodes" {
            let p1, _ = json::as_string(json::member(op, "path"));
            let p2, _ = json::as_string(json::member(op, "with"));
            ok = swap_nodes(staged, p1, p2);
        }
        if ok { succeeded++; } else { failed = true; }
        }
    }

    if !policy::atomic_batch_commit(total, succeeded) {
        return false;
    }
    opc::clone_book(staged, book);
    out_applied = succeeded;
    return true;
}
