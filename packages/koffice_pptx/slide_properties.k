// DrawingML CT_TextCharacterProperties children have a schema order. Keep
// unselected attributes and child markup, including hyperlinks and effects.
namespace slide_format;
import std;
import encoding.xml;
import koffice_docx;
import koffice_xml;
import .slide_save;

fn set_attribute(element: u8[>..]&, key: const u8[:], value: const u8[:]) -> bool {
    var parser = xml::parser_new(element[..]);
    let root = xml::next_token(parser);
    let attrs = element[root.data_start..root.data_start+root.data_len];
    var cursor = 0;
    var first = attrs.len;
    var last = attrs.len;
    var name: u8[>..] = [];
    var raw: u8[>..] = [];
    loop {
        let before = cursor;
        if !xml::next_attr(attrs,cursor,name,raw) { if cursor != attrs.len { return false; } break; }
        if name[..] != key { continue; }
        if first != attrs.len { return false; }
        first = before;
        last = cursor;
    }
    var next = str(element[..root.data_start+first]," ",key,"=\"");
    xml::escape_attr(value,next);
    next.push('"');
    next.append(element[root.data_start+last..]);
    element.clear();
    element.append(next[..]);
    return true;
}

fn order(tag: const u8[:]) -> i64 {
    var i = 0;
    for name in split("ln noFill solidFill gradFill blipFill pattFill grpFill effectLst effectDag highlight uLnTx uLn uFillTx uFill latin ea cs sym hlinkClick hlinkMouseOver rtl extLst",' ') {
        if name == tag { return i; }
        i++;
    }
    return i;
}

fn set_child(props: u8[>..]&, name: const u8[:], value: const u8[:]) -> bool {
    var spans: xml_dom::Span[>..] = [];
    if !ooxml::view_children(props[..],spans) { return false; }
    let weight = order(name);
    var found = xml_dom::Span { .. };
    var position = -1;
    for span in spans {
        let tag = ooxml::view_tag(props[span.start..span.end]);
        let rank = order(tag);
        if rank > weight && position < 0 { position = span.start; }
        if tag == name || (name == "solidFill" && rank >= 1 && rank <= 6) {
            if found.end > 0 { return false; }
            found = span;
        }
    }
    if found.end == 0 && value.len == 0 { return true; }
    let prefix = xml_dom::tag_prefix(props[..]);
    var child: u8[>..] = [];
    if value.len > 0 {
        if found.end > 0 && ooxml::view_tag(props[found.start..found.end]) == name {
            child.append(props[found.start..found.end]);
        } else { format(child,"<",prefix,name,"/>"); }
        if name == "solidFill" || name == "highlight" {
            if !set_color(child,name,value) { return false; }
        } else if !set_attribute(child,"typeface",value) { return false; }
    }
    var next: u8[>..] = [];
    if found.end > 0 { xml_dom::replace_span(props[..],found,child[..],next); }
    else if position >= 0 { format(next,props[..position],child[..],props[position..]); }
    else if !slide_save::insert_child(props[..],"rPr",1,child[..],next) { return false; }
    props.clear();
    props.append(next[..]);
    return true;
}

fn set_color(fill: u8[>..]&, name: const u8[:], value: const u8[:]) -> bool {
    let prefix = xml_dom::tag_prefix(fill[..]);
    var spans: xml_dom::Span[>..] = [];
    if !ooxml::view_children(fill[..],spans) || spans.len > 1 { return false; }
    var next: u8[>..] = [];
    var color: u8[>..] = [];
    if spans.len == 0 {
        format(color,"<",prefix,"srgbClr val=\"",value,"\"/>");
        if !slide_save::insert_child(fill[..],name,1,color[..],next) { return false; }
    } else {
        let span = spans[0];
        let old = fill[span.start..span.end];
        if ooxml::view_tag(old) == "srgbClr" {
            color.append(old);
            if !set_attribute(color,"val",value) { return false; }
        } else if name == "solidFill" && span.inner_end < span.end {
            format(color,"<",prefix,"srgbClr val=\"",value,"\">",fill[span.inner_start..span.inner_end],"</",prefix,"srgbClr>");
        } else { format(color,"<",prefix,"srgbClr val=\"",value,"\"/>"); }
        xml_dom::replace_span(fill[..],span,color[..],next);
    }
    fill.clear();
    fill.append(next[..]);
    return true;
}
