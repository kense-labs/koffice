// Type 3 subsets use the same bundled glyph outlines as the native preview.
// Each font has one-byte codes, with an explicit UTF-16 mapping for consumers.
namespace writer;
import std;
import koffice_raster;

struct PdfReport {
    pages: i64 = 0,
    missing_glyphs: i64 = 0,
}

const PDF_BYTES: i64 = 134217728;

fn pdf_hex(out: u8[>..]&, byte: i64) {
    let hex = "0123456789ABCDEF";
    out.push(hex[(byte>>4)&15]);
    out.push(hex[byte&15]);
}

fn pdf_utf16(out: u8[>..]&, cp: i64) {
    var code = cp;
    if cp > 65535 {
        let high = 55296 + ((cp-65536)>>10);
        pdf_hex(out,high>>8);
        pdf_hex(out,high);
        code = 56320 + ((cp-65536)&1023);
    }
    pdf_hex(out,code>>8);
    pdf_hex(out,code);
}

fn pdf_subset(text: const u8[:], codes: i64[>..]&) -> bool {
    var seen: u8[>..] = [];
    each_utf8(text) { cp =>
        if cp > 126 {
            if seen.len == 0 { seen.resize(139264,0); }
            let mask = 1 << (cp&7);
            if (seen[cp>>3]&mask) == 0 {
                if codes.len >= 16384 { return false; }
                codes.push(cp);
                seen[cp>>3] = (seen[cp>>3]|mask) as! u8;
            }
        }
    }
    sort(codes[..]) { a,b => a < b }
    return true;
}

fn pdf_glyph_index(codes: const i64[:], cp: i64) -> i64 {
    var start = 0;
    var end = codes.len;
    while start < end {
        let mid = (start+end)/2;
        if codes[mid] < cp { start = mid+1; } else { end = mid; }
    }
    return start;
}

fn pdf_stream(out: u8[>..]&, offsets: i64[>..]&, data: const u8[:]) {
    offsets.push(out.len);
    format(out,offsets.len," 0 obj\n<< /Length ",data.len," >>\nstream\n",data,"endstream\nendobj\n");
}

fn pdf_glyph(fonts: const raster::Canvas&, cp: i64, report: PdfReport&, data: u8[>..]&) {
    let index,gid,advance = raster::select_glyph(fonts,cp,1000);
    var edges: raster::OutlineEdge[>..] = [];
    var decoded = false;
    if index >= 0 && gid > 0 {
        let run = fonts.fonts[index];
        let src = fonts.font_bytes[run.start..run.end];
        let face = run.face;
        let scale = 1000.0/face.units_per_em;
        if face.cff_off >= 0 {
            let b = src[face.cff_off..face.cff_off+face.cff_len];
            var font = raster::CffFont { .. };
            decoded = raster::cff_font(b,face.num_glyphs,font) &&
                      raster::decode_cff_edges(b,font,gid,0.0,0.0,scale,edges);
        } else { decoded = raster::decode_ttf_edges(face,src,gid,0.0,0.0,scale,edges); }
    }
    data.clear();
    format(data,advance," 0 -1500 -1500 2500 2500 d1\n");
    if !decoded {
        report.missing_glyphs++;
        format(data,"32 0 ",max(10,advance-64)," 700 re 25 w S\n");
    } else {
        // The rasterizer omits horizontal edges. Closing each directed edge
        // against x=0 preserves the total nonzero winding on every scanline.
        for edge in edges {
            let a = if edge.dir == 1 { edge.x0 } else { edge.x1 };
            let b = if edge.dir == 1 { -edge.y0 } else { -edge.y1 };
            let x = if edge.dir == 1 { edge.x1 } else { edge.x0 };
            let y = if edge.dir == 1 { -edge.y1 } else { -edge.y0 };
            format(data,"0 ",b as i64," m ",a as i64," ",b as i64," l ",x as i64," ",y as i64," l 0 ",y as i64," l h\n");
        }
        data.append("f\n");
    }
}

fn pdf_fonts(fonts: const raster::Canvas&, codes: const i64[:], report: PdfReport&,
             out: u8[>..]&, offsets: i64[>..]&) -> bool {
    var data: u8[>..] = [];
    for group in (codes.len+254)/255 {
        let start = group*255;
        let count = min(255,codes.len-start);
        let font_id = offsets.len+1;
        offsets.push(out.len);
        format(out,font_id," 0 obj\n<< /Type /Font /Subtype /Type3 /FontBBox [-1500 -1500 2500 2500] ",
               "/FontMatrix [0.001 0 0 0.001 0 0] /Resources << >> /FirstChar 1 /LastChar ",count,
               " /ToUnicode ",font_id+1," 0 R /Encoding << /Type /Encoding /Differences [1");
        for i in count { format(out," /g",i+1); }
        out.append("] >> /CharProcs <<");
        for i in count { format(out," /g",i+1," ",font_id+2+i," 0 R"); }
        out.append(" >> /Widths [");
        for i in count {
            let _,_,adv = raster::select_glyph(fonts,codes[start+i],1000);
            format(out,adv," ");
        }
        out.append("] >>\nendobj\n");
        data.clear();
        data.append("/CIDInit /ProcSet findresource begin\n12 dict begin\nbegincmap\n/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def\n/CMapName /KOfficeUnicode def\n/CMapType 2 def\n1 begincodespacerange\n<01> <FF>\nendcodespacerange\n");
        for i in count {
            if i%100 == 0 { format(data,min(100,count-i)," beginbfchar\n"); }
            data.push('<'); pdf_hex(data,i+1); data.append("> <");
            pdf_utf16(data,codes[start+i]);
            data.append(">\n");
            if i%100 == 99 || i+1 == count { data.append("endbfchar\n"); }
        }
        data.append("endcmap\nCMapName currentdict /CMap defineresource pop\nend\nend\n");
        pdf_stream(out,offsets,data[..]);
        for i in count {
            pdf_glyph(fonts,codes[start+i],report,data);
            if out.len+data.len > PDF_BYTES { return false; }
            pdf_stream(out,offsets,data[..]);
        }
    }
    return true;
}
