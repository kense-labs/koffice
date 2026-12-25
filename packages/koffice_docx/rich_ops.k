// Rich OOXML Mutations (Tables, Hyperlinks, Comments, Pictures, Headers/Footers,
// Run/Paragraph Formatting, Move/Copy Paragraph, PPTX Shapes, Dump Batch JSON,
// and Annotated View) over opc::Book.
namespace ooxml_rich;
import std;
import json;
import koffice_policy;
import koffice_opc;
import .issues;

fn escape_xml(s: const u8[:], out: u8[>..]&) {
    for ch in s {
        if ch == '&' { out.append("&amp;"); }
        else if ch == '<' { out.append("&lt;"); }
        else if ch == '>' { out.append("&gt;"); }
        else if ch == '"' { out.append("&quot;"); }
        else { out.push(ch); }
    }
}

fn is_safe_hyperlink_url(url: const u8[:]) -> bool {
    let s = trim(url);
    return starts_with(s, "http://") || starts_with(s, "https://") || starts_with(s, "mailto:");
}

fn insert_before_body_end(book: opc::Book&, fragment: const u8[:]) -> bool {
    let dxml = opc::read(book, "word/document.xml");
    let bend = find(dxml, "</w:body>");
    if bend < 0 { return false; }
    var out: u8[>..] = [];
    let needs_r = (find(fragment, "r:id=") >= 0 || find(fragment, "r:embed=") >= 0) && find(dxml, "xmlns:r=") < 0;
    if needs_r {
        let doc_gt = find(dxml, "<w:document");
        let gt = if doc_gt >= 0 { find(dxml[doc_gt..], ">") } else { -1 };
        if doc_gt >= 0 && gt > 0 {
            let ins_at = doc_gt + gt;
            out.append(dxml[..ins_at]);
            out.append(" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\"");
            out.append(dxml[ins_at..bend]);
            out.append(fragment);
            out.append(dxml[bend..]);
            return opc::set_part(book, "word/document.xml", out[..]);
        }
    }
    out.append(dxml[..bend]);
    out.append(fragment);
    out.append(dxml[bend..]);
    return opc::set_part(book, "word/document.xml", out[..]);
}

// Add a WordprocessingML <w:tbl> with rows x cols grid.
fn add_docx_table(book: opc::Book&, rows: i64, cols: i64) -> bool {
    if !policy::table_dims_ok(rows, cols) { return false; }
    var tbl: u8[>..] = [];
    tbl.append("<w:tbl><w:tblPr><w:tblBorders><w:top w:val=\"single\" w:sz=\"4\"/><w:bottom w:val=\"single\" w:sz=\"4\"/><w:left w:val=\"single\" w:sz=\"4\"/><w:right w:val=\"single\" w:sz=\"4\"/><w:insideH w:val=\"single\" w:sz=\"4\"/><w:insideV w:val=\"single\" w:sz=\"4\"/></w:tblBorders></w:tblPr><w:tblGrid>");
    for _ in cols { tbl.append("<w:gridCol w:w=\"2400\"/>"); }
    tbl.append("</w:tblGrid>");
    for _ in rows {
        tbl.append("<w:tr>");
        for _ in cols { tbl.append("<w:tc><w:p><w:r><w:t></w:t></w:r></w:p></w:tc>"); }
        tbl.append("</w:tr>");
    }
    tbl.append("</w:tbl>");
    return insert_before_body_end(book, tbl[..]);
}

