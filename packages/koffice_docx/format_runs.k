// Direct WordprocessingML run formatting. Ranges index decoded UTF-8 bytes
// in one body paragraph; style IDs are 1..4 and flags are independent bits.
namespace docx_format;
import std;
import encoding.xml;
import koffice_opc;
import koffice_xml;
import .splice;
import .word_inline;
import .run_style;
import .word_rewrite;
import .replace_runs;

struct Span {
    paragraph: i64 = 0,
    first: i64 = 0,
    count: i64 = 0,
    flags: i64 = 0,
    family: u8[..63] = "",
    rgb_set: bool = false,
    rgb: u32 = 0,
    highlight_set: bool = false,
    highlight_rgb: u32 = 0xFFF066,
    double_underline: bool = false,
    wavy_underline: bool = false,
    is_link: bool = false,
    vert_align: i64 = 0, // 0=baseline, 1=superscript, 2=subscript
    size_px: i64 = 0,    // 0=use paragraph block font size
    caps_mode: i64 = 0,  // 0=normal, 1=allCaps, 2=smallCaps
}

struct Run {
    start: i64 = 0,
    end: i64 = 0,
    link: i64 = -1,
    seen: i64 = 0,
    duplicate: bool = false,
    language: u8[..35] = "",
    has_language: bool = false,
    invalid_language: bool = false,
    first: i64 = 0,
    last: i64 = 0,
    flags: i64 = 0,
    family: u8[..63] = "",
    rgb_set: bool = false,
    rgb: u32 = 0,
    highlight_set: bool = false,
    highlight_rgb: u32 = 0xFFF066,
    double_underline: bool = false,
    wavy_underline: bool = false,
    vert_align: i64 = 0,
    size_px: i64 = 0,
    caps_mode: i64 = 0,
}

fn run_hex_nibble(ch: u8) -> i64 {
    if ch >= '0' && ch <= '9' { return (ch - '0') as i64; }
    if ch >= 'a' && ch <= 'f' { return 10 + (ch - 'a') as i64; }
    if ch >= 'A' && ch <= 'F' { return 10 + (ch - 'A') as i64; }
    return -1;
}

fn parse_run_rgb(s: const u8[:]) -> u32, bool {
    if s.len != 6 { return 0, false; }
    var v: i64 = 0;
    for i in 6 {
        let d = run_hex_nibble(s[i]);
        if d < 0 { return 0, false; }
        v = (v << 4) | d;
    }
    return v as u32, true;
}

fn parse_run_hex_byte(s: const u8[:]) -> i64, bool {
    if s.len != 2 { return 0, false; }
    let hi = run_hex_nibble(s[0]);
    let lo = run_hex_nibble(s[1]);
    if hi < 0 || lo < 0 { return 0, false; }
    return (hi << 4) | lo, true;
}

fn run_attr_local(attrs: const u8[:], local: const u8[:]) -> u8[>..] {
    var cursor = 0;
    var k: u8[>..] = [];
    var v: u8[>..] = [];
    while xml::next_attr(attrs, cursor, k, v) {
        if xml_dom::local_name(k[..]) == local { return v; }
    }
    return str("");
}

fn resolve_run_theme_rgb(name: const u8[:], pal: const u32[10]) -> u32, bool {
    if name == "accent1" { return pal[4], true; }
    if name == "accent2" { return pal[5], true; }
    if name == "accent3" { return pal[6], true; }
    if name == "accent4" { return pal[7], true; }
    if name == "accent5" { return pal[8], true; }
    if name == "accent6" { return pal[9], true; }
    if name == "hyperlink" { return 0x0563C1, true; }
    if name == "dark1" || name == "dk1" { return pal[1], true; }
    if name == "dark2" || name == "dk2" { return pal[3], true; }
    if name == "light1" || name == "lt1" { return pal[0], true; }
    if name == "light2" || name == "lt2" { return pal[2], true; }
    return 0, false;
}

fn apply_run_theme_mod(rgb: u32, tint_hex: const u8[:], shade_hex: const u8[:]) -> u32 {
    var cr = ((rgb >> 16) & 0xFF) as i64;
    var cg = ((rgb >> 8) & 0xFF) as i64;
    var cb = (rgb & 0xFF) as i64;
    let tint_v, tok = parse_run_hex_byte(trim(tint_hex));
    if tok {
        cr = cr + ((255 - cr) * (255 - tint_v) + 127) / 255;
        cg = cg + ((255 - cg) * (255 - tint_v) + 127) / 255;
        cb = cb + ((255 - cb) * (255 - tint_v) + 127) / 255;
    }
    let shade_v, sok = parse_run_hex_byte(trim(shade_hex));
    if sok {
        cr = (cr * shade_v + 127) / 255;
        cg = (cg * shade_v + 127) / 255;
        cb = (cb * shade_v + 127) / 255;
    }
    return ((clamp(cr, 0, 255) << 16) | (clamp(cg, 0, 255) << 8) | clamp(cb, 0, 255)) as u32;
}

