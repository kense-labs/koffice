namespace writer;
import std;
import koffice_grapheme;
import koffice_layout;
import koffice_raster;
import .pdf_fonts;

// Escape ASCII text for PDF literal string (...)
fn append_pdf_literal(out: u8[>..]&, s: const u8[:]) {
    out.push('(');
    for ch in s {
        if ch == '(' || ch == ')' || ch == '\\' { out.push('\\'); out.push(ch); }
        else if ch >= 32 && ch <= 126 { out.push(ch); }
        else { out.push(' '); }
    }
    out.push(')');
}

fn pdf_font_size(heading: bool) -> i64 { return if heading { 15 } else { 12 }; }

fn pdf_wrap(doc: const WriterDocument&, fonts: const raster::Canvas&, flow: WriterDocument&) -> bool {
    flow.section = doc.section;
    let available = (doc.section.width_px-doc.section.margin_left-doc.section.margin_right)*3/4;
    if available < 1 { return false; }
    var stops: i64[>..] = [];
    for blk in doc.blocks {
        if blk.kind == BLK_PAGE_BREAK { add_page_break(flow); continue; }
        let text = doc.text_pool[blk.text_off..blk.text_off+blk.text_len];
        grapheme::offsets(text,stops);
        let heading = blk.kind == BLK_HEADING;
        let size = pdf_font_size(heading);
        var width = 0;
        var start = 0;
        var gap = 0;
        var i = 0;
        while i < stops.len {
            let at = stops[i];
            let end = at == text.len;
            let page = !end && text[at] == 12;
            let line = !end && (page || text[at] == '\n' || text[at] == '\r');
            if !end && !line {
                each_utf8(text[at..stops[i+1]]) { cp =>
                    if cp <= 126 { width += 600; }
                    else {
                        let _,_,advance = raster::select_glyph(fonts,cp,1000);
                        width += advance;
                    }
                }
                if width*size <= available*1000 {
                    i++;
                    if text[at] == ' ' { gap = i; }
                    continue;
                }
                if i == start { return false; }
                if gap > start { i = gap; }
            }
            if !page || i > start {
                let segment = text[stops[start]..stops[i]];
                if heading { add_heading(flow,blk.heading_level,segment); }
                else { add_paragraph(flow,segment,24); }
            }
            if page { add_page_break(flow); }
            if flow.blocks.len > layout::MAX_BLOCKS { return false; }
            if end { break; }
            if line { i++; }
            start = i;
            width = 0;
        }
    }
    return true;
}

fn pdf_line(stream: u8[>..]&, text: const u8[:], codes: const i64[:], size: i64) {
    var marked = false;
    for c in text { if c > 126 { marked = true; break; } }
    if !marked {
        format(stream,"/F1 ",size," Tf ");
        append_pdf_literal(stream,text);
        stream.append(" Tj\n");
        return;
    }
    stream.append("/Span << /ActualText <FEFF");
    each_utf8(text) { cp => pdf_utf16(stream,cp); }
    stream.append("> >> BDC\n");
    var previous = -1;
    each_utf8(text) { cp =>
        let index = if cp > 126 { pdf_glyph_index(codes,cp) } else { -1 };
        let font = if index < 0 { 1 } else { 2+index/255 };
        if font != previous {
            if previous > 0 { stream.append(if previous == 1 { ") Tj\n" } else { "> Tj\n" }); }
            format(stream,"/F",font," ",size," Tf ",if font == 1 { "(" } else { "<" });
            previous = font;
        }
        if font == 1 {
            if cp == '(' || cp == ')' || cp == '\\' { stream.push('\\'); }
            stream.push(max(32,cp) as! u8);
        } else { pdf_hex(stream,index%255+1); }
    }
    stream.append(if previous == 1 { ") Tj\nEMC\n" } else { "> Tj\nEMC\n" });
}

fn export_searchable_pdf(doc: const WriterDocument&, out: u8[>..]&) -> bool {
    var fonts = raster::Canvas { .. };
    var report = PdfReport { .. };
    return export_pdf(doc,fonts,report,out);
}

fn export_pdf(doc: const WriterDocument&, fonts: const raster::Canvas&, report: PdfReport&, out: u8[>..]&) -> bool {
    out.clear();
    report = PdfReport { .. };
    if doc.text_pool.len > 16777216 || doc.blocks.len > layout::MAX_BLOCKS { return false; }
    var d = WriterDocument { .. };
    if !pdf_wrap(doc,fonts,d) { return false; }
    var lr = layout::LayoutResult { .. };
    if !paginate_doc(d,lr) { return false; }
    let pages = max(1,lr.pages.len);
    if pages > 16384 { return false; }
    report.pages = pages;
    let pw = d.section.width_px*3/4;
    let ph = d.section.height_px*3/4;
    var codes: i64[>..] = [];
    if !pdf_subset(d.text_pool[..],codes) { return false; }
    var offsets: i64[>..] = [];
    out.append("%PDF-1.4\n%\xE2\xE3\xCF\xD3\n");
    offsets.push(out.len);
    out.append("1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n");
    offsets.push(out.len);
    out.append("2 0 obj\n<< /Type /Pages /Kids [");
    for p in pages { format(out,4+p*2," 0 R "); }
    format(out,"] /Count ",pages," /Resources << /Font << /F1 3 0 R");
    for group in (codes.len+254)/255 { format(out," /F",2+group," ",4+pages*2+group*257," 0 R"); }
    out.append(" >> >> >>\nendobj\n");
    offsets.push(out.len);
    out.append("3 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Courier >>\nendobj\n");
    var next = 0;
    var stream: u8[>..] = [];
    for p in pages {
        let id = 4+p*2;
        offsets.push(out.len);
        format(out,id," 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ",pw," ",ph,
               "] /Contents ",id+1," 0 R >>\nendobj\n");
        stream.clear();
        stream.append("BT\n");
        while next < lr.placements.len && lr.placements[next].page_index == p {
            let pl = lr.placements[next];
            next++;
            if pl.overflow { return false; }
            let b = d.blocks[pl.block_id];
            if b.text_len == 0 { continue; }
            let size = pdf_font_size(b.kind == BLK_HEADING);
            let y = ph-(d.section.margin_top+(pl.y as i64))*3/4-size;
            format(stream,"1 0 0 1 ",d.section.margin_left*3/4," ",y," Tm ");
            pdf_line(stream,d.text_pool[b.text_off..b.text_off+b.text_len],codes[..],size);
        }
        stream.append("ET\n");
        if out.len+stream.len > PDF_BYTES { return false; }
        pdf_stream(out,offsets,stream[..]);
    }
    if !pdf_fonts(fonts,codes[..],report,out,offsets) { return false; }
    let xref_off = out.len;
    let total_objs = offsets.len + 1;
    out.append("xref\n0 ");
    format(out, total_objs);
    out.append("\n0000000000 65535 f \n");
    for off in offsets {
        var digits: u8[>..] = [];
        format(digits, off);
        var zeros = 10 - digits.len;
        while zeros > 0 { out.push('0'); zeros--; }
        out.append(digits[..]);
        out.append(" 00000 n \n");
    }
    out.append("trailer\n<< /Size ");
    format(out, total_objs);
    out.append(" /Root 1 0 R >>\nstartxref\n");
    format(out, xref_off);
    out.append("\n%%EOF\n");
    return out.len <= PDF_BYTES;
}
