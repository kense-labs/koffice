// Direct SpreadsheetML borders. The four outside edges share a default,
// while the diagonal has its own style, color and two independent directions.
namespace xlsx_ops;
import std;
import encoding.xml;
import koffice_xml;
import koffice_docx;
import koffice_formula;
import .cell_formats;
import .sheet_io;

const BORDER_STYLES: const u8[:] = "none|thin|medium|thick|double|dashed|dotted|dashDot|dashDotDot|hair|mediumDashed|mediumDashDot|mediumDashDotDot|slantDashDot";
const EDGES: const u8[:] = "left right top bottom diagonal";

struct BorderLine {
    style: u8[..16] = "",
    color: u8[..6] = "",
}

struct Border {
    lines: BorderLine[5] = [BorderLine { .. }; 5],
    all: BorderLine = BorderLine { .. },
    up: i64 = -1,
    down: i64 = -1,
    active: bool = false,
}

fn border_line(line: BorderLine&, raw: const u8[:], color: bool) -> bool {
    if color { return xml_dom::parse_rgb(raw,line.color); }
    let value = docx_format::normalized_label(raw);
    for style in split(BORDER_STYLES,'|') {
        if formula::lower_ascii(style)[..] == value[..] {
            line.style.append(style);
            return true;
        }
    }
    return false;
}

fn border_option(border: Border&, name: const u8[:], raw: const u8[:]) -> bool {
    border.active = true;
    if name == "border-all" || name == "border-color" { return border_line(border.all,raw,name == "border-color"); }
    if name == "border-diagonal-up" || name == "border-diagonal-down" {
        let v = formula::lower_ascii(raw);
        if v[..] != "true" && v[..] != "false" { return false; }
        let bit = if v[..] == "true" { 1 } else { 0 };
        if name == "border-diagonal-up" { border.up = bit; } else { border.down = bit; }
        return true;
    }
    for edge,i in split(EDGES,' ') {
        if name == str("border-",edge)[..] { return border_line(border.lines[i],raw,false); }
        if name == str("border-",edge,"-color")[..] { return border_line(border.lines[i],raw,true); }
    }
    return false;
}

// Resolve defaults after parsing so flag order cannot change precedence.
fn resolve_border(border: Border&) -> bool {
    var outer = false;
    for i in 5 {
        if i < 4 && border.lines[i].style.len == 0 { border.lines[i].style.append(border.all.style[..]); }
        if border.lines[i].style.len == 0 || border.lines[i].style[..] == "none" {
            if border.lines[i].color.len > 0 { return false; }
        } else if i < 4 {
            outer = true;
            if border.lines[i].color.len == 0 { border.lines[i].color.append(border.all.color[..]); }
        }
    }
    return outer || border.all.color.len == 0;
}

fn border_tag(src: const u8[:], tag: const u8[:], attrs: const u8[:], remove: const u8[:], out: u8[>..]&) -> bool {
    format(out,"<",tag);
    if src.len > 0 {
        var parser = xml::parser_new(src);
        let t = xml::next_token(parser);
        if src[t.name_start..t.name_start+t.name_len] != tag { return false; }
        let data = src[t.data_start..t.data_start+t.data_len];
        var key: u8[>..] = [];
        var value: u8[>..] = [];
        var pos = 0;
        loop {
            let before = pos;
            if !xml::next_attr(data,pos,key,value) { if pos != data.len { return false; } break; }
            var keep = true;
            for omit in split(remove,' ') { if key[..] == omit { keep = false; } }
            if keep { out.push(' '); out.append(trim(data[before..pos])); }
        }
    }
    out.append(attrs);
    return true;
}

