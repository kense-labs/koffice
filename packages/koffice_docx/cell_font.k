// Resolve SpreadsheetML text properties through cellXfs and the shared
// font collection. A missing flag inherits its default, unlike val="0".
namespace ooxml;
import std;
import encoding.xml;
import koffice_xml;

fn cell_font(src: const u8[:], xf: const u8[:], info: u8[>..]&) {
    format_property(info,"baseStyleId",element_attr(xf,"xfId")[..]);
    let raw = element_attr(xf,"fontId");
    let id,ok = parse_int(raw[..]);
    if !ok || id < 0 { return; }
    format_property(info,"fontId",raw[..]);
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"fonts",2,spans) || spans.len != 1 { return; }
    let group = src[spans[0].start..spans[0].end];
    if !xml_dom::find_spans_at_depth(group,"font",2,spans) || id >= spans.len { return; }
    let entry = group[spans[id].start..spans[id].end];
    let props: const u8[:][8] = ["font","size","bold","italic","strike","color","underline","script"];
    for tag,i in split("name sz b i strike color u vertAlign",' ') {
        if !xml_dom::find_spans_at_depth(entry,tag,2,spans) || spans.len != 1 { continue; }
        let child = entry[spans[0].start..spans[0].end];
        let value = element_attr(child,if tag == "color" { "rgb" } else { "val" });
        if tag == "b" || tag == "i" || tag == "strike" {
            if value.len == 0 || value[..] == "true" || value[..] == "1" { format_property(info,props[i],"true"); }
            else if value[..] == "false" || value[..] == "0" { format_property(info,props[i],"false"); }
        } else if tag == "color" {
            if value.len == 6 || value.len == 8 { format_property(info,"color",value[value.len-6..]); }
        } else if tag == "sz" {
            if value.len > 0 { format_property(info,"size",str(value[..],"pt")[..]); }
        } else if tag == "u" && value.len == 0 { format_property(info,"underline","single"); }
        else { format_property(info,props[i],value[..]); }
    }
}
