// Writer has one page geometry per document. Never project the final section
// across earlier sections, or read properties from a tracked change.
namespace writer;
import std;
import encoding.xml;
import koffice_opc;
import koffice_xml;
import .writer;
import .semantic;

struct PageLeaf {
    seen: bool = false,
    valid: bool = false,
    values: i64[7] = [-1,-1,-1,-1,-1,-1,-1],
}

fn section_word_tag(src: const u8[:], t: xml::Token, ancestors: const xml::Token[:], name: const u8[:]) -> bool {
    if xml_dom::local_name(src[t.name_start..t.name_start+t.name_len]) != name { return false; }
    let uri = ooxml::filter_namespace(src,t,ancestors,"");
    return uri[..] == markup::WORD_NS || uri[..] == ooxml::PART_WORD_STRICT;
}

fn page_attribute(src: const u8[:], tag: xml::Token, parents: const xml::Token[:], key: const u8[:], uri: const u8[:]) -> bool {
    let colon = find(key,":");
    if colon <= 0 { return false; }
    let declaration = str("xmlns:",key[..colon]);
    var current = tag;
    var i = parents.len;
    loop {
        let attrs = src[current.data_start..current.data_start+current.data_len];
        let ns = xml_dom::get_attr(attrs,declaration[..],"\x00");
        if ns[..] != "\x00" { return ns[..] == uri; }
        if i == 0 { return false; }
        i--;
        current = parents[i];
    }
}

fn page_properties(src: const u8[:], t: xml::Token, parents: const xml::Token[:], size: bool, leaf: PageLeaf&) {
    leaf.valid = false;
    if leaf.seen { return; }
    leaf.seen = true;
    let dimensions: const u8[:][4] = ["w","h","orient","code"];
    let margins: const u8[:][7] = ["top","bottom","left","right","header","footer","gutter"];
    let names = if size { dimensions[..] } else { margins[..] };
    let uri = ooxml::filter_namespace(src,t,parents,"");
    let attrs = src[t.data_start..t.data_start+t.data_len];
    var pos = 0;
    var key: u8[>..] = [];
    var value: u8[>..] = [];
    while xml::next_attr(attrs,pos,key,value) {
        if key[..] == "xmlns" || starts_with(key[..],"xmlns:") { continue; }
        if !page_attribute(src,t,parents,key[..],uri[..]) { return; }
        let name = xml_dom::local_name(key[..]);
        var index = 0;
        while index < names.len && names[index] != name { index++; }
        if index == names.len || leaf.values[index] >= 0 { return; }
        let raw = trim(value[..]);
        if size && index == 2 {
            if raw == "portrait" { leaf.values[index] = ORIENT_PORTRAIT; }
            else if raw == "landscape" { leaf.values[index] = ORIENT_LANDSCAPE; }
            else { return; }
        } else {
            let n,ok = parse_int(raw);
            if !ok { return; }
            if !size && index < 2 {
                if n < -2147483648 || n > 2147483647 { return; }
                leaf.values[index] = abs(n);
            } else {
                if n < 0 || n > 31680 || (size && index == 3 && n > 118) { return; }
                leaf.values[index] = n;
            }
        }
    }
    if size { leaf.valid = leaf.values[0] > 0 && leaf.values[1] > 0; return; }
    for n in leaf.values { if n < 0 { return; } }
    leaf.valid = true;
}

fn page_preset(w: i64, h: i64) -> i64 {
    let widths: i64[6] = [16838,11906,8391,12240,12240,15840];
    let heights: i64[6] = [23811,16838,11906,15840,20160,24480];
    for i in widths.len {
        if abs(min(w,h)-widths[i]) <= 2 && abs(max(w,h)-heights[i]) <= 2 { return i; }
    }
    return PAGE_CUSTOM;
}

// OOXML stores 15 twips per 96-dpi pixel. Preserve a minimum 1mm body
// when the two margins would otherwise consume the whole page.
fn page_margins(a: i64, b: i64, extent: i64) -> i64,i64 {
    let available = extent-4;
    if a+b <= available*15 { return (a+7)/15,(b+7)/15; }
    let first = (a*available+(a+b)/2)/(a+b);
    return first,available-first;
}