fn highlight_named_rgb(name: const u8[:]) -> u32, bool {
    if name == "yellow" { return 0xFFF066, true; }
    if name == "green" { return 0x86EFAC, true; }
    if name == "cyan" { return 0x67E8F9, true; }
    if name == "magenta" { return 0xF5D0FE, true; }
    if name == "blue" { return 0x93C5FD, true; }
    if name == "red" { return 0xFCA5A5, true; }
    if name == "darkYellow" { return 0xFDE047, true; }
    if name == "lightGray" { return 0xE2E8F0, true; }
    if name == "darkGray" { return 0xCBD5E1, true; }
    return 0, false;
}

fn property(style: i64) -> const u8[:] {
    if style == 1 { return "w:b"; }
    if style == 2 { return "w:i"; }
    if style == 3 { return "w:u"; }
    return "w:strike";
}

fn flag(tag: const u8[:]) -> i64 {
    if tag == "w:b" { return 1; }
    if tag == "w:i" { return 2; }
    if tag == "w:u" { return 4; }
    if tag == "w:strike" || tag == "w:dstrike" { return 8; }
    return 0;
}

fn enabled_value(attrs: const u8[:], key: const u8[:] = "w:val") -> bool {
    let v = xml_dom::get_attr(attrs,key);
    return v[..] != "0" && v[..] != "false" && v[..] != "off" && v[..] != "none";
}

// The default namespace applies to elements only. A foreign prefix on
// val must neither control the toggle nor be removed when writing it.
fn word_val_key(attrs: const u8[:], scope: const u8[:]) -> u8[>..] {
    var cursor = 0;
    var k: u8[>..] = [];
    var value: u8[>..] = [];
    while xml::next_attr(attrs,cursor,k,value) {
        let colon = find(k[..],":");
        if colon <= 0 || k[colon+1..] != "val" || k[..colon] == "xmlns" { continue; }
        let uri = xml_dom::get_attr(scope,str("xmlns:",k[..colon])[..]);
        if uri[..] == markup::WORD_NS || uri[..] == ooxml::PART_WORD_STRICT ||
            (uri.len == 0 && k[..colon] == "w") { return k; }
    }
    return str("");
}

// Only qualified Word attributes participate. Keep extensions and hints intact.
fn font_attribute(key: const u8[:], scope: const u8[:]) -> i64 {
    let colon = find(key,":");
    if colon <= 0 || key[..colon] == "xmlns" { return 0; }
    let uri = xml_dom::get_attr(scope,str("xmlns:",key[..colon])[..]);
    if uri[..] != markup::WORD_NS && uri[..] != ooxml::PART_WORD_STRICT &&
        !(uri.len == 0 && key[..colon] == "w") { return 0; }
    let name = key[colon+1..];
    if name == "ascii" { return 1; }
    if name == "hAnsi" { return 2; }
    if name == "eastAsia" { return 4; }
    if name == "cs" { return 8; }
    if name == "asciiTheme" || name == "hAnsiTheme" || name == "eastAsiaTheme" ||
       name == "csTheme" || name == "cstheme" { return 16; }
    return 0;
}

fn uniform_family(latin: bool, ansi: bool, east_asia: bool, complex: bool, overridden: bool) -> bool
    ensures complete: !result || (latin && ansi && east_asia && complex)
    ensures direct: !result || !overridden
    ensures same_face: !latin || !ansi || !east_asia || !complex || overridden || result
{
    return latin && ansi && east_asia && complex && !overridden;
}

fn read_family(run: Run&, attrs: const u8[:], scope: const u8[:]) {
    var cursor = 0;
    var key: u8[>..] = [];
    var value: u8[>..] = [];
    var mask = 0;
    while xml::next_attr(attrs,cursor,key,value) {
        let part = font_attribute(key[..],scope);
        if part == 0 { continue; }
        if mask == 0 && value.len <= 63 { run.family.append(value[..]); }
        if value[..] != run.family[..] || (mask & part) != 0 { mask |= 16; }
        mask |= part;
    }
    // Theme references override explicit values. A mixed family is never a no-op.
    if !uniform_family((mask & 1) != 0,(mask & 2) != 0,(mask & 4) != 0,(mask & 8) != 0,(mask & 16) != 0) {
        run.family.clear();
    }
}