fn line_xml(src: const u8[:], tag: const u8[:], line: const BorderLine&, out: u8[>..]&) -> bool {
    var attrs: u8[>..] = [];
    if line.style[..] != "none" { format(attrs," style=\"",line.style[..],"\""); }
    if !border_tag(src,tag,attrs[..],"style",out) { return false; }
    var begin = 0;
    var end = 0;
    if src.len > 0 {
        var spans: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(src,tag,1,spans) || spans.len != 1 { return false; }
        begin = spans[0].inner_start;
        end = spans[0].inner_end;
    }
    var colors: xml_dom::Span[>..] = [];
    if src.len > 0 && (!xml_dom::find_spans_at_depth(src,"color",2,colors) || colors.len > 1) { return false; }
    var content: u8[>..] = [];
    if colors.len == 1 { content.append(src[begin..colors[0].start]); begin = colors[0].end; }
    if line.color.len > 0 {
        let old = if colors.len == 1 { src[colors[0].start..colors[0].end] } else { "" };
        if !border_tag(old,"color",str(" rgb=\"FF",line.color[..],"\"")[..],"rgb theme tint auto indexed",content) { return false; }
        content.append("/>");
    }
    content.append(src[begin..end]);
    if content.len == 0 { out.append("/>"); } else { format(out,">",content[..],"</",tag,">"); }
    return true;
}

fn border_xml(src: const u8[:], patch: const Border&, out: u8[>..]&) -> bool {
    var attrs: u8[>..] = [];
    var omit: u8[>..] = [];
    if patch.up >= 0 { format(attrs," diagonalUp=\"",patch.up,"\""); omit.append("diagonalUp "); }
    if patch.down >= 0 { format(attrs," diagonalDown=\"",patch.down,"\""); omit.append("diagonalDown"); }
    if !border_tag(src,"border",attrs[..],omit[..],out) { return false; }
    out.push('>');
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"border",1,spans) || spans.len != 1 { return false; }
    var cursor = spans[0].inner_start;
    let end = spans[0].inner_end;
    var pending: u8[>..] = [];
    for tag,i in split("start end left right top bottom diagonal vertical horizontal extLst",' ') {
        if !xml_dom::find_spans_at_depth(src,tag,2,spans) || spans.len > 1 { return false; }
        let edit = i >= 2 && i <= 6 && patch.lines[i-2].style.len > 0;
        if spans.len == 0 {
            if edit && !line_xml("",tag,patch.lines[i-2],pending) { return false; }
            continue;
        }
        let sp = spans[0];
        if cursor > sp.start { return false; }
        out.append(src[cursor..sp.start]);
        out.append(pending[..]);
        pending.clear();
        if edit {
            if !line_xml(src[sp.start..sp.end],tag,patch.lines[i-2],out) { return false; }
        } else { out.append(src[sp.start..sp.end]); }
        cursor = sp.end;
    }
    out.append(src[cursor..end]);
    out.append(pending[..]);
    out.append("</border>");
    return true;
}

fn border_id(src: const u8[:], base: i64, patch: const Border&, out: u8[>..]&) -> i64 {
    var groups: xml_dom::Span[>..] = [];
    var items: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"cellXfs",2,groups) || groups.len != 1 { return -1; }
    let styles = src[groups[0].start..groups[0].end];
    if !xml_dom::find_spans_at_depth(styles,"xf",2,items) || base < 0 || base >= items.len { return -1; }
    let raw = xlsx_io::attr(styles[items[base].start..items[base].end],"borderId");
    let n,valid = parse_int(raw[..]);
    if raw.len > 0 && !valid { return -1; }
    let id = if raw.len > 0 { n } else { 0 };
    if !xml_dom::find_spans_at_depth(src,"borders",2,groups) || groups.len != 1 { return -1; }
    let g = groups[0];
    let list = src[g.start..g.end];
    if !starts_with(list,"<borders") || !xml_dom::find_spans_at_depth(list,"border",2,items) ||
        id < 0 || id >= items.len { return -1; }
    var entry: u8[>..] = [];
    if !border_xml(list[items[id].start..items[id].end],patch,entry) { return -1; }
    for span,i in items { if list[span.start..span.end] == entry[..] { return i; } }
    if !append_record(src,g,"borders",items.len,entry[..],out) { return -1; }
    return items.len;
}