// The document editor defaults to 10.5pt body text, 1.5 line spacing
// and 6pt after a paragraph. Keep explicit writer heights independent.
fn add_body_paragraph(doc: WriterDocument&, text: const u8[:], para: const u8[:] = "",
                      inherited: const u8[:] = "", span: xml_dom::Span = xml_dom::Span { .. }) -> i64 {
    // Custom paper retains Writer's fixed line boxes unless direct
    // paragraph properties specify their own measurements.
    let custom = doc.section.size_preset == PAGE_CUSTOM;
    let index = add_paragraph(doc,text,if custom { 24 } else { 21 });
    if !custom { doc.blocks[index].space_after_px = 8; }
    if !doc.normal_style_known { doc.blocks[index].heading_level = -1; }
    if span.end == 0 { return index; }
    let properties = para[span.start..span.end];
    var scope = str(inherited);
    ooxml::inherit_word_attrs(scope,para);
    if !ooxml::word_fragment(properties,scope[..]) { return index; }
    ooxml::inherit_word_attrs(scope,properties);
    var children: xml_dom::Span[>..] = [];
    if !ooxml::word_children(properties,scope[..],"spacing",children) || children.len != 1 { return index; }
    let spacing = properties[children[0].start..children[0].end];
    ooxml::inherit_word_attrs(scope,spacing);
    let attrs = ooxml::validation_attrs(spacing);
    var key: u8[>..] = [];
    var value: u8[>..] = [];
    var pos = 0;
    var line = 0;
    var rule = str("auto");
    while xml::next_attr(attrs,pos,key,value) {
        let colon = find(key[..],":");
        if colon <= 0 || key[..colon] == "xmlns" { continue; }
        let uri = xml_dom::get_attr(scope[..],str("xmlns:",key[..colon])[..]);
        if uri[..] != markup::WORD_NS && uri[..] != ooxml::PART_WORD_STRICT { continue; }
        let name = key[colon+1..];
        if name == "lineRule" {
            rule.clear();
            rule.append(value[..]);
            continue;
        }
        let n,ok = parse_int(trim(value[..]));
        if !ok || n < 0 || n > 31680 { continue; }
        if name == "before" { doc.blocks[index].space_before_px = (n+7)/15; }
        else if name == "after" { doc.blocks[index].space_after_px = (n+7)/15; }
        else if name == "line" { line = n; }
    }
    if line > 0 {
        // Automatic line spacing uses 240ths of a 1.15 single line.
        // Exact and minimum rules are twip lengths instead.
        if rule[..] == "auto" { doc.blocks[index].height_px = max(1,(line*14*115+12000)/24000); }
        else if rule[..] == "exact" { doc.blocks[index].height_px = max(1,(line+7)/15); }
        else if rule[..] == "atLeast" { doc.blocks[index].height_px = max(16,(line+7)/15); }
    }
    return index;
}

fn imported_section(src: const u8[:]) -> SectionSpec {
    // Aster's default document padding is 25mm vertically, 23mm horizontally.
    let vertical = 1417;
    let horizontal = 1304;
    let fallback = SectionSpec { margin_top: (vertical+7)/15, margin_bottom: (vertical+7)/15,
        margin_left: (horizontal+7)/15, margin_right: (horizontal+7)/15, .. };
    var size = PageLeaf { .. };
    var margins = PageLeaf { .. };
    var parser = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    var section = false;
    var seen = false;
    var leaf = 0;
    var rtl = false;
    loop {
        let t = xml::next_token(parser);
        let depth = nest.names.len;
        if !xml_dom::step_nest(nest,src,t) { return fallback; }
        if t.kind == xml::TOK_EOF { break; }
        if t.kind == xml::TOK_END_ELEM {
            if depth == 3 { section = false; }
            if depth == 4 { leaf = 0; }
            continue;
        }
        let element = t.kind == xml::TOK_START_ELEM || t.kind == xml::TOK_SELF_CLOSE;
        let text = t.kind == xml::TOK_TEXT || t.kind == xml::TOK_CDATA;
        if leaf != 0 && (element || (text && trim(src[t.data_start..t.data_start+t.data_len]).len > 0)) {
            if leaf == 1 { size.valid = false; } else { margins.valid = false; }
        }
        if !element { continue; }
        let path = nest.names[..depth];
        if depth == 4 && section_word_tag(src,t,path,"sectPr") &&
           section_word_tag(src,path[3],path[..3],"pPr") && section_word_tag(src,path[2],path[..2],"p") { return fallback; }
        if depth == 2 && section_word_tag(src,t,path,"sectPr") {
            if seen || !section_word_tag(src,path[0],path[..0],"document") || !section_word_tag(src,path[1],path[..1],"body") { return fallback; }
            seen = true;
            section = t.kind == xml::TOK_START_ELEM;
        }
        if !section || depth != 3 { continue; }
        let dimensions = section_word_tag(src,t,path,"pgSz");
        if dimensions { page_properties(src,t,path,true,size); }
        else if section_word_tag(src,t,path,"pgMar") { page_properties(src,t,path,false,margins); }
        else {
            if section_word_tag(src,t,path,"rtlGutter") {
                rtl = true;
                var pos = 0;
                var key: u8[>..] = [];
                var val: u8[>..] = [];
                let uri = ooxml::filter_namespace(src,t,path,"");
                while xml::next_attr(src[t.data_start..t.data_start+t.data_len],pos,key,val) {
                    if xml_dom::local_name(key[..]) == "val" && page_attribute(src,t,path,key[..],uri[..]) {
                        rtl = val[..] == "1" || val[..] == "true" || val[..] == "on";
                    }
                }
            }
            continue;
        }
        if t.kind == xml::TOK_START_ELEM { leaf = if dimensions { 1 } else { 2 }; }
    }
    var spec = fallback;
    if size.valid {
        let w = size.values[0];
        let h = size.values[1];
        spec.width_px = max(96,(w+7)/15);
        spec.height_px = max(96,(h+7)/15);
        spec.size_preset = page_preset(w,h);
        if size.values[2] >= 0 { spec.orientation = size.values[2]; }
        else if w > h { spec.orientation = ORIENT_LANDSCAPE; }
    }
    var m = margins.values;
    if !margins.valid { m = [vertical,vertical,horizontal,horizontal,0,0,0]; }
    spec.gutter = (m[6]+7)/15;
    if rtl { m[3] += m[6]; } else { m[2] += m[6]; }
    let top,bottom = page_margins(m[0],m[1],spec.height_px);
    let left,right = page_margins(m[2],m[3],spec.width_px);
    if !section_set_margins(spec,top,bottom,left,right) { return fallback; }
    return spec;
}
