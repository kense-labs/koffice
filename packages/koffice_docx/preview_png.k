// Rasterize only render_document's semantic HTML. Read no external resources.
namespace office_preview;
import std;
import os;
import text.unicode;
import koffice_grapheme;
import koffice_raster;
import koffice_xml;
import .semantic;
import .annotated_xml;

const TOO_LARGE: const u8[:] = "use.office.screenshot_artifact_too_large";
const INVALID: const u8[:] = "use.office.screenshot_artifact_invalid";
const FONT_INVALID: const u8[:] = "use.office.screenshot_font_invalid";
const TIMEOUT: const u8[:] = "use.browser.timeout";
const TEXT_WIDTH: i64 = 864;
const INSET: i64 = 72;

struct Line {
    first: i64, last: i64, y: i64,
    heading: bool, divider: bool,
}

root struct Page {
    text: u8[>..] = [],
    lines: Line[>..] = [],
    y: i64 = 52,
}

fn font_size(heading: bool) -> i64 { return if heading { 21 } else { 16 }; }

// Preserve unsupported code points as labels instead of losing them in identical boxes.
fn append_text(c: const raster::Canvas&, text: const u8[:], dest: u8[>..]&, deadline: i64) -> bool {
    let digits = "0123456789ABCDEF";
    var checked = 0;
    each_utf8(text) { cp =>
        if checked == 0 && clock_ns() >= deadline { return false; }
        checked = (checked+1)%1024;
        if cp == '\t' { dest.append("    "); }
        else if cp == '\n' || cp == '\r' { dest.push(cp as! u8); }
        else {
            let _,gid,_ = raster::select_glyph(c,cp,16);
            if gid == 0 {
                dest.append("[U+");
                var place = if cp > 0xfffff { 0x100000 } else if cp > 0xffff { 0x10000 } else { 0x1000 };
                while place > 0 {
                    dest.push(digits[(cp/place)%16]);
                    place /= 16;
                }
                dest.push(']');
            } else if !unicode::encode_rune(cp as! u32,dest) { return false; }
        }
        if dest.len > 262144 { return false; }
    }
    return true;
}

fn wrap(c: const raster::Canvas&, page: Page&, start: i64, heading: bool, offsets: i64[>..]&) -> bool {
    let text = page.text[start..];
    grapheme::offsets(text,offsets);
    if heading && page.lines.len > 0 { page.y += 16; }
    var first = 0;
    var gap = 0;
    var width = 0;
    var i = 0;
    while i < offsets.len {
        let at = offsets[i];
        let last = at == text.len;
        let newline = !last && (text[at] == '\r' || text[at] == '\n');
        if !last && !newline {
            width += raster::measure_canvas_text(c,text[at..offsets[i+1]],font_size(heading));
            if width <= TEXT_WIDTH {
                i++;
                if text[at] == ' ' { gap = i; }
                continue;
            }
            if first == i { return false; }
            if gap > first { i = gap; }
        }
        page.lines.push(Line { first: start+offsets[first], last: start+offsets[i],
                              y: page.y, heading: heading, divider: last && heading });
        page.y += if heading { 32 } else { 25 };
        if page.y+58 > 4096 { return false; }
        if last { break; }
        if newline { i++; }
        first = i;
        width = 0;
    }
    page.y += 6;
    return true;
}

fn encode_html(html: const u8[:], c: raster::Canvas&, deadline: i64, png: u8[>..]&) -> const u8[:] {
    if clock_ns() >= deadline { return TIMEOUT; }
    if html.len > 1048576 { return TOO_LARGE; }
    let start = find(html,"<main ");
    let end = find(html,"</main>");
    if start < 0 || end <= start { return INVALID; }
    let src = html[start..end+7];
    var spans: xml_dom::Span[>..] = [];
    if !ooxml::view_children(src,spans) { return INVALID; }
    if clock_ns() >= deadline { return TIMEOUT; }
    var page = Page { .. };
    var raw: u8[>..] = [];
    var offsets: i64[>..] = [];
    for sp in spans {
        if clock_ns() >= deadline { return TIMEOUT; }
        let tag = ooxml::view_tag(src[sp.start..sp.end]);
        raw.clear();
        if (tag != "p" && tag != "h2") || !ooxml::direct_xml_text(src[sp.inner_start..sp.inner_end],raw) { return INVALID; }
        let pos = page.text.len;
        let fits = append_text(c,raw[..],page.text,deadline) && wrap(c,page,pos,tag == "h2",offsets);
        if clock_ns() >= deadline { return TIMEOUT; }
        if !fits { return TOO_LARGE; }
    }
    if !raster::init(c,TEXT_WIDTH+2*INSET,max(212,page.y+52),raster::hex(0xf1f4f5)) { return TOO_LARGE; }
    raster::fill_rect(c,24,24,c.width-48,c.height-48,raster::hex(0xffffff));
    for row in page.lines {
        if clock_ns() >= deadline { return TIMEOUT; }
        let color = raster::hex(if row.heading { 0x174c63 } else { 0x192f3b });
        let size = font_size(row.heading);
        var x = INSET;
        each_utf8(page.text[row.first..row.last]) { cp =>
            let index,gid,advance = raster::select_glyph(c,cp,size);
            if gid == 0 || !raster::draw_font_glyph(c,index,gid,x,row.y,size,color,0,0,c.width,c.height,row.heading) {
                return FONT_INVALID;
            }
            x += advance;
        }
        if row.divider { raster::fill_rect(c,INSET,row.y+31,TEXT_WIDTH,1,raster::hex(0xdce4e8)); }
    }
    if clock_ns() >= deadline { return TIMEOUT; }
    if !raster::encode_png(c,png) { return INVALID; }
    return if clock_ns() >= deadline { TIMEOUT } else { "" };
}