// Use the same tab and break conventions as xml_dom::extract_t_text.
// Only immediate properties of w:rPr affect a run, never its change history.
fn scan(src: const u8[:], runs: Run[>..]&, text: u8[>..]&, inherited: const u8[:] = "",
        theme_colors: const u32[10] = [0xFFFFFF, 0x000000, 0xE7E6E6, 0x44546A, 0x4472C4, 0xED7D31, 0xA5A5A5, 0xFFC000, 0x5B9BD5, 0x70AD47]) -> bool {
    runs.clear();
    text.clear();
    var p = xml::parser_new(src);
    var scope = str(inherited);
    var declarations: i64[..128] = [];
    var link = -1;
    var depth = 0;
    var run_depth = 0;
    var props = 0;
    var inside = false;
    var run = Run { .. };
    loop {
        let start = p.pos;
        let t = xml::next_token(p);
        if t.kind == xml::TOK_ERR { return false; }
        if t.kind == xml::TOK_EOF { return depth == 0; }
        let tag = xml_dom::local_name(src[t.name_start..t.name_start + t.name_len]);
        let attrs = src[t.data_start..t.data_start + t.data_len];
        if t.kind == xml::TOK_END_ELEM {
            if depth == 0 { return false; }
            depth--;
            ooxml::restore_word_attrs(scope,declarations[depth]);
            declarations.pop();
            if depth == 1 && tag == "hyperlink" { link = -1; }
            if depth+1 == run_depth && tag == "r" {
                run.end = p.pos;
                run.last = text.len;
                if run.last > run.first { runs.push(run); }
                run_depth = 0;
            }
            if depth+1 == props { props = 0; }
            if tag == "t" { inside = false; }
        } else if t.kind == xml::TOK_START_ELEM || t.kind == xml::TOK_SELF_CLOSE {
            let opening = t.kind == xml::TOK_START_ELEM;
            if depth >= 128 { return false; }
            let relevant = tag == "r" || tag == "rPr" || tag == "hyperlink" || (depth == props && props != 0);
            let word = relevant && ooxml::word_fragment(src[start..],scope[..]);
            let inherited_len = if find(attrs,"xmlns") < 0 { 0 } else { ooxml::inherit_word_attrs(scope,src[start..]) };
            if depth == 1 && word && tag == "hyperlink" && opening { link = start; }
            if word && tag == "r" && opening && run_depth == 0 {
                run_depth = depth+1;
                run = Run { start: start, link: link, first: text.len, .. };
            } else if word && tag == "rPr" && opening && depth == run_depth && run_depth != 0 {
                props = depth+1;
            } else if word && depth == props && props != 0 {
                if tag == "rFonts" {
                    if (run.seen & 16) != 0 { run.duplicate = true; }
                    run.seen |= 16;
                    read_family(run,attrs,scope[..]);
                }
                if tag == "lang" {
                    let key = word_val_key(attrs,scope[..]);
                    if run.has_language { run.invalid_language = true; }
                    else if key.len > 0 {
                        var patch = RunPatch { .. };
                        let language = xml_dom::get_attr(attrs,key[..]);
                        if !set_language(patch,language[..]) { run.invalid_language = true; }
                        else { run.language.append(language[..]); }
                    }
                    run.has_language = true;
                }
                if tag == "color" {
                    let key = word_val_key(attrs, scope[..]);
                    var rgb: u32 = 0;
                    var ok = false;
                    if key.len > 0 {
                        let cv = xml_dom::get_attr(attrs, key[..]);
                        rgb, ok = parse_run_rgb(cv[..]);
                    }
                    if !ok {
                        let tc = run_attr_local(attrs, "themeColor");
                        rgb, ok = resolve_run_theme_rgb(tc[..], theme_colors);
                        if ok {
                            let tt = run_attr_local(attrs, "themeTint");
                            let ts = run_attr_local(attrs, "themeShade");
                            rgb = apply_run_theme_mod(rgb, tt[..], ts[..]);
                        }
                    }
                    if ok { run.rgb_set = true; run.rgb = rgb; }
                }
                if tag == "sz" {
                    let key = word_val_key(attrs, scope[..]);
                    if key.len > 0 {
                        let sv = xml_dom::get_attr(attrs, key[..]);
                        let hp, ok = parse_int(trim(sv[..]));
                        if ok && hp >= 12 && hp <= 144 {
                            run.size_px = clamp((hp * 2 + 1) / 3, 8, 72);
                        }
                    }
                }
                if tag == "caps" || tag == "smallCaps" {
                    let key = word_val_key(attrs, scope[..]);
                    if key.len == 0 || enabled_value(attrs, key[..]) {
                        run.caps_mode = if tag == "caps" { 1 } else { 2 };
                    }
                }
                if tag == "highlight" {
                    let key = word_val_key(attrs, scope[..]);
                    if key.len > 0 {
                        let hv = xml_dom::get_attr(attrs, key[..]);
                        let hrgb, ok = highlight_named_rgb(hv[..]);
                        if ok { run.highlight_set = true; run.highlight_rgb = hrgb; }
                    }
                }
                if tag == "shd" && !run.highlight_set {
                    let fv = xml_dom::get_attr(attrs, "w:fill");
                    let hrgb, ok = parse_run_rgb(fv[..]);
                    if ok && hrgb != 0xFFFFFF { run.highlight_set = true; run.highlight_rgb = hrgb; }
                }
                if tag == "vertAlign" {
                    let key = word_val_key(attrs, scope[..]);
                    if key.len > 0 {
                        let vv = xml_dom::get_attr(attrs, key[..]);
                        if vv[..] == "superscript" { run.vert_align = 1; }
                        else if vv[..] == "subscript" { run.vert_align = 2; }
                    }
                }
                let bit = flag(str("w:",tag)[..]);
                if bit != 0 {
                    if (run.seen & bit) != 0 { run.duplicate = true; }
                    run.seen |= bit;
                    let key = word_val_key(attrs,scope[..]);
                    if key.len == 0 || enabled_value(attrs,key[..]) {
                        run.flags |= bit;
                        if tag == "u" && key.len > 0 {
                            let uv = xml_dom::get_attr(attrs, key[..]);
                            if uv[..] == "double" { run.double_underline = true; }
                            else if uv[..] == "wave" || uv[..] == "wavyHeavy" || uv[..] == "wavyDouble" { run.wavy_underline = true; }
                        }
                    }
                }
            }
            if opening {
                declarations.push(inherited_len);
                depth++;
                if tag == "t" { inside = true; }
            } else {
                ooxml::restore_word_attrs(scope,inherited_len);
                if tag == "br" || tag == "cr" { text.push('\n'); }
                else if tag == "tab" { text.push('\t'); }
            }
        } else if inside {
            if t.kind == xml::TOK_CDATA { text.append(attrs); }
            else if t.kind == xml::TOK_TEXT && !xml::unescape(attrs,text) { return false; }
        }
    }
}

