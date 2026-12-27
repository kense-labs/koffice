// Spreadsheet fonts and cell formats are independent shared records.
// Derive from the original font, then share an identical derived record.
namespace xlsx_ops;
import std;
import encoding.xml;
import koffice_docx;
import koffice_xml;
import .sheet_io;
import .cell_formats;

fn font_options(a: const CellFormat&) -> bool {
    return a.centipoints > 0 || docx_format::has_style(a.font);
}

fn set_font(a: CellFormat&, patch: const docx_format::RunPatch&, centipoints: i64) -> const u8[:] {
    if patch.double_strike >= 0 || patch.text_case >= 0 || patch.highlight.len > 0 || patch.language.len > 0 {
        return "use.office.spreadsheet_run_format_unsupported";
    }
    if centipoints != 0 && (centipoints < 100 || centipoints > 40000) { return "use.office.font_size_invalid"; }
    a.font = patch;
    a.centipoints = centipoints;
    return "";
}

fn font_points(centipoints: i64) -> u8[>..] {
    var out = str(centipoints/100);
    if centipoints%100 > 0 {
        format(out,".",centipoints/10%10);
        if centipoints%10 > 0 { format(out,centipoints%10); }
    }
    return out;
}

fn patch_font(entry: u8[>..]&, tag: const u8[:], value: const u8[:]) -> bool {
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(entry[..],tag,2,spans) || spans.len > 1 { return false; }
    var child: u8[>..] = [];
    if value.len > 0 {
        format(child,"<",tag,if tag == "color" { " rgb=\"FF" } else { " val=\"" });
        xml::escape_attr(value,child);
        child.append("\"/>");
    }
    var next: u8[>..] = [];
    if spans.len == 1 {
        let span = spans[0];
        let old = entry[span.start..span.end];
        if span.inner_start != span.inner_end || xlsx_io::prefix(old).len > 0 { return false; }
        var parser = xml::parser_new(old);
        let t = xml::next_token(parser);
        let attrs = old[t.data_start..t.data_start+t.data_len];
        var pos = 0;
        var key: u8[>..] = [];
        var attr: u8[>..] = [];
        while xml::next_attr(attrs,pos,key,attr) {
            if tag == "color" {
                if find(" rgb theme indexed auto tint ",str(" ",key[..]," ")[..]) < 0 { return false; }
            } else if key[..] != "val" { return false; }
        }
        if pos != attrs.len { return false; }
        xml_dom::replace_span(entry[..],span,child[..],next);
    } else {
        if child.len == 0 { return true; }
        if !xml_dom::find_spans_at_depth(entry[..],"font",1,spans) || spans.len != 1 { return false; }
        xlsx_io::insert_child(entry[..],spans[0],spans[0].inner_end,child[..],next);
    }
    entry.clear();
    entry.append(next[..]);
    return true;
}

fn font_id(src: const u8[:], base: i64, format_patch: const CellFormat&, out: u8[>..]&) -> i64 {
    var groups: xml_dom::Span[>..] = [];
    var items: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"cellXfs",2,groups) || groups.len != 1 { return -1; }
    let styles = src[groups[0].start..groups[0].end];
    if !xml_dom::find_spans_at_depth(styles,"xf",2,items) || base < 0 || base >= items.len { return -1; }
    let raw = xlsx_io::attr(styles[items[base].start..items[base].end],"fontId");
    let id,valid = parse_int(if raw.len == 0 { "0" } else { raw[..] });
    if !valid || id < 0 { return -1; }
    if !xml_dom::find_spans_at_depth(src,"fonts",2,groups) || groups.len != 1 { return -1; }
    let g = groups[0];
    let list = src[g.start..g.end];
    if !starts_with(list,"<fonts") || !xml_dom::find_spans_at_depth(list,"font",2,items) || id >= items.len { return -1; }
    var entry = str(list[items[id].start..items[id].end]);
    if !starts_with(entry[..],"<font") { return -1; }
    let patch = format_patch.font;
    if patch.bold >= 0 && !patch_font(entry,"b",str(patch.bold)[..]) { return -1; }
    if patch.italic >= 0 && !patch_font(entry,"i",str(patch.italic)[..]) { return -1; }
    if patch.strike >= 0 && !patch_font(entry,"strike",str(patch.strike)[..]) { return -1; }
    if patch.family.len > 0 && (!patch_font(entry,"name",patch.family[..]) || !patch_font(entry,"scheme","")) { return -1; }
    if format_patch.centipoints > 0 && !patch_font(entry,"sz",font_points(format_patch.centipoints)[..]) { return -1; }
    if patch.color.len > 0 && !patch_font(entry,"color",patch.color[..]) { return -1; }
    if patch.underline >= 0 {
        let label = if patch.underline == 0 { "none" } else if patch.underline == 1 { "single" } else { "double" };
        if !patch_font(entry,"u",label) { return -1; }
    }
    if patch.script.len > 0 && !patch_font(entry,"vertAlign",patch.script[..]) { return -1; }
    for span,i in items { if list[span.start..span.end] == entry[..] { return i; } }
    if !append_record(src,g,"fonts",items.len,entry[..],out) { return -1; }
    return items.len;
}
