// Lossless OOXML mutation engine: add, set, replace-text, remove, swap, move,
// copy, raw-set, template merge, and all-or-nothing atomic batch execution.
namespace ooxml_edit;
import std;
import json;
import encoding.xml;
import koffice_policy;
import koffice_opc;
import koffice_formula;
import koffice_xml;
import .semantic;
import .raw_edit;
import .format_runs;
import .replace_runs;
import .replace_slides;
import .replace_sheets;
import .replace_word;
import .word_text;
import .text_edits;
import .template_merge;

// Insert a new <w:p> into word/document.xml before <w:sectPr> or </w:body>.
fn add_paragraph(book: opc::Book&, text: const u8[:], out_path: u8[>..]&, out_node: u8[>..]&) -> bool {
    out_path.clear();
    out_node.clear();
    return insert_paragraph(book,"/body",text,out_path,out_node).len == 0;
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

// Ordinary set operations must preserve one ordered row per coordinate.
// Formula writes and delimited imports rely on this worksheet invariant.
fn upsert_cell(src: const u8[:], row: i64, col: i64, cell: const u8[:], out: u8[>..]&) -> bool {
    var sheets: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"sheetData",2,sheets) || sheets.len != 1 { return false; }
    var parent = sheets[0];
    // This writer emits unprefixed worksheet elements.
    if !starts_with(src[parent.start..],"<sheetData") { return false; }
    var at = parent.inner_end;
    var rows: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"row",3,rows) { return false; }
    var found = false;
    for span in rows {
        let n,ok = parse_int(coordinate(src[span.start..span.inner_start])[..]);
        if !ok || n < 1 { return false; }
        if n < row+1 { continue; }
        if n > row+1 { at = span.start; break; }
        if !starts_with(src[span.start..],"<row") { return false; }
        parent = span;
        found = true;
        at = span.inner_end;
        let body = src[span.start..span.end];
        var cells: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(body,"c",2,cells) { return false; }
        for c in cells {
            let r,k,valid = formula::parse_a1(coordinate(body[c.start..c.inner_start])[..]);
            if !valid || r != row { return false; }
            if k < col { continue; }
            at = span.start+c.start;
            if k == col {
                out.append(src[..at]);
                let previous = body[c.start..c.end];
                var parser = xml::parser_new(previous);
                let tok = xml::next_token(parser);
                let style = xml_dom::get_attr(previous[tok.data_start..tok.data_start+tok.data_len],"s");
                var incoming = xml::parser_new(cell);
                let next = xml::next_token(incoming);
                if style.len > 0 && xml_dom::get_attr(cell[next.data_start..next.data_start+next.data_len],"s").len == 0 {
                    let n,ok = parse_int(style[..]);
                    if !ok || n < 0 { return false; }
                    format(out,"<c s=\"",n,"\"",cell[2..]);
                } else { out.append(cell); }
                out.append(src[span.start+c.end..]);
                return true;
            }
            break;
        }
        break;
    }
    let empty = parent.inner_start == parent.end;
    if empty {
        out.append(src[..parent.end-2]);
        out.push('>');
    } else { out.append(src[..at]); }
    if !found { format(out,"<row r=\"",row+1,"\">"); }
    out.append(cell);
    if !found { out.append("</row>"); }
    if empty { out.append(if found { "</row>" } else { "</sheetData>" }); }
    out.append(src[at..]);
    return true;
}

fn coordinate(tag: const u8[:]) -> u8[>..] {
    var parser = xml::parser_new(tag);
    let tok = xml::next_token(parser);
    return xml_dom::get_attr(tag[tok.data_start..tok.data_start+tok.data_len],"r");
}

// Set text or numeric value on a Word paragraph (/body/p[N]) or Spreadsheet cell (/Sheet/A1).
fn set_value(book: opc::Book&, path: const u8[:], value: const u8[:], is_number: bool, out_node: u8[>..]&) -> bool {
    out_node.clear();
    let kind = opc::detect_kind(book);
    if kind == opc::KIND_WORD {
        return set_word_text(book,path,value,out_node).len == 0;
    }

    if kind == opc::KIND_SPREADSHEET {
        if !starts_with(path, "/") { return false; }
        let rest = path[1..];
        let slash = find(rest, "/");
        if slash <= 0 || slash + 1 >= rest.len { return false; }
        let sname = rest[..slash];
        let cell_ref = rest[slash + 1..];
        let row,col,valid = formula::parse_a1(cell_ref);
        if !valid || find(cell_ref,"$") >= 0 { return false; }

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

        let canonical = formula::upper_ascii(cell_ref);
        var cell_xml: u8[>..] = [];
        if is_number {
            format(cell_xml, "<c r=\"", canonical[..], "\" t=\"n\"><v>", value, "</v></c>");
        } else {
            format(cell_xml, "<c r=\"", canonical[..], "\" t=\"inlineStr\"><is><t xml:space=\"preserve\">");
            xml::escape_text(value, cell_xml);
            cell_xml.append("</t></is></c>");
        }

        var updated: u8[>..] = [];
        if !upsert_cell(sxml,row,col,cell_xml[..],updated) { return false; }
        if !opc::set_part(book, spart[..], updated[..]) { return false; }
        return ooxml::get_node_json(book, str("/",sname,"/",canonical[..])[..], 1, out_node);
    }
    return false;
}