fn read(book: const opc::Book&, out: Span[>..]&,
        theme_colors: const u32[10] = [0xFFFFFF, 0x000000, 0xE7E6E6, 0x44546A, 0x4472C4, 0xED7D31, 0xA5A5A5, 0xFFC000, 0x5B9BD5, 0x70AD47]) -> bool {
    out.clear();
    let src = opc::read(book,"word/document.xml");
    var paragraphs: xml_dom::Span[>..] = [];
    if !ooxml::word_body_spans(src,"p",paragraphs) { return false; }
    var text: u8[>..] = [];
    var runs: Run[>..] = [];
    let bindings = ooxml::word_story_attrs(src);
    for p, i in paragraphs {
        if !scan(src[p.start..p.end],runs,text,bindings[..],theme_colors) { out.clear(); return false; }
        for run in runs {
            if run.flags == 0 && run.family.len == 0 && !run.rgb_set && !run.highlight_set && run.vert_align == 0 && run.size_px == 0 && run.caps_mode == 0 { continue; }
            let last = out.len - 1;
            if last >= 0 && out[last].paragraph == i+1 && out[last].flags == run.flags && out[last].family[..] == run.family[..] &&
                out[last].rgb_set == run.rgb_set && out[last].rgb == run.rgb &&
                out[last].highlight_set == run.highlight_set && out[last].highlight_rgb == run.highlight_rgb &&
                out[last].double_underline == run.double_underline && out[last].wavy_underline == run.wavy_underline &&
                out[last].vert_align == run.vert_align && out[last].size_px == run.size_px && out[last].caps_mode == run.caps_mode &&
                out[last].first + out[last].count == run.first {
                out[last].count += run.last-run.first;
            } else {
                out.push(Span {
                    paragraph: i+1, first: run.first, count: run.last-run.first,
                    flags: run.flags, family: run.family,
                    rgb_set: run.rgb_set, rgb: run.rgb,
                    highlight_set: run.highlight_set, highlight_rgb: run.highlight_rgb,
                    double_underline: run.double_underline, wavy_underline: run.wavy_underline,
                    is_link: run.link >= 0, vert_align: run.vert_align, size_px: run.size_px, caps_mode: run.caps_mode,
                });
            }
        }
    }
    return true;
}

// Relative order of the switchable properties in CT_RPr.
fn rank(tag: const u8[:], paragraph: bool) -> i64 {
    if paragraph {
        // CT_PPr children following jc, including change tracking.
        for later in split("w:textDirection w:textAlignment w:textboxTightWrap w:outlineLvl w:divId w:cnfStyle w:rPr w:sectPr w:pPrChange",' ') {
            if tag == later { return 1; }
        }
        return 0;
    }
    let order: const u8[:][40] = [
        "w:rStyle","w:rFonts","w:b","w:bCs","w:i","w:iCs",
        "w:caps","w:smallCaps","w:strike","w:dstrike","w:outline","w:shadow",
        "w:emboss","w:imprint","w:noProof","w:snapToGrid","w:vanish","w:webHidden",
        "w:color","w:spacing","w:w","w:kern","w:position","w:sz",
        "w:szCs","w:highlight","w:u","w:effect","w:bdr","w:shd",
        "w:fitText","w:vertAlign","w:rtl","w:cs","w:em","w:lang",
        "w:eastAsianLayout","w:specVanish","w:oMath","w:rPrChange"];
    for name,i in order { if name == tag { return i; } }
    return order.len;
}

