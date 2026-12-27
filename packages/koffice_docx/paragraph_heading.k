// Desktop style commands touch the body paragraph's pStyle only. The
// canonical IDs come from docx.HeadingLevel, never from localized names.
namespace docx_heading;
import std;
import encoding.xml;
import koffice_xml;
import koffice_opc;
import .word_inline;
import .splice;
import .format_runs;
import .add_part_word;
import .add_part_opc;
import .tables_parts;
import .validation;

const BODY: const u8[:] = "word/document.xml";
const STYLES: const u8[:] = "word/styles.xml";

struct Paragraph {
    props: xml_dom::Span = xml_dom::Span { .. },
    style: xml_dom::Span = xml_dom::Span { .. },
}

fn id(level: i64) -> const u8[:] {
    if level == 1 { return "Heading1"; }
    if level == 2 { return "Heading2"; }
    if level == 3 { return "Heading3"; }
    return "Normal";
}

fn current(para: const u8[:], inherited: const u8[:], info: Paragraph&) -> i64 {
    var children: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(para,"pPr",2,children) || children.len > 1 { return -1; }
    if children.len == 0 { return 0; }
    info.props = children[0];
    let props = para[info.props.start..info.props.end];
    for name in split("numPr outlineLvl pPrChange sectPr AlternateContent",' ') {
        if !xml_dom::find_spans_at_depth(props,name,2,children) || children.len > 0 { return -1; }
    }
    var scope = str(inherited);
    ooxml::inherit_word_attrs(scope,para);
    if !ooxml::word_fragment(props,scope[..]) ||
       !xml_dom::find_spans_at_depth(props,"pStyle",2,children) || children.len > 1 { return -1; }
    if children.len == 0 { return 0; }
    info.style = children[0];
    let style = props[info.style.start..info.style.end];
    ooxml::inherit_word_attrs(scope,props);
    if !ooxml::word_fragment(style,scope[..]) { return -1; }
    ooxml::inherit_word_attrs(scope,style);
    let attrs = ooxml::validation_attrs(style);
    let key = docx_format::word_val_key(attrs,scope[..]);
    if key.len == 0 { return -1; }
    let value = xml_dom::get_attr(attrs,key[..]);
    for level in 4 { if value[..] == id(level) { return level; } }
    return -1;
}

fn change(para: const u8[:], inherited: const u8[:], info: Paragraph, level: i64, out: u8[>..]&) -> bool {
    let p = info.props;
    let props = para[p.start..p.end];
    let style = info.style;
    var parser = xml::parser_new(para);
    let root = xml::next_token(parser);
    if p.end > 0 {
        if trim(para[parser.pos..p.start]).len > 0 { return false; }
        if style.end > 0 {
            if trim(props[style.inner_start..style.inner_end]).len > 0 { return false; }
            var pos = 0;
            var key: u8[>..] = [];
            var value: u8[>..] = [];
            let attrs = ooxml::validation_attrs(props[style.start..style.end]);
            var seen = false;
            while xml::next_attr(attrs,pos,key,value) {
                if key[..] == "xmlns" || starts_with(key[..],"xmlns:") { continue; }
                // current() has resolved the single Word attribute already.
                // Any other attribute, even a foreign val, must not be lost.
                if seen || xml_dom::local_name(key[..]) != "val" { return false; }
                seen = true;
            }
        }
    }
    let parent = if p.end > 0 { props } else { para };
    var scope = str(inherited);
    ooxml::inherit_word_attrs(scope,para);
    let prefix = xml_dom::tag_prefix(parent);
    var entry: u8[>..] = [];
    if level > 0 {
        var key: u8[>..] = [];
        var attributes: u8[>..] = [];
        if !docx_format::switch_attributes(parent,"",scope[..],id(level),key,attributes) { return false; }
        format(entry,"<",prefix,"pStyle",attributes[..],"/>");
    }
    if p.end == 0 {
        let wrapper = str("<",prefix,"pPr>",entry[..],"</",prefix,"pPr>");
        if root.kind == xml::TOK_SELF_CLOSE {
            format(out,para[..parser.pos-2],">",wrapper[..],"</",prefix,"p>");
        } else { format(out,para[..parser.pos],wrapper[..],para[parser.pos..]); }
    } else if style.end > 0 {
        format(out,para[..p.start+style.start],entry[..],para[p.start+style.end..]);
    } else if p.inner_end == p.end {
        ooxml::insert_word_child(para,p,entry[..],out);
    } else { format(out,para[..p.inner_start],entry[..],para[p.inner_start..]); }
    return true;
}

fn apply(book: opc::Book&, row: i64, level: i64) -> i64 {
    let src = opc::read(book,BODY);
    var spans: xml_dom::Span[>..] = [];
    if level < 0 || level > 3 || row < 1 || !ooxml::word_body_spans(src,"p",spans) || row > spans.len { return -1; }
    let p = spans[row-1];
    if !docx_splice::outside_field(src[..p.start]) { return -1; }
    let para = src[p.start..p.end];
    let scope = ooxml::word_story_attrs(src);
    var info = Paragraph { .. };
    let before = current(para,scope[..],info);
    if before < 0 { return -1; }
    if before == level { return 0; }
    var replacement: u8[>..] = [];
    var check = Paragraph { .. };
    if !change(para,scope[..],info,level,replacement) || current(replacement[..],scope[..],check) != level { return -1; }
    let result = str(src[..p.start],replacement[..],src[p.end..]);
    var root: u8[>..] = [];
    var ns: u8[>..] = [];
    if !xml_dom::root_info(src,root,ns) || (ns[..] != markup::WORD_NS && ns[..] != ooxml::PART_WORD_STRICT) ||
       !xml_dom::validate(result[..]) || !ensure_style(book,ns[..],before,level) { return -1; }
    return if opc::set_part(book,BODY,result[..]) { 1 } else { -1 };
}