// A find preview and an edit differ only in the requested output. The same
// traversal selects text, counts occurrences and maps matches to OOXML parts.
fn transform_text(book: opc::Book&, path: const u8[:], matcher: office_text::Matcher&, changes: office_text::Changes&,
                  parts: u8[>..]&, all_parts: bool) -> const u8[:] {
    parts.clear();
    if !starts_with(path,"/") || path.len > 4096 || find(path,"\\") >= 0 { return "use.office.path_invalid"; }
    for ch in path { if ch < 32 || ch == 127 { return "use.office.path_invalid"; } }
    for segment in split(path,'/') {
        if segment == "." || segment == ".." { return "use.office.path_invalid"; }
    }
    let kind = opc::detect_kind(book);
    if kind == opc::KIND_WORD { return transform_word(book,path,matcher,changes,parts,all_parts); }
    if kind == opc::KIND_PRESENTATION { return transform_slides(book,path,matcher,changes,parts,all_parts); }
    if kind == opc::KIND_SPREADSHEET { return transform_sheets(book,path,matcher,changes,parts,all_parts); }
    return "use.office.mutation_type_unsupported";
}

fn replace_text(book: opc::Book&, scope: const u8[:], needle: const u8[:], replacement: const u8[:],
                occurrence: i64, matches: i64&, part: u8[>..]&) -> bool {
    matches = 0;
    part.clear();
    var c = office_text::Changes { occurrence:occurrence, .. };
    var m,err = office_text::prepare(c,needle,replacement,false);
    if err.len > 0 || transform_text(book,scope,m,c,part,false).len > 0 { return false; }
    matches = if occurrence > 0 { 1 } else { c.found };
    return true;
}

fn search_document(book: opc::Book&, scope: const u8[:], needle: const u8[:], limit: i64, pattern: bool,
                   result: u8[>..]&, total: i64&) -> const u8[:] {
    if limit < 1 || limit > 200 { return "use.office.text_find_limit_invalid"; }
    var c = office_text::Changes { limit:limit, .. };
    var m,error = office_text::prepare(c,needle,"",pattern);
    if error.len > 0 { return error; }
    var parts: u8[>..] = [];
    let failure = transform_text(book,scope,m,c,parts,true);
    if failure.len > 0 { return failure; }
    total = c.found;
    office_text::search_result(c,scope,pattern,result);
    return "";
}


fn remove_node(book: opc::Book&, path: const u8[:]) -> bool {
    var first: u8[>..] = [];
    var second: u8[>..] = [];
    var changed = false;
    let pos = ooxml_rich::BlockPosition { .. };
    return word_arrange::edit(book,"remove",path,"",pos,"",first,second,changed).len == 0;
}

fn swap_nodes(book: opc::Book&, path1: const u8[:], path2: const u8[:]) -> bool {
    var first: u8[>..] = [];
    var second: u8[>..] = [];
    var changed = false;
    let pos = ooxml_rich::BlockPosition { .. };
    return word_arrange::edit(book,"swap",path1,"",pos,path2,first,second,changed).len == 0;
}

// Replace raw XML of an existing part after validating well-formedness and security rules.
fn raw_set_part(book: opc::Book&, part: const u8[:], new_xml: const u8[:]) -> bool {
    var path: u8[>..] = [];
    return replace_xml_part(book,part,new_xml,path).len == 0;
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
            let operation, has_operation = json::as_string(json::member(op, "operation"));
            let c2, _ = json::as_string(json::member(op, "command"));
            cmd = if has_operation { operation } else { c2 };
        }
        var ok = false;
        if cmd == "add-paragraph" || cmd == "addParagraph" {
            let txt, _ = json::as_string(json::member(op, "text"));
            let parent, specified = json::as_string(json::member(op, "parent"));
            ok = (!specified || parent == "/body") && add_paragraph(staged, txt, tmp_path, tmp_node);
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