// Prefer the actual qualified val name. A default-namespace switch
// without a value needs an explicit, non-conflicting attribute prefix.
fn switch_attributes(element: const u8[:], attrs: const u8[:], bindings: const u8[:], value: const u8[:],
                     key: u8[>..]&, out: u8[>..]&) -> bool {
    var scope = str(bindings);
    ooxml::inherit_word_attrs(scope,element);
    key.clear();
    key.append(word_val_key(attrs,scope[..])[..]);
    let prefix = xml_dom::tag_prefix(element);
    out.clear();
    if key.len > 0 { format(out," ",key[..]); }
    else if prefix.len > 0 { format(out," ",prefix,"val"); }
    else {
        let uri = xml_dom::get_attr(scope[..],"xmlns");
        if uri[..] != markup::WORD_NS && uri[..] != ooxml::PART_WORD_STRICT { return false; }
        for n in 65 {
            let name = if n == 0 { str("w") } else { str("w",n) };
            let existing = xml_dom::get_attr(scope[..],str("xmlns:",name[..])[..]);
            if existing.len > 0 && existing[..] != uri[..] { continue; }
            if existing.len == 0 { format(out," xmlns:",name[..],"=\"",uri[..],"\""); }
            format(out," ",name[..],":val");
            break;
        }
        if out.len == 0 { return false; }
    }
    out.append("=\"");
    xml::escape_attr(value,out);
    out.push('"');
    return true;
}

// Change just w:val, retaining attributes such as underline color.
fn set_property(src: const u8[:], style: i64, enabled: bool, out: u8[>..]&,
                bindings: const u8[:] = "", prefix: const u8[:] = "w:") -> bool {
    let target = property(style);
    let value = if style == 3 { if enabled { "single" } else { "none" } }
        else if enabled { "1" } else { "0" };
    return put_property(src,target,value,style == 4,out,bindings,prefix);
}

fn font_attributes(value: const u8[:], prefix: const u8[:], scope: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var qualified = str(prefix);
    if qualified.len == 0 {
        // Default element namespaces do not qualify attributes.
        let uri = xml_dom::get_attr(scope,"xmlns");
        if uri[..] != markup::WORD_NS && uri[..] != ooxml::PART_WORD_STRICT { return false; }
        for n in 65 {
            let name = str("wf",n);
            let existing = xml_dom::get_attr(scope,str("xmlns:",name[..])[..]);
            if existing.len > 0 && existing[..] != uri[..] { continue; }
            if existing.len == 0 { format(out," xmlns:",name[..],"=\"",uri[..],"\""); }
            format(qualified,name[..],":");
            break;
        }
        if qualified.len == 0 { return false; }
    }
    for name in split("ascii hAnsi eastAsia cs",' ') {
        format(out," ",qualified[..],name,"=\"");
        xml::escape_attr(value,out);
        out.push('"');
    }
    return true;
}

fn put_property(src: const u8[:], target: const u8[:], value: const u8[:], include_double: bool, out: u8[>..]&,
                bindings: const u8[:] = "", prefix: const u8[:] = "w:") -> bool {
    let clear_latin = target == "w:lang" && value.len == 0;
    var attributes: u8[>..] = [];
    if target == "w:rFonts" {
        if !font_attributes(value,"w:",bindings,attributes) { return false; }
    } else {
        attributes.append(" w:val=\"");
        xml::escape_attr(value,attributes);
        attributes.push('"');
    }
    var preserved: u8[>..] = [];
    let paragraph = target == "w:jc";
    let container = if paragraph { "w:pPr" } else { "w:rPr" };
    var entry = str("<",target,attributes[..],"/>");
    // Desktop selection edits carry the in-scope bindings of the parent.
    // Bind new properties locally if w: does not name the Word vocabulary.
    if bindings.len > 0 && prefix != "w:" {
        var name = str("xmlns");
        if prefix.len > 0 { format(name,":",prefix[..prefix.len-1]); }
        let uri = xml_dom::get_attr(bindings,name[..]);
        if uri[..] != markup::WORD_NS && uri[..] != ooxml::PART_WORD_STRICT { return false; }
        entry.clear();
        format(entry,"<",target," xmlns:w=\"",uri[..],"\"",attributes[..],"/>");
        if src.len == 0 {
            format(out,"<",prefix,"rPr>",entry[..],"</",prefix,"rPr>");
            return true;
        }
    }
    if src.len == 0 {
        format(out,"<",container,">",entry[..],"</",container,">");
        return true;
    }
    var parser = xml::parser_new(src);
    let root = xml::next_token(parser);
    if root.kind == xml::TOK_SELF_CLOSE {
        format(out,src[..parser.pos-2],">",entry[..],"</",src[root.name_start..root.name_start+root.name_len],">");
        return true;
    }
    var depth = 1;
    let target_rank = rank(target,paragraph);
    var at = -1;
    var replace_start = -1;
    var replace_end = -1;
    loop {
        let pos = parser.pos;
        let t = xml::next_token(parser);
        if t.kind == xml::TOK_EOF || t.kind == xml::TOK_ERR { return false; }
        if t.kind == xml::TOK_END_ELEM {
            depth--;
            if depth == 0 {
                if at < 0 { at = pos; }
                break;
            }
        }
        if t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE { continue; }
        let raw_tag = src[t.name_start..t.name_start+t.name_len];
        var resolved = str(raw_tag);
        if bindings.len > 0 && depth == 1 {
            resolved.clear();
            if ooxml::word_fragment(src[pos..],bindings) { format(resolved,"w:",xml_dom::local_name(raw_tag)); }
        }
        let tag = resolved[..];
        if depth == 1 && at < 0 && rank(tag,paragraph) > target_rank { at = pos; }
        if depth == 1 && (tag == target || (include_double && tag == "w:dstrike")) {
            if replace_start >= 0 { return false; }
            let attrs = src[t.data_start..t.data_start+t.data_len];
            var val_key = str("w:val");
            var font_scope = str(bindings);
            if target == "w:rFonts" {
                ooxml::inherit_word_attrs(font_scope,src[pos..]);
                let tag_prefix = xml_dom::tag_prefix(src[pos..]);
                if bindings.len > 0 && tag_prefix != "w:" &&
                   !font_attributes(value,tag_prefix,font_scope[..],attributes) { return false; }
            } else if bindings.len > 0 {
                if !switch_attributes(src[pos..],attrs,bindings,value,val_key,attributes) { return false; }
            }
            if clear_latin {
                if val_key.len == 0 { return false; }
                attributes.clear();
            }
            replace_start = t.data_start;
            replace_end = t.data_start + t.data_len;
            var cursor = 0;
            var key: u8[>..] = [];
            var v: u8[>..] = [];
            loop {
                let before = cursor;
                if !xml::next_attr(attrs,cursor,key,v) {
                    if cursor != attrs.len { return false; }
                    break;
                }
                // Theme references override explicit values in Word.
                let k = key[..];
                if target == "w:rFonts" {
                    if font_attribute(k,font_scope[..]) != 0 { continue; }
                } else if k == val_key[..] || (target == "w:color" &&
                          (k == "w:themeColor" || k == "w:themeShade" || k == "w:themeTint")) { continue; }
                preserved.push(' ');
                preserved.append(trim(attrs[before..cursor]));
            }
        }
        if t.kind == xml::TOK_START_ELEM { depth++; }
    }
    if clear_latin && replace_start < 0 { return false; }
    if replace_start >= 0 {
        // Keep the existing attributes ahead of w:val for lossless property edits.
        format(out,src[..replace_start],preserved[..],attributes[..],src[replace_end..]);
    }
    else { format(out,src[..at],entry[..],src[at..]); }
    return true;
}