// Add an external hyperlink paragraph with valid Relationship in word/_rels/document.xml.rels.
fn add_docx_hyperlink(book: opc::Book&, url: const u8[:], display: const u8[:]) -> bool {
    if !is_safe_hyperlink_url(url) { return false; }
    let rels_key = "word/_rels/document.xml.rels";
    var rels: u8[>..] = [];
    let existing = opc::read(book, rels_key);
    if existing.len > 0 { rels.append(existing); }
    else { rels.append("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"></Relationships>"); }

    // Count existing rIds
    var n = 1;
    var p = 0;
    while p < rels.len {
        let r = find(rels[p..], "<Relationship ");
        if r < 0 { break; }
        n++; p += r + 14;
    }
    let rid = str("rIdLink", n);
    let rend = find(rels[..], "</Relationships>");
    if rend < 0 { return false; }
    var new_rels: u8[>..] = [];
    new_rels.append(rels[..rend]);
    new_rels.append("<Relationship Id=\""); new_rels.append(rid[..]);
    new_rels.append("\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink\" Target=\"");
    escape_xml(url, new_rels);
    new_rels.append("\" TargetMode=\"External\"/>");
    new_rels.append(rels[rend..]);
    if !opc::set_part(book, rels_key, new_rels[..]) { return false; }

    var frag: u8[>..] = [];
    frag.append("<w:p><w:hyperlink r:id=\""); frag.append(rid[..]);
    frag.append("\"><w:r><w:rPr><w:color w:val=\"2864E8\"/><w:u w:val=\"single\"/></w:rPr><w:t>");
    escape_xml(if display.len > 0 { display } else { url }, frag);
    frag.append("</w:t></w:r></w:hyperlink></w:p>");
    return insert_before_body_end(book, frag[..]);
}

// Add a DOCX comment part (word/comments.xml) + relationship + content type + anchor range.
fn add_docx_comment(book: opc::Book&, author: const u8[:], initials: const u8[:], text: const u8[:]) -> bool {
    let ckey = "word/comments.xml";
    let existing = opc::read(book, ckey);
    var cid = 1;
    var cxml: u8[>..] = [];
    if existing.len > 0 {
        var p = 0;
        while p < existing.len {
            let r = find(existing[p..], "<w:comment ");
            if r < 0 { break; }
            cid++; p += r + 11;
        }
        let cend = find(existing, "</w:comments>");
        if cend < 0 { return false; }
        cxml.append(existing[..cend]);
        cxml.append("<w:comment w:id=\""); format(cxml, cid);
        cxml.append("\" w:author=\""); escape_xml(if author.len > 0 { author } else { "KOffice" }, cxml);
        cxml.append("\" w:initials=\""); escape_xml(if initials.len > 0 { initials } else { "KO" }, cxml);
        cxml.append("\"><w:p><w:r><w:t>"); escape_xml(text, cxml);
        cxml.append("</w:t></w:r></w:p></w:comment>");
        cxml.append(existing[cend..]);
    } else {
        cxml.append("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><w:comments xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:comment w:id=\"1\" w:author=\"");
        escape_xml(if author.len > 0 { author } else { "KOffice" }, cxml);
        cxml.append("\" w:initials=\""); escape_xml(if initials.len > 0 { initials } else { "KO" }, cxml);
        cxml.append("\"><w:p><w:r><w:t>"); escape_xml(text, cxml);
        cxml.append("</w:t></w:r></w:p></w:comment></w:comments>");
        // Register relationship & content type override
        let ct = opc::read(book, "[Content_Types].xml");
        let ct_end = find(ct, "</Types>");
        if ct_end >= 0 && find(ct, "/word/comments.xml") < 0 {
            var nct: u8[>..] = [];
            nct.append(ct[..ct_end]);
            nct.append("<Override PartName=\"/word/comments.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.comments+xml\"/>");
            nct.append(ct[ct_end..]);
            opc::set_part(book, "[Content_Types].xml", nct[..]);
        }
        let rkey = "word/_rels/document.xml.rels";
        let rex = opc::read(book, rkey);
        let rend = find(rex, "</Relationships>");
        if rend >= 0 && find(rex, "comments.xml") < 0 {
            var nrel: u8[>..] = [];
            nrel.append(rex[..rend]);
            nrel.append("<Relationship Id=\"rIdComments\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/comments\" Target=\"comments.xml\"/>");
            nrel.append(rex[rend..]);
            opc::set_part(book, rkey, nrel[..]);
        }
    }
    if !opc::set_part(book, ckey, cxml[..]) { return false; }
    var anchor: u8[>..] = [];
    anchor.append("<w:p><w:commentRangeStart w:id=\""); format(anchor, cid);
    anchor.append("\"/><w:r><w:t></w:t></w:r><w:commentRangeEnd w:id=\""); format(anchor, cid);
    anchor.append("\"/><w:r><w:commentReference w:id=\""); format(anchor, cid);
    anchor.append("\"/></w:r></w:p>");
    return insert_before_body_end(book, anchor[..]);
}

// Embed an inline PNG picture into DOCX with proper media part, relationship, and alt text.
fn add_docx_picture(book: opc::Book&, png_bytes: const u8[:], alt_text: const u8[:], width_px: i64, height_px: i64) -> bool {
    if png_bytes.len < 8 { return false; }
    let w_emu = clamp(width_px, 16, 4000) * 9525;
    let h_emu = clamp(height_px, 16, 4000) * 9525;
    var img_n = 1;
    while opc::index(book, str("word/media/image", img_n, ".png")[..]) >= 0 { img_n++; }
    let mpath = str("word/media/image", img_n, ".png");
    let rid = str("rIdImg", img_n);
    if !opc::set_part(book, mpath[..], png_bytes) { return false; }

    let ct = opc::read(book, "[Content_Types].xml");
    let ct_end = find(ct, "</Types>");
    if ct_end >= 0 && find(ct, "Extension=\"png\"") < 0 {
        var nct: u8[>..] = [];
        nct.append(ct[..ct_end]);
        nct.append("<Default Extension=\"png\" ContentType=\"image/png\"/>");
        nct.append(ct[ct_end..]);
        opc::set_part(book, "[Content_Types].xml", nct[..]);
    }
    let rkey = "word/_rels/document.xml.rels";
    let rex = opc::read(book, rkey);
    let rend = find(rex, "</Relationships>");
    if rend >= 0 {
        var nrel: u8[>..] = [];
        nrel.append(rex[..rend]);
        nrel.append("<Relationship Id=\""); nrel.append(rid[..]);
        nrel.append("\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/image\" Target=\"media/image");
        format(nrel, img_n); nrel.append(".png\"/>");
        nrel.append(rex[rend..]);
        opc::set_part(book, rkey, nrel[..]);
    }
    var frag: u8[>..] = [];
    frag.append("<w:p><w:r><w:drawing><wp:inline xmlns:wp=\"http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing\"><wp:extent cx=\"");
    format(frag, w_emu); frag.append("\" cy=\""); format(frag, h_emu);
    frag.append("\"/><wp:docPr id=\""); format(frag, img_n);
    frag.append("\" name=\"Picture "); format(frag, img_n);
    frag.append("\" descr=\""); escape_xml(alt_text, frag);
    frag.append("\"/><a:graphic xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\"><a:graphicData uri=\"http://schemas.openxmlformats.org/drawingml/2006/picture\"><pic:pic xmlns:pic=\"http://schemas.openxmlformats.org/drawingml/2006/picture\"><pic:blipFill><a:blip r:embed=\"");
    frag.append(rid[..]);
    frag.append("\"/></pic:blipFill></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>");
    return insert_before_body_end(book, frag[..]);
}

// Add header or footer part to DOCX.
fn add_docx_part(book: opc::Book&, part_type: const u8[:], text: const u8[:]) -> bool {
    if part_type != "header" && part_type != "footer" { return false; }
    let is_f = part_type == "footer";
    let ppath = if is_f { "word/footer1.xml" } else { "word/header1.xml" };
    let root_tag = if is_f { "w:ftr" } else { "w:hdr" };
    var pxml: u8[>..] = [];
    pxml.append("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><");
    pxml.append(root_tag);
    pxml.append(" xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:p><w:r><w:t>");
    escape_xml(text, pxml);
    pxml.append("</w:t></w:r></w:p></"); pxml.append(root_tag); pxml.push('>');
    if !opc::set_part(book, ppath, pxml[..]) { return false; }

    let ct = opc::read(book, "[Content_Types].xml");
    let ct_end = find(ct, "</Types>");
    if ct_end >= 0 && find(ct, ppath) < 0 {
        var nct: u8[>..] = [];
        nct.append(ct[..ct_end]);
        nct.append("<Override PartName=\"/"); nct.append(ppath);
        nct.append("\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.");
        nct.append(part_type); nct.append("+xml\"/>");
        nct.append(ct[ct_end..]);
        opc::set_part(book, "[Content_Types].xml", nct[..]);
    }
    return true;
}

// Apply rich formatting (bold/italic/underline/strike/color/font/size/align) to 1-based paragraph in word/document.xml.
fn format_docx_paragraph(
    book: opc::Book&,
    para_1based: i64,
    bold: bool,
    italic: bool,
    underline: bool,
    strike: bool,
    color_hex: const u8[:],
    font_family: const u8[:],
    font_size_pt: i64,
    align: const u8[:]
) -> bool {
    if para_1based < 1 { return false; }
    let dxml = opc::read(book, "word/document.xml");
    if dxml.len == 0 { return false; }
    var pos = 0;
    var p_idx = 0;
    while pos < dxml.len {
        let r = find(dxml[pos..], "<w:p");
        if r < 0 { break; }
        let p0 = pos + r;
        let next_ch = if p0 + 4 < dxml.len { dxml[p0 + 4] } else { ' ' };
        if next_ch != '>' && next_ch != ' ' && next_ch != '/' { pos = p0 + 4; continue; }
        let gt = find(dxml[p0..], ">");
        if gt < 0 { break; }
        let pend = find(dxml[p0 + gt + 1..], "</w:p>");
        if pend < 0 { break; }
        p_idx++;
        if p_idx == para_1based {
            let p_open_end = p0 + gt + 1;
            let p_close_start = p_open_end + pend;
            let inner = dxml[p_open_end..p_close_start];
            var ppr: u8[>..] = [];
            if align.len > 0 {
                ppr.append("<w:pPr><w:jc w:val=\""); escape_xml(align, ppr); ppr.append("\"/></w:pPr>");
            }
            var rpr: u8[>..] = [];
            if bold || italic || underline || strike || color_hex.len == 6 || font_family.len > 0 || font_size_pt > 0 {
                rpr.append("<w:rPr>");
                if bold { rpr.append("<w:b/>"); }
                if italic { rpr.append("<w:i/>"); }
                if underline { rpr.append("<w:u w:val=\"single\"/>"); }
                if strike { rpr.append("<w:strike/>"); }
                if color_hex.len == 6 { rpr.append("<w:color w:val=\""); rpr.append(color_hex); rpr.append("\"/>"); }
                if font_family.len > 0 {
                    rpr.append("<w:rFonts w:ascii=\""); escape_xml(font_family, rpr);
                    rpr.append("\" w:hAnsi=\""); escape_xml(font_family, rpr); rpr.append("\"/>");
                }
                if font_size_pt > 0 {
                    rpr.append("<w:sz w:val=\""); format(rpr, font_size_pt * 2); rpr.append("\"/>");
                }
                rpr.append("</w:rPr>");
            }
            var out: u8[>..] = [];
            out.append(dxml[..p_open_end]);
            out.append(ppr[..]);
            let wr = find(inner, "<w:r>");
            if wr >= 0 && rpr.len > 0 {
                out.append(inner[..wr + 5]);
                out.append(rpr[..]);
                out.append(inner[wr + 5..]);
            } else {
                out.append(inner);
            }
            out.append(dxml[p_close_start..]);
            return opc::set_part(book, "word/document.xml", out[..]);
        }
        pos = p0 + gt + 1 + pend + 6;
    }
    return false;
}

// Move or copy 1-based paragraph in DOCX to destination 0-based index.
fn move_or_copy_docx_paragraph(book: opc::Book&, src_1based: i64, dst_index0: i64, is_copy: bool) -> bool {
    let dxml = opc::read(book, "word/document.xml");
    if dxml.len == 0 || src_1based < 1 { return false; }
    var pstarts: i64[>..] = [];
    var pends: i64[>..] = [];
    var pos = 0;
    while pos < dxml.len {
        let r = find(dxml[pos..], "<w:p");
        if r < 0 { break; }
        let p0 = pos + r;
        let nc = if p0 + 4 < dxml.len { dxml[p0 + 4] } else { ' ' };
        if nc != '>' && nc != ' ' { pos = p0 + 4; continue; }
        let gt = find(dxml[p0..], ">");
        if gt < 0 { break; }
        let pe = find(dxml[p0 + gt + 1..], "</w:p>");
        if pe < 0 { break; }
        pstarts.push(p0);
        pends.push(p0 + gt + 1 + pe + 6);
        pos = p0 + gt + 1 + pe + 6;
    }
    let si = src_1based - 1;
    if si < 0 || si >= pstarts.len { return false; }
    var order: i64[>..] = [];
    for i in pstarts.len {
        if !is_copy && i == si { continue; }
        order.push(i);
    }
    let ins = clamp(dst_index0, 0, order.len);
    var final_ord: i64[>..] = [];
    for i in ins { final_ord.push(order[i]); }
    final_ord.push(si);
    var j = ins;
    while j < order.len { final_ord.push(order[j]); j++; }

    var out: u8[>..] = [];
    out.append(dxml[..pstarts[0]]);
    for idx in final_ord {
        out.append(dxml[pstarts[idx]..pends[idx]]);
    }
    out.append(dxml[pends[pends.len - 1]..]);
    return opc::set_part(book, "word/document.xml", out[..]);
}

// Add a shape with EMU transform & text to PPTX slide_1based.
fn add_pptx_shape(book: opc::Book&, slide_1based: i64, text: const u8[:], x_emu: i64, y_emu: i64) -> bool {
    if slide_1based < 1 || !policy::emu_coord_bounded(x_emu) || !policy::emu_coord_bounded(y_emu) { return false; }
    let spath = str("ppt/slides/slide", slide_1based, ".xml");
    let sxml = opc::read(book, spath[..]);
    let tree_end = find(sxml, "</p:spTree>");
    if tree_end < 0 { return false; }
    var sp: u8[>..] = [];
    sp.append("<p:sp><p:nvSpPr><p:cNvPr id=\"99\" name=\"Shape\"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x=\"");
    format(sp, x_emu); sp.append("\" y=\""); format(sp, y_emu);
    sp.append("\"/><a:ext cx=\"2743200\" cy=\"914400\"/></a:xfrm></p:spPr><p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>");
    escape_xml(text, sp);
    sp.append("</a:t></a:r></a:p></p:txBody></p:sp>");
    var out: u8[>..] = [];
    out.append(sxml[..tree_end]);
    out.append(sp[..]);
    out.append(sxml[tree_end..]);
    return opc::set_part(book, spath[..], out[..]);
}

// Dump DOCX paragraphs into a replayable batch.json payload.
fn dump_batch_json(book: const opc::Book&, out: u8[>..]&) -> bool {
    out.clear();
    let kind = opc::detect_kind(book);
    out.append("{\"mutations\":[");
    var emitted = 0;
    if kind == opc::KIND_WORD {
        let dxml = opc::read(book, "word/document.xml");
        var pos = 0;
        while pos < dxml.len {
            let t0 = find(dxml[pos..], "<w:t");
            if t0 < 0 { break; }
            let gt = find(dxml[pos + t0..], ">");
            let te = find(dxml[pos + t0..], "</w:t>");
            if gt < 0 || te <= gt { break; }
            let txt = dxml[pos + t0 + gt + 1..pos + t0 + te];
            if emitted > 0 { out.push(','); }
            var tj: u8[>..] = []; json::format_string(tj, txt);
            out.append("{\"op\":\"add\",\"parent\":\"/body\",\"type\":\"paragraph\",\"text\":");
            out.append(tj[..]); out.push('}');
            emitted++;
            pos = pos + t0 + te + 6;
        }
    }
    out.append("]}");
    return true;
}

// Render annotated semantic view JSON combining kind, part count, and live issue report.
fn view_annotated_json(book: const opc::Book&, out: u8[>..]&) -> bool {
    out.clear();
    let kind = opc::detect_kind(book);
    var iss: u8[>..] = [];
    let icnt = ooxml_issues::scan_issues_json(book, "", 200, iss);
    out.append("{\"kind\":\""); out.append(opc::kind_name(kind));
    out.append("\",\"parts\":"); format(out, book.parts.len);
    out.append(",\"issueCount\":"); format(out, icnt);
    out.append(",\"issues\":"); out.append(iss[..]);
    out.push('}');
    return true;
}