// Only create the requested definition. Preserve existing fonts, document
// defaults, custom styles and relationship IDs in the original package.
fn definition(ns: const u8[:], level: i64) -> u8[>..] {
    let size = if level == 1 { 32 } else if level == 2 { 26 } else { 24 };
    let color = if level == 3 { "1F4D78" } else { "2E74B5" };
    return str("<w:style xmlns:w=\"",ns,"\" w:type=\"paragraph\" w:styleId=\"",id(level),"\">",
        "<w:name w:val=\"Heading ",level,"\"/><w:basedOn w:val=\"Normal\"/><w:next w:val=\"Normal\"/><w:qFormat/>",
        "<w:rPr><w:color w:val=\"",color,"\"/><w:sz w:val=\"",size,"\"/><w:szCs w:val=\"",size,"\"/></w:rPr></w:style>");
}

fn compatible_styles(src: const u8[:], before: i64, wanted: i64, found: bool&) -> bool {
    var entries: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"style",2,entries) { return false; }
    let root = ooxml::word_story_attrs(src);
    var seen: bool[4] = [false,false,false,false];
    var parts: xml_dom::Span[>..] = [];
    for sp in entries {
        let item = src[sp.start..sp.end];
        let attrs = ooxml::validation_attrs(item);
        let scope = str(attrs," ",root[..]);
        let prefix = xml_dom::tag_prefix(item);
        if prefix.len == 0 || !ooxml::word_fragment(item,root[..]) { return false; }
        let style = xml_dom::get_attr(attrs,str(prefix,"styleId")[..]);
        if style.len == 0 { return false; }
        let is_default = xml_dom::get_attr(attrs,str(prefix,"default")[..]);
        let kind = xml_dom::get_attr(attrs,str(prefix,"type")[..]);
        if kind[..] == "paragraph" && (is_default[..] == "1" || is_default[..] == "true") && style[..] != "Normal" { return false; }
        if style[..] != "Normal" && style[..] != id(before) && style[..] != id(wanted) { continue; }
        let level = if style[..] == "Normal" { 0 } else if style[..] == id(before) { before } else { wanted };
        let custom = xml_dom::get_attr(attrs,str(prefix,"customStyle")[..],"0");
        if seen[level] || kind[..] != "paragraph" || (custom[..] != "0" && custom[..] != "false") ||
           !xml_dom::find_spans_at_depth(item,"numPr",3,parts) || parts.len > 0 ||
           !xml_dom::find_spans_at_depth(item,"basedOn",2,parts) || parts.len > 1 { return false; }
        seen[level] = true;
        if parts.len == 1 {
            let base = item[parts[0].start..parts[0].end];
            let attr = ooxml::validation_attrs(base);
            let key = docx_format::word_val_key(attr,scope[..]);
            if level == 0 || key.len == 0 || xml_dom::get_attr(attr,key[..])[..] != "Normal" { return false; }
        }
    }
    found = seen[wanted];
    return true;
}

fn ensure_style(book: opc::Book&, ns: const u8[:], before: i64, wanted: i64) -> bool {
    let strict = ns == ooxml::PART_WORD_STRICT;
    let rels = opc::read(book,"word/_rels/document.xml.rels");
    let expected = str(if strict { ooxml::PART_R_STRICT } else { opc::R },"/styles");
    var links: xml_dom::Span[>..] = [];
    if rels.len > 0 && !xml_dom::find_spans_at_depth(rels,"Relationship",2,links) { return false; }
    var related = false;
    for link in links {
        let attr = ooxml::validation_attrs(rels[link.start..link.end]);
        let kind = xml_dom::get_attr(attr,"Type");
        if !ends_with(kind[..],"/styles") { continue; }
        let target = xml_dom::get_attr(attr,"Target");
        if related || kind[..] != expected[..] || ooxml::table_rel_target(BODY,target[..])[..] != STYLES ||
           xml_dom::get_attr(attr,"TargetMode","Internal")[..] != "Internal" { return false; }
        related = true;
    }
    if related != (opc::index(book,STYLES) >= 0) { return false; }
    if !related {
        if wanted == 0 { return true; }
        if ooxml::word_part_dependencies(book).len > 0 { return false; }
        let styles = str("<w:styles xmlns:w=\"",ns,"\">",definition(ns,wanted)[..],"</w:styles>");
        var rid: u8[>..] = [];
        var position = 0;
        return ooxml::add_owned_part(book,BODY,STYLES,"styles","wordprocessingml.styles",styles[..],strict,rid,position).len == 0;
    }
    let src = opc::read(book,STYLES);
    var name: u8[>..] = [];
    var uri: u8[>..] = [];
    var found = false;
    if !xml_dom::root_info(src,name,uri) || name[..] != "styles" || uri[..] != ns ||
        !compatible_styles(src,before,wanted,found) { return false; }
    if wanted == 0 || found { return true; }
    var roots: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"styles",1,roots) || roots.len != 1 { return false; }
    var out: u8[>..] = [];
    ooxml::insert_word_child(src,roots[0],definition(ns,wanted)[..],out);
    return xml_dom::validate(out[..]) && opc::set_part(book,STYLES,out[..]);
}