fn apply_property(out: u8[>..]&, tag: const u8[:], value: const u8[:]) -> bool {
    if value.len == 0 { return true; }
    var next: u8[>..] = [];
    if !put_property(out[..],tag,value,false,next) { return false; }
    out.clear();
    out.append(next[..]);
    return true;
}

fn patch_properties(src: const u8[:], patch: const RunPatch&, out: u8[>..]&) -> bool {
    let tags: const u8[:][9] = ["w:b","w:bCs","w:i","w:iCs","w:caps","w:smallCaps","w:strike","w:dstrike","w:u"];
    let caps = if patch.text_case < 0 { -1 } else if patch.text_case == 2 { 1 } else { 0 };
    let small = if patch.text_case < 0 { -1 } else if patch.text_case == 1 { 1 } else { 0 };
    let values: i64[9] = [patch.bold,patch.bold,patch.italic,patch.italic,caps,small,patch.strike,patch.double_strike,patch.underline];
    out.append(src);
    for n,i in values {
        if n == -1 { continue; }
        if n < 0 || n > 2 || (n == 2 && tags[i] != "w:u") { return false; }
        let value = if tags[i] == "w:u" { if n == 2 { "double" } else if n == 1 { "single" } else { "none" } }
                    else if n == 1 { "1" } else { "0" };
        if !apply_property(out,tags[i],value) { return false; }
    }
    if patch.half_points > 0 {
        let size = str(patch.half_points);
        if !apply_property(out,"w:sz",size[..]) || !apply_property(out,"w:szCs",size[..]) { return false; }
    }
    return apply_property(out,"w:rFonts",patch.family[..]) && apply_property(out,"w:color",patch.color[..]) &&
           apply_property(out,"w:highlight",patch.highlight[..]) && apply_property(out,"w:lang",patch.language[..]) &&
           apply_property(out,"w:vertAlign",patch.script[..]);
}

// Replacement is limited to plain text runs. Never discard field codes, drawings,
// tabs, or breaks when replacing a run's text. Style-only edits retain its payload.
fn edit_run(src: const u8[:], patch: const RunPatch&, replace: bool, text: const u8[:], out: u8[>..]&) -> bool {
    var props: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"rPr",2,props) || props.len > 1 { return false; }
    var parser = xml::parser_new(src);
    let root = xml::next_token(parser);
    if root.kind != xml::TOK_START_ELEM || src[root.name_start..root.name_start+root.name_len] != "w:r" { return false; }
    let start = if props.len == 0 { parser.pos } else { props[0].start };
    let end = if props.len == 0 { parser.pos } else { props[0].end };
    if trim(src[parser.pos..start]).len != 0 || (props.len > 0 && !starts_with(src[start..],"<w:rPr")) { return false; }
    out.append(src[..start]);
    var styled: u8[>..] = [];
    if !patch_properties(src[start..end],patch,styled) { return false; }
    out.append(styled[..]);
    if !replace { out.append(src[end..]); return true; }
    var texts: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"t",2,texts) || texts.len == 0 { return false; }
    var cursor = end;
    for part,i in texts {
        if part.start < cursor || trim(src[cursor..part.start]).len > 0 || !starts_with(src[part.start..],"<w:t") { return false; }
        out.append(src[cursor..part.start]);
        if i == 0 {
            out.append("<w:t xml:space=\"preserve\">");
            xml::escape_text(text,out);
            out.append("</w:t>");
        }
        cursor = part.end;
    }
    if trim(src[cursor..]) != "</w:r>" { return false; }
    out.append(src[cursor..]);
    return true;
}

const ALIGNMENTS: const u8[:] = "left|center|right|justify";

fn update_paragraph(book: opc::Book&, index: i64, alignment: const u8[:], replace: bool, text: const u8[:]) -> const u8[:] {
    if index < 1 { return "use.office.path_invalid"; }
    let patch = RunPatch { .. };
    return format_target(book,str("/body/p[",index,"]")[..],patch,alignment,replace,text);
}

fn update_run(book: opc::Book&, paragraph: i64, index: i64, patch: const RunPatch&, replace: bool, text: const u8[:]) -> const u8[:] {
    if paragraph < 1 || index < 1 { return "use.office.path_invalid"; }
    return format_target(book,str("/body/p[",paragraph,"]/r[",index,"]")[..],patch,"",replace,text);
}

fn raw_offset(raw: const u8[:], decoded: i64) -> i64 {
    var n = 0;
    var i = 0;
    var entity: u8[>..] = [];
    while n < decoded && i < raw.len {
        if raw[i] == '&' {
            let end = find(raw[i..],";");
            if end < 0 { return -1; }
            entity.clear();
            if !xml::unescape(raw[i..i+end+1],entity) { return -1; }
            n += entity.len;
            i += end+1;
        } else { i++; n++; }
    }
    return if n == decoded { i } else { -1 };
}

fn text_piece(src: const u8[:], sp: xml_dom::Span, decoded: const u8[:], lo: i64, hi: i64,
    out: u8[>..]&) -> bool {
    if lo == 0 && hi == decoded.len { out.append(src[sp.start..sp.end]); return true; }
    let raw = src[sp.inner_start..sp.inner_end];
    let a = raw_offset(raw,lo);
    let b = raw_offset(raw,hi);
    if a < 0 || b < a { return false; }
    var start = sp.start;
    if xml::is_ws(decoded[lo]) || xml::is_ws(decoded[hi-1]) {
        var parser = xml::parser_new(src[sp.start..sp.end]);
        let t = xml::next_token(parser);
        let attrs = sp.start+t.data_start;
        let f = docx_search::Fragment { first: 0, last: 0, start: sp.inner_start, end: sp.inner_end,
            attrs: attrs, attrs_end: attrs+t.data_len };
        if !docx_search::preserve_spaces(src,f,out,start) { return false; }
    }
    format(out,src[start..sp.inner_start],raw[a..b],src[sp.inner_end..sp.end]);
    return true;
}

// Split only at the selection boundaries. Keep multiple w:t children in
// their original order and duplicate only the containing run and properties.
fn split_run(src: const u8[:], lo: i64, hi: i64, style: i64, enabled: bool,
             out: u8[>..]&, inherited: const u8[:] = "", language: const u8[:] = "", family: const u8[:] = "") -> bool {
    var texts: xml_dom::Span[>..] = [];
    var props: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"t",2,texts) || texts.len == 0 ||
        !xml_dom::find_spans_at_depth(src,"rPr",2,props) || props.len > 1 { return false; }
    var parser = xml::parser_new(src);
    let root = xml::next_token(parser);
    let start = if props.len == 1 { props[0].start } else { parser.pos };
    let end = if props.len == 1 { props[0].end } else { parser.pos };
    if root.kind != xml::TOK_START_ELEM || end > texts[0].start { return false; }
    var styled: u8[>..] = [];
    var scope = str(inherited);
    ooxml::inherit_word_attrs(scope,src);
    if props.len > 0 { ooxml::inherit_word_attrs(scope,src[start..end]); }
    let prefix = xml_dom::tag_prefix(if props.len == 0 { src } else { src[start..end] });
    if family.len > 0 {
        if !put_property(src[start..end],"w:rFonts",family,false,styled,scope[..],prefix) { return false; }
    } else if style == 0 {
        if !put_property(src[start..end],"w:lang",language,false,styled,scope[..],prefix) { return false; }
    } else if !set_property(src[start..end],style,enabled,styled,scope[..],prefix) { return false; }
    let closing = rfind(src,"</");
    if closing < end { return false; }
    var prev = end;
    var offset = 0;
    var piece = -1;
    var decoded: u8[>..] = [];
    for t in texts {
        if trim(src[prev..t.start]).len != 0 { return false; }
        let raw = src[t.inner_start..t.inner_end];
        if contains(raw,'<') { return false; }
        decoded.clear();
        if !xml::unescape(raw,decoded) { return false; }
        // Keep any leading empty w:t nodes attached to the first piece.
        let gap = if piece < 0 { end } else { prev };
        var cur = 0;
        while cur < decoded.len {
            let at = offset + cur;
            let section = if at < lo { 0 } else if at < hi { 1 } else { 2 };
            let stop = if section == 0 { min(decoded.len,lo-offset) }
                else if section == 1 { min(decoded.len,hi-offset) } else { decoded.len };
            if section != piece {
                if piece >= 0 { out.append(src[closing..]); }
                out.append(src[..start]);
                if section == 1 { out.append(styled[..]); } else { out.append(src[start..end]); }
                piece = section;
            }
            if cur == 0 { out.append(src[gap..t.start]); }
            if !text_piece(src,t,decoded[..],cur,stop,out) { return false; }
            cur = stop;
        }
        if decoded.len == 0 && piece >= 0 { out.append(src[prev..t.end]); }
        offset += decoded.len;
        prev = t.end;
    }
    if closing < prev || trim(src[prev..closing]).len != 0 { return false; }
    out.append(src[prev..]);
    return true;
}

struct LanguageSelection {
    value: u8[..35] = "",
    mixed: bool = false,
    found: bool = false,
}

fn apply(book: opc::Book&, paragraph: i64, first: i64, count: i64, style: i64, enabled: bool) -> bool {
    if style < 1 || style > 4 { return false; }
    var ignored = LanguageSelection { .. };
    return edit_selection(book,paragraph,first,count,style,enabled,"",ignored) >= 0;
}

// Clearing the Latin override is explicit. An empty inspection must never remove a tag.
fn change_latin(has_direct: bool, has_tag: bool, same: bool, inherit_style: bool) -> bool
    ensures inspect_only: inherit_style || has_tag || !result
    ensures clear_override: !inherit_style || result == has_direct
    ensures same_tag: inherit_style || !same || !result
    ensures new_tag: inherit_style || !has_tag || same || result
{
    if inherit_style { return has_direct; }
    return has_tag && !same;
}

// The same run boundaries and protected ranges govern reading and editing.
fn edit_selection(book: opc::Book&, paragraph: i64, first: i64, count: i64, style: i64, enabled: bool,
                  language: const u8[:], selection: LanguageSelection&, inherit_style: bool = false,
                  family: const u8[:] = "") -> i64 {
    if family.len > 0 {
        var patch = RunPatch { .. };
        if style != 0 || language.len > 0 || inherit_style || !set_family(patch,family) { return -1; }
    }
    if inherit_style && (style != 0 || language.len != 0) { return -1; }
    if paragraph < 1 || first < 0 || count <= 0 { return -1; }
    let src = opc::read(book,"word/document.xml");
    var paragraphs: xml_dom::Span[>..] = [];
    if !ooxml::word_body_spans(src,"p",paragraphs) || paragraph > paragraphs.len { return -1; }
    let p = paragraphs[paragraph-1];
    if !docx_splice::outside_field(src[..p.start]) { return -1; }
    let frag = src[p.start..p.end];
    var seq = docx_search::Sequence { .. };
    var empty = -1;
    var bindings = ooxml::word_story_attrs(src);
    if !docx_splice::collect(frag,seq,empty,false,bindings[..]) || !docx_splice::boundary(seq.text[..],first) ||
        count > seq.text.len-first { return -1; }
    let finish = first+count;
    if !docx_splice::boundary(seq.text[..],finish) { return -1; }
    var runs: Run[>..] = [];
    var text: u8[>..] = [];
    if !scan(frag,runs,text,bindings[..]) || text[..] != seq.text[..] { return -1; }
    ooxml::inherit_word_attrs(bindings,frag);
    var changed: u8[>..] = [];
    var copied = 0;
    let mask = flag(property(style));
    for run in runs {
        if run.last <= first || run.first >= finish { continue; }
        if run.duplicate { return -1; }
        if family.len > 0 {
            if run.family[..] == family { continue; }
        } else if style == 0 {
            if run.invalid_language { return -1; }
            if !selection.found { selection.value.append(run.language[..]); selection.found = true; }
            else if selection.value[..] != run.language[..] { selection.mixed = true; }
            if !change_latin(run.language.len > 0,language.len > 0,run.language[..] == language,inherit_style) { continue; }
        } else if ((run.flags & mask) != 0) == enabled { continue; }
        changed.append(frag[copied..run.start]);
        let added = if run.link >= 0 { ooxml::inherit_word_attrs(bindings,frag[run.link..]) } else { 0 };
        if !split_run(frag[run.start..run.end],max(first,run.first)-run.first,
            min(finish,run.last)-run.first,style,enabled,changed,bindings[..],language,family) { return -1; }
        ooxml::restore_word_attrs(bindings,added);
        copied = run.end;
    }
    if family.len == 0 && style == 0 && !selection.found { return -1; }
    if copied == 0 { return 0; }
    changed.append(frag[copied..]);
    if !xml_dom::validate(changed[..]) || !xml_dom::extract_t_text(changed[..],text) ||
        text[..] != seq.text[..] { return -1; }
    let updated = str(src[..p.start],changed[..],src[p.end..]);
    return if opc::set_part(book,"word/document.xml",updated[..]) { 1 } else { -1 };
}
