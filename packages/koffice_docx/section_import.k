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

struct StyleVisual {
    style_id: u8[..48] = "",
    rgb_set: bool = false,
    rgb: u32 = 0,
    bold: bool = false,
    italic: bool = false,
    size_px: i64 = 0,
    align_set: bool = false,
    align: i64 = 0,
    space_before_px: i64 = -1,
    space_after_px: i64 = -1,
    shading_set: bool = false,
    shading_rgb: u32 = 0,
}

struct AbstractLevel {
    abstract_id: i64 = 0,
    ilvl: i64 = 0,
    is_bullet: bool = false,
    // OOXML numFmt values used for the visible list label. Zero is decimal,
    // one/two are lower/upper letters and three/four are lower/upper Roman.
    number_kind: i64 = 0,
    bullet_kind: u8 = '*', // '*', 'o', 's'
    label_prefix: u8[..8] = "",
    label_suffix: u8[..8] = ".",
    start_val: i64 = 1,
    left_px: i64 = 36,
    hanging_px: i64 = 18,
}

struct NumberingRule {
    num_id: i64 = 0,
    ilvl: i64 = 0,
    is_bullet: bool = false,
    number_kind: i64 = 0,
    bullet_kind: u8 = '*',
    label_prefix: u8[..8] = "",
    label_suffix: u8[..8] = ".",
    start_val: i64 = 1,
    left_px: i64 = 36,
    hanging_px: i64 = 18,
}

struct ListCounter {
    num_id: i64 = 0,
    ilvl: i64 = 0,
    next_val: i64 = 1,
}

fn doc_hex_nibble(ch: u8) -> i64 {
    if ch >= '0' && ch <= '9' { return (ch - '0') as i64; }
    if ch >= 'a' && ch <= 'f' { return 10 + (ch - 'a') as i64; }
    if ch >= 'A' && ch <= 'F' { return 10 + (ch - 'A') as i64; }
    return -1;
}

fn parse_doc_rgb(s: const u8[:]) -> u32, bool {
    if s.len != 6 { return 0, false; }
    var v: i64 = 0;
    for i in 6 {
        let d = doc_hex_nibble(s[i]);
        if d < 0 { return 0, false; }
        v = (v << 4) | d;
    }
    return v as u32, true;
}

fn word_attr_any(elem: const u8[:], local: const u8[:]) -> u8[>..] {
    let attrs = ooxml::validation_attrs(elem);
    var pos = 0;
    var key: u8[>..] = [];
    var value: u8[>..] = [];
    while xml::next_attr(attrs, pos, key, value) {
        if xml_dom::local_name(key[..]) == local { return value; }
    }
    return str("");
}

fn parse_styles_visuals(styles_xml: const u8[:], out: StyleVisual[>..]&,
                        theme_colors: const u32[10] = [0xFFFFFF, 0x000000, 0xE7E6E6, 0x44546A, 0x4472C4, 0xED7D31, 0xA5A5A5, 0xFFC000, 0x5B9BD5, 0x70AD47]) {
    out.clear();
    if styles_xml.len == 0 { return; }
    var entries: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(styles_xml, "style", 2, entries) { return; }
    var rprs: xml_dom::Span[>..] = [];
    var pprs: xml_dom::Span[>..] = [];
    var kids: xml_dom::Span[>..] = [];
    for sp in entries {
        let item = styles_xml[sp.start..sp.end];
        let sid = word_attr_any(item, "styleId");
        if sid.len == 0 || sid.len > 48 { continue; }
        var sv = StyleVisual { .. };
        sv.style_id.append(sid[..]);
        if xml_dom::find_spans_at_depth(item, "rPr", 2, rprs) && rprs.len > 0 {
            let rpr = item[rprs[0].start..rprs[0].end];
            if xml_dom::find_spans_at_depth(rpr, "color", 2, kids) && kids.len > 0 {
                let cel = rpr[kids[0].start..kids[0].end];
                let cv = word_attr_any(cel, "val");
                var rgb, ok = parse_doc_rgb(cv[..]);
                if !ok {
                    let tc = word_attr_any(cel, "themeColor");
                    rgb, ok = resolve_word_theme_rgb(tc[..], theme_colors);
                    if ok {
                        let tt = word_attr_any(cel, "themeTint");
                        let ts = word_attr_any(cel, "themeShade");
                        rgb = apply_word_theme_mod(rgb, tt[..], ts[..]);
                    }
                }
                if ok { sv.rgb_set = true; sv.rgb = rgb; }
            }
            if xml_dom::find_spans_at_depth(rpr, "b", 2, kids) && kids.len > 0 {
                let bv = word_attr_any(rpr[kids[0].start..kids[0].end], "val");
                if bv[..] != "0" && bv[..] != "false" { sv.bold = true; }
            }
            if xml_dom::find_spans_at_depth(rpr, "i", 2, kids) && kids.len > 0 {
                let iv = word_attr_any(rpr[kids[0].start..kids[0].end], "val");
                if iv[..] != "0" && iv[..] != "false" { sv.italic = true; }
            }
            if xml_dom::find_spans_at_depth(rpr, "sz", 2, kids) && kids.len > 0 {
                let sv_str = word_attr_any(rpr[kids[0].start..kids[0].end], "val");
                let hp, ok = parse_int(trim(sv_str[..]));
                if ok && hp >= 12 && hp <= 144 {
                    sv.size_px = (hp * 2 + 1) / 3;
                }
            }
        }
        if xml_dom::find_spans_at_depth(item, "pPr", 2, pprs) && pprs.len > 0 {
            let ppr = item[pprs[0].start..pprs[0].end];
            if xml_dom::find_spans_at_depth(ppr, "jc", 2, kids) && kids.len > 0 {
                let jc = word_attr_any(ppr[kids[0].start..kids[0].end], "val");
                if jc[..] == "center" { sv.align_set = true; sv.align = 1; }
                else if jc[..] == "right" || jc[..] == "end" { sv.align_set = true; sv.align = 2; }
                else if jc[..] == "both" { sv.align_set = true; sv.align = 3; }
                else if jc[..] == "left" || jc[..] == "start" { sv.align_set = true; sv.align = 0; }
            }
            if xml_dom::find_spans_at_depth(ppr, "spacing", 2, kids) && kids.len > 0 {
                let sp_el = ppr[kids[0].start..kids[0].end];
                let bef_s = word_attr_any(sp_el, "before");
                let bef, bok = parse_int(trim(bef_s[..]));
                if bok && bef >= 0 && bef <= 14400 { sv.space_before_px = (bef + 7) / 15; }
                let aft_s = word_attr_any(sp_el, "after");
                let aft, aok = parse_int(trim(aft_s[..]));
                if aok && aft >= 0 && aft <= 14400 { sv.space_after_px = (aft + 7) / 15; }
            }
            if xml_dom::find_spans_at_depth(ppr, "shd", 2, kids) && kids.len > 0 {
                let shd_el = ppr[kids[0].start..kids[0].end];
                let fv = word_attr_any(shd_el, "fill");
                var srgb, sok = parse_doc_rgb(fv[..]);
                if !sok {
                    let tf = word_attr_any(shd_el, "themeFill");
                    srgb, sok = resolve_word_theme_rgb(tf[..], theme_colors);
                    if sok {
                        let tft = word_attr_any(shd_el, "themeFillTint");
                        let tfs = word_attr_any(shd_el, "themeFillShade");
                        srgb = apply_word_theme_mod(srgb, tft[..], tfs[..]);
                    }
                }
                if sok && srgb != 0xFFFFFF {
                    sv.shading_set = true;
                    sv.shading_rgb = srgb;
                }
            }
        }
        if sv.rgb_set || sv.bold || sv.italic || sv.size_px > 0 ||
            sv.align_set || sv.space_before_px >= 0 || sv.space_after_px >= 0 || sv.shading_set {
            out.push(sv);
        }
    }
}

fn parse_numbering_rules(num_xml: const u8[:], out: NumberingRule[>..]&) {
    out.clear();
    if num_xml.len == 0 { return; }
    var abs_levels: AbstractLevel[>..] = [];
    var abs_spans: xml_dom::Span[>..] = [];
    var lvls: xml_dom::Span[>..] = [];
    var kids: xml_dom::Span[>..] = [];
    if xml_dom::find_spans_at_depth(num_xml, "abstractNum", 2, abs_spans) {
        for asp in abs_spans {
            let aitem = num_xml[asp.start..asp.end];
            let aid_s = word_attr_any(aitem, "abstractNumId");
            let aid, aok = parse_int(trim(aid_s[..]));
            if !aok { continue; }
            if !xml_dom::find_spans_at_depth(aitem, "lvl", 2, lvls) { continue; }
            for lsp in lvls {
                let litem = aitem[lsp.start..lsp.end];
                let ilvl_s = word_attr_any(litem, "ilvl");
                let ilvl, iok = parse_int(trim(ilvl_s[..]));
                if !iok || ilvl < 0 || ilvl > 8 { continue; }
                var al = AbstractLevel { abstract_id: aid, ilvl: ilvl, .. };
                if xml_dom::find_spans_at_depth(litem, "numFmt", 2, kids) && kids.len > 0 {
                    let nf = word_attr_any(litem[kids[0].start..kids[0].end], "val");
                    al.is_bullet = (nf[..] == "bullet");
                    if nf[..] == "lowerLetter" || nf[..] == "lowerAlpha" { al.number_kind = 1; }
                    else if nf[..] == "upperLetter" || nf[..] == "upperAlpha" { al.number_kind = 2; }
                    else if nf[..] == "lowerRoman" { al.number_kind = 3; }
                    else if nf[..] == "upperRoman" { al.number_kind = 4; }
                }
                if xml_dom::find_spans_at_depth(litem, "lvlText", 2, kids) && kids.len > 0 {
                    let lt = word_attr_any(litem[kids[0].start..kids[0].end], "val");
                    if lt[..] == "○" || lt[..] == "o" { al.bullet_kind = 'o'; }
                    else if lt[..] == "■" || lt[..] == "▪" { al.bullet_kind = 's'; }
                    else {
                        let marker = find(lt[..], "%1");
                        if marker >= 0 {
                            al.label_prefix.append(lt[..min(marker, 8)]);
                            let suffix_at = marker + 2;
                            if suffix_at < lt.len {
                                al.label_suffix.clear();
                                al.label_suffix.append(lt[suffix_at..min(lt.len, suffix_at + 8)]);
                            }
                        }
                    }
                }
                if xml_dom::find_spans_at_depth(litem, "start", 2, kids) && kids.len > 0 {
                    let st_s = word_attr_any(litem[kids[0].start..kids[0].end], "val");
                    let st, sok = parse_int(trim(st_s[..]));
                    if sok && st >= 0 { al.start_val = st; }
                }
                if xml_dom::find_spans_at_depth(litem, "pPr", 2, kids) && kids.len > 0 {
                    let ppr = litem[kids[0].start..kids[0].end];
                    var ind: xml_dom::Span[>..] = [];
                    if xml_dom::find_spans_at_depth(ppr, "ind", 2, ind) && ind.len > 0 {
                        let ie = ppr[ind[0].start..ind[0].end];
                        let lv_s = word_attr_any(ie, "left");
                        let lv, lok = parse_int(trim(lv_s[..]));
                        if lok && lv >= 0 && lv <= 14400 { al.left_px = (lv + 7) / 15; }
                        let hv_s = word_attr_any(ie, "hanging");
                        let hv, hok = parse_int(trim(hv_s[..]));
                        if hok && hv >= 0 && hv <= 7200 { al.hanging_px = (hv + 7) / 15; }
                    }
                }
                abs_levels.push(al);
            }
        }
    }
    var num_spans: xml_dom::Span[>..] = [];
    if xml_dom::find_spans_at_depth(num_xml, "num", 2, num_spans) {
        for nsp in num_spans {
            let nitem = num_xml[nsp.start..nsp.end];
            let nid_s = word_attr_any(nitem, "numId");
            let nid, nok = parse_int(trim(nid_s[..]));
            if !nok { continue; }
            if !xml_dom::find_spans_at_depth(nitem, "abstractNumId", 2, kids) || kids.len == 0 { continue; }
            let aid_s = word_attr_any(nitem[kids[0].start..kids[0].end], "val");
            let aid, aok = parse_int(trim(aid_s[..]));
            if !aok { continue; }
            // A concrete numbering instance can override the abstract list's
            // starting value for an individual level. Word writes this as
            // <w:lvlOverride w:ilvl="..."><w:startOverride w:val="..."/>.
            // Ignoring it makes a list reopen at the abstract start instead
            // of the value the author selected in the document.
            var overrides: xml_dom::Span[>..] = [];
            if !xml_dom::find_spans_at_depth(nitem, "lvlOverride", 2, overrides) {
                overrides.clear();
            }
            for al in abs_levels {
                if al.abstract_id == aid {
                    var start_val = al.start_val;
                    for osp in overrides {
                        let oitem = nitem[osp.start..osp.end];
                        let oilvl_s = word_attr_any(oitem, "ilvl");
                        let oilvl, oilvl_ok = parse_int(trim(oilvl_s[..]));
                        if !oilvl_ok || oilvl != al.ilvl { continue; }
                        if !xml_dom::find_spans_at_depth(oitem, "startOverride", 2, kids) || kids.len == 0 { continue; }
                        let override_s = word_attr_any(oitem[kids[0].start..kids[0].end], "val");
                        let override, override_ok = parse_int(trim(override_s[..]));
                        if override_ok && override >= 0 { start_val = override; }
                    }
                    out.push(NumberingRule {
                        num_id: nid, ilvl: al.ilvl, is_bullet: al.is_bullet,
                        number_kind: al.number_kind,
                        bullet_kind: al.bullet_kind,
                        label_prefix: al.label_prefix[..], label_suffix: al.label_suffix[..],
                        start_val: start_val,
                        left_px: al.left_px, hanging_px: al.hanging_px,
                    });
                }
            }
        }
    }
}

// Render the common Word numbering formats without collapsing them to decimal
// labels. The editor still keeps a bounded fallback for unusual formats.
fn list_label(value: i64, kind: i64, out: u8[>..]&) {
    out.clear();
    if kind == 1 || kind == 2 {
        var n = max(1, value);
        var tmp: u8[>..] = [];
        while n > 0 {
            let rem = (n - 1) % 26;
            let base = if kind == 2 { 'A' } else { 'a' };
            tmp.push((base + rem) as! u8);
            n = (n - 1) / 26;
        }
        var i = tmp.len;
        while i > 0 { i--; out.push(tmp[i]); }
        return;
    }
    if (kind == 3 || kind == 4) && value >= 1 && value <= 3999 {
        let nums: i64[13] = [1000,900,500,400,100,90,50,40,10,9,5,4,1];
        let syms: const u8[:][13] = if kind == 4
            { ["M","CM","D","CD","C","XC","L","XL","X","IX","V","IV","I"] }
            else { ["m","cm","d","cd","c","xc","l","xl","x","ix","v","iv","i"] };
        var n = value;
        for j in 13 {
            while n >= nums[j] { out.append(syms[j]); n -= nums[j]; }
        }
        return;
    }
    format(out, max(1,value));
}

fn parse_hex_byte(s: const u8[:]) -> i64, bool {
    if s.len != 2 { return 0, false; }
    var v = 0;
    for ch in s {
        v = v * 16;
        if ch >= '0' && ch <= '9' { v += (ch - '0') as i64; }
        else if ch >= 'a' && ch <= 'f' { v += 10 + (ch - 'a') as i64; }
        else if ch >= 'A' && ch <= 'F' { v += 10 + (ch - 'A') as i64; }
        else { return 0, false; }
    }
    return v, true;
}

fn apply_word_theme_mod(rgb: u32, tint_hex: const u8[:], shade_hex: const u8[:]) -> u32 {
    var cr = ((rgb >> 16) & 0xFF) as i64;
    var cg = ((rgb >> 8) & 0xFF) as i64;
    var cb = (rgb & 0xFF) as i64;
    let tint_v, tok = parse_hex_byte(trim(tint_hex));
    if tok {
        cr = cr + ((255 - cr) * (255 - tint_v) + 127) / 255;
        cg = cg + ((255 - cg) * (255 - tint_v) + 127) / 255;
        cb = cb + ((255 - cb) * (255 - tint_v) + 127) / 255;
    }
    let shade_v, sok = parse_hex_byte(trim(shade_hex));
    if sok {
        cr = (cr * shade_v + 127) / 255;
        cg = (cg * shade_v + 127) / 255;
        cb = (cb * shade_v + 127) / 255;
    }
    return ((clamp(cr, 0, 255) << 16) | (clamp(cg, 0, 255) << 8) | clamp(cb, 0, 255)) as u32;
}

fn read_word_theme_palette(theme_xml: const u8[:], pal: u32[10]&) {
    if theme_xml.len == 0 || find(theme_xml, "clrScheme") < 0 { return; }
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(theme_xml, "clrScheme", 3, spans) || spans.len == 0 { return; }
    let cs = theme_xml[spans[0].start..spans[0].end];
    let tags: const u8[:][10] = ["lt1", "dk1", "lt2", "dk2", "accent1", "accent2", "accent3", "accent4", "accent5", "accent6"];
    var kids: xml_dom::Span[>..] = [];
    var sub: xml_dom::Span[>..] = [];
    for ti in 10 {
        if !xml_dom::find_spans_at_depth(cs, tags[ti], 2, kids) || kids.len == 0 { continue; }
        let slot = cs[kids[0].start..kids[0].end];
        if xml_dom::find_spans_at_depth(slot, "srgbClr", 2, sub) && sub.len > 0 {
            let rgb, ok = parse_doc_rgb(word_attr_any(slot[sub[0].start..sub[0].end], "val")[..]);
            if ok { pal[ti] = rgb; }
        } else if xml_dom::find_spans_at_depth(slot, "sysClr", 2, sub) && sub.len > 0 {
            let rgb, ok = parse_doc_rgb(word_attr_any(slot[sub[0].start..sub[0].end], "lastClr")[..]);
            if ok { pal[ti] = rgb; }
        }
    }
}

fn resolve_word_theme_rgb(name: const u8[:], pal: const u32[10] = [0xFFFFFF, 0x000000, 0xE7E6E6, 0x44546A, 0x4472C4, 0xED7D31, 0xA5A5A5, 0xFFC000, 0x5B9BD5, 0x70AD47]) -> u32, bool {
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

fn parse_word_bdr_rgb(elem: const u8[:], theme_colors: const u32[10]) -> u32, bool {
    let c = word_attr_any(elem, "color");
    var rgb, ok = parse_doc_rgb(c[..]);
    if !ok {
        let tc = word_attr_any(elem, "themeColor");
        rgb, ok = resolve_word_theme_rgb(tc[..], theme_colors);
        if ok {
            let tt = word_attr_any(elem, "themeTint");
            let ts = word_attr_any(elem, "themeShade");
            rgb = apply_word_theme_mod(rgb, tt[..], ts[..]);
        }
    }
    return rgb, ok;
}

fn para_has_page_break_before(para: const u8[:]) -> bool {
    if find(para, "pageBreakBefore") < 0 { return false; }
    var pprs: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(para, "pPr", 2, pprs) || pprs.len == 0 { return false; }
    let ppr = para[pprs[0].start..pprs[0].end];
    var kids: xml_dom::Span[>..] = [];
    if xml_dom::find_spans_at_depth(ppr, "pageBreakBefore", 2, kids) && kids.len > 0 {
        let bv = word_attr_any(ppr[kids[0].start..kids[0].end], "val");
        return bv[..] != "0" && bv[..] != "false";
    }
    return false;
}

fn para_has_inline_page_break(para: const u8[:]) -> bool {
    if find(para, "type=\"page\"") < 0 && find(para, "type='page'") < 0 { return false; }
    return find(para, ":br") >= 0 || find(para, "<br") >= 0;
}

fn apply_paragraph_visuals(doc: WriterDocument&, index: i64, para: const u8[:],
                           styles: const StyleVisual[:], rules: const NumberingRule[:],
                           counters: ListCounter[>..]&) {
    if index < 0 || index >= doc.blocks.len { return; }
    var pprs: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(para, "pPr", 2, pprs) || pprs.len == 0 { return; }
    let ppr = para[pprs[0].start..pprs[0].end];
    var kids: xml_dom::Span[>..] = [];

    // 1. Style color & font size (e.g., Heading1..6, Title)
    var style_id: u8[>..] = [];
    if xml_dom::find_spans_at_depth(ppr, "pStyle", 2, kids) && kids.len > 0 {
        style_id = word_attr_any(ppr[kids[0].start..kids[0].end], "val");
    }
    if style_id.len > 0 {
        for sv in styles {
            if sv.style_id[..] == style_id[..] {
                if sv.rgb_set {
                    doc.blocks[index].rgb_set = true;
                    doc.blocks[index].rgb = sv.rgb;
                }
                if sv.bold {
                    doc.blocks[index].bold = true;
                }
                if sv.italic {
                    doc.blocks[index].italic = true;
                }
                if sv.size_px > 0 {
                    doc.blocks[index].font_size_px = sv.size_px;
                }
                if sv.align_set {
                    doc.blocks[index].align = sv.align;
                }
                if sv.space_before_px >= 0 && doc.blocks[index].space_before_px == 0 {
                    doc.blocks[index].space_before_px = sv.space_before_px;
                }
                if sv.space_after_px >= 0 {
                    doc.blocks[index].space_after_px = sv.space_after_px;
                }
                if sv.shading_set {
                    doc.blocks[index].shading_set = true;
                    doc.blocks[index].shading_rgb = sv.shading_rgb;
                }
                break;
            }
        }
    }

    // 2. Paragraph spacing for headings as well (body already parsed in add_body_paragraph)
    if doc.blocks[index].kind == BLK_HEADING && xml_dom::find_spans_at_depth(ppr, "spacing", 2, kids) && kids.len > 0 {
        let sp = ppr[kids[0].start..kids[0].end];
        let bef_s = word_attr_any(sp, "before");
        let bef, bok = parse_int(trim(bef_s[..]));
        if bok && bef >= 0 && bef <= 14400 { doc.blocks[index].space_before_px = (bef + 7) / 15; }
        let aft_s = word_attr_any(sp, "after");
        let aft, aok = parse_int(trim(aft_s[..]));
        if aok && aft >= 0 && aft <= 14400 { doc.blocks[index].space_after_px = (aft + 7) / 15; }
    }

    // 3. Paragraph alignment (w:jc)
    if xml_dom::find_spans_at_depth(ppr, "jc", 2, kids) && kids.len > 0 {
        let jc = word_attr_any(ppr[kids[0].start..kids[0].end], "val");
        if jc[..] == "center" { doc.blocks[index].align = 1; }
        else if jc[..] == "right" || jc[..] == "end" { doc.blocks[index].align = 2; }
        else if jc[..] == "both" { doc.blocks[index].align = 3; }
    }

    // 4. List numbering / bullets (w:numPr)
    var has_list = false;
    if xml_dom::find_spans_at_depth(ppr, "numPr", 2, kids) && kids.len > 0 {
        let np = ppr[kids[0].start..kids[0].end];
        var nk: xml_dom::Span[>..] = [];
        var num_id = 0;
        var ilvl = 0;
        if xml_dom::find_spans_at_depth(np, "numId", 2, nk) && nk.len > 0 {
            let v, ok = parse_int(trim(word_attr_any(np[nk[0].start..nk[0].end], "val")[..]));
            if ok { num_id = v; }
        }
        if xml_dom::find_spans_at_depth(np, "ilvl", 2, nk) && nk.len > 0 {
            let v, ok = parse_int(trim(word_attr_any(np[nk[0].start..nk[0].end], "val")[..]));
            if ok && v >= 0 && v <= 8 { ilvl = v; }
        }
        if num_id > 0 {
            for r in rules {
                if r.num_id == num_id && r.ilvl == ilvl {
                    has_list = true;
                    doc.blocks[index].left_indent_px = r.left_px;
                    doc.blocks[index].first_line_px = -r.hanging_px;
                    doc.blocks[index].list_prefix.clear();
                    if r.is_bullet {
                        doc.blocks[index].list_prefix.push(r.bullet_kind);
                    } else {
                        var seq = r.start_val;
                        var found = -1;
                        for ci in counters.len {
                            if counters[ci].num_id == num_id && counters[ci].ilvl == ilvl {
                                seq = counters[ci].next_val;
                                counters[ci].next_val = seq + 1;
                                found = ci;
                            } else if counters[ci].num_id == num_id && counters[ci].ilvl > ilvl {
                                counters[ci].next_val = 1;
                            }
                        }
                        if found < 0 {
                            counters.push(ListCounter { num_id: num_id, ilvl: ilvl, next_val: seq + 1 });
                        }
                        var number: u8[>..] = [];
                        list_label(seq, r.number_kind, number);
                        var label: u8[>..] = [];
                        label.append(r.label_prefix[..]);
                        label.append(number[..]);
                        label.append(r.label_suffix[..]);
                        doc.blocks[index].list_prefix.append(label[..min(label.len, 24)]);
                    }
                    break;
                }
            }
        }
    }

    // 5. Explicit paragraph indentation (w:ind)
    if xml_dom::find_spans_at_depth(ppr, "ind", 2, kids) && kids.len > 0 {
        let ie = ppr[kids[0].start..kids[0].end];
        let left_s = word_attr_any(ie, "left");
        let lv, lok = parse_int(trim(left_s[..]));
        if lok && lv >= 0 && lv <= 14400 { doc.blocks[index].left_indent_px = (lv + 7) / 15; }
        let start_s = word_attr_any(ie, "start");
        let sv, sok = parse_int(trim(start_s[..]));
        if !lok && sok && sv >= 0 && sv <= 14400 { doc.blocks[index].left_indent_px = (sv + 7) / 15; }
        let fl_s = word_attr_any(ie, "firstLine");
        let fl, flok = parse_int(trim(fl_s[..]));
        if flok && fl >= 0 && fl <= 7200 {
            doc.blocks[index].first_line_px = (fl + 7) / 15;
        } else {
            let flc_s = word_attr_any(ie, "firstLineChars");
            let flc, flcok = parse_int(trim(flc_s[..]));
            if flcok && flc > 0 && flc <= 2000 {
                doc.blocks[index].first_line_px = (flc * 14 + 50) / 100;
            }
        }
        let hang_s = word_attr_any(ie, "hanging");
        let hv, hok = parse_int(trim(hang_s[..]));
        if hok && hv >= 0 && hv <= 7200 {
            doc.blocks[index].first_line_px = -((hv + 7) / 15);
        }
    }
    // 5b. Explicit tab stops (<w:tabs><w:tab w:val w:pos w:leader/>)
    if xml_dom::find_spans_at_depth(ppr, "tabs", 2, kids) && kids.len > 0 {
        let tabs_el = ppr[kids[0].start..kids[0].end];
        var tkids: xml_dom::Span[>..] = [];
        if xml_dom::find_spans_at_depth(tabs_el, "tab", 2, tkids) && tkids.len > 0 {
            let te = tabs_el[tkids[0].start..tkids[0].end];
            let tv = word_attr_any(te, "val");
            let tp_s = word_attr_any(te, "pos");
            let tp, tpok = parse_int(trim(tp_s[..]));
            if tpok && tp > 0 && tp <= 20000 {
                doc.blocks[index].tab_stop_px = (tp + 7) / 15;
            }
            if tv[..] == "center" { doc.blocks[index].tab_align = 1; }
            else if tv[..] == "right" || tv[..] == "end" { doc.blocks[index].tab_align = 2; }
            else if tv[..] == "left" || tv[..] == "start" { doc.blocks[index].tab_align = 3; }
            let tl = word_attr_any(te, "leader");
            if tl[..] == "dot" || tl[..] == "middleDot" { doc.blocks[index].tab_leader = 1; }
            else if tl[..] == "underscore" || tl[..] == "hyphen" { doc.blocks[index].tab_leader = 2; }
        }
    }
    // 6. Paragraph background shading (<w:shd>) & left callout border (<w:pBdr><w:left>)
    if xml_dom::find_spans_at_depth(ppr, "shd", 2, kids) && kids.len > 0 {
        let shd_el = ppr[kids[0].start..kids[0].end];
        let fv = word_attr_any(shd_el, "fill");
        var srgb, sok = parse_doc_rgb(fv[..]);
        if !sok {
            srgb, sok = resolve_word_theme_rgb(word_attr_any(shd_el, "themeFill")[..], doc.theme_colors);
            if sok {
                srgb = apply_word_theme_mod(srgb, word_attr_any(shd_el, "themeFillTint")[..], word_attr_any(shd_el, "themeFillShade")[..]);
            }
        }
        if sok && srgb != 0xFFFFFF {
            doc.blocks[index].shading_set = true;
            doc.blocks[index].shading_rgb = srgb;
        }
    }
    if xml_dom::find_spans_at_depth(ppr, "pBdr", 2, kids) && kids.len > 0 {
        let bdr = ppr[kids[0].start..kids[0].end];
        var lkids: xml_dom::Span[>..] = [];
        if xml_dom::find_spans_at_depth(bdr, "left", 2, lkids) && lkids.len > 0 {
            let le = bdr[lkids[0].start..lkids[0].end];
            let lv = word_attr_any(le, "val");
            if lv.len > 0 && lv[..] != "none" && lv[..] != "nil" {
                doc.blocks[index].border_left_set = true;
                let lrgb, lok = parse_word_bdr_rgb(le, doc.theme_colors);
                if lok { doc.blocks[index].border_left_rgb = lrgb; }
            }
        }
        if xml_dom::find_spans_at_depth(bdr, "top", 2, lkids) && lkids.len > 0 {
            let te = bdr[lkids[0].start..lkids[0].end];
            let tv = word_attr_any(te, "val");
            if tv.len > 0 && tv[..] != "none" && tv[..] != "nil" {
                doc.blocks[index].border_top_set = true;
                if tv[..] == "dashed" || tv[..] == "dotted" || tv[..] == "dashSmallGap" || tv[..] == "dotDash" || tv[..] == "dotDotDash" {
                    doc.blocks[index].border_top_dashed = true;
                }
                let trgb, tok = parse_word_bdr_rgb(te, doc.theme_colors);
                if tok { doc.blocks[index].border_top_rgb = trgb; }
            }
        }
        if xml_dom::find_spans_at_depth(bdr, "right", 2, lkids) && lkids.len > 0 {
            let re = bdr[lkids[0].start..lkids[0].end];
            let rv = word_attr_any(re, "val");
            if rv.len > 0 && rv[..] != "none" && rv[..] != "nil" {
                doc.blocks[index].border_right_set = true;
                let rrgb, rok = parse_word_bdr_rgb(re, doc.theme_colors);
                if rok { doc.blocks[index].border_right_rgb = rrgb; }
            }
        }
        if xml_dom::find_spans_at_depth(bdr, "bottom", 2, lkids) && lkids.len > 0 {
            let be = bdr[lkids[0].start..lkids[0].end];
            let bv = word_attr_any(be, "val");
            if bv.len > 0 && bv[..] != "none" && bv[..] != "nil" {
                doc.blocks[index].border_bottom_set = true;
                if bv[..] == "double" || bv[..] == "thickThinSmallGap" || bv[..] == "thinThickSmallGap" {
                    doc.blocks[index].border_bottom_double = true;
                } else if bv[..] == "dashed" || bv[..] == "dotted" || bv[..] == "dashSmallGap" || bv[..] == "dotDash" || bv[..] == "dotDotDash" {
                    doc.blocks[index].border_bottom_dashed = true;
                }
                let brgb, bok = parse_word_bdr_rgb(be, doc.theme_colors);
                if bok { doc.blocks[index].border_bottom_rgb = brgb; }
                let bsz_s = word_attr_any(be, "sz");
                let bsz, bsz_ok = parse_int(trim(bsz_s[..]));
                if bsz_ok && bsz > 0 { doc.blocks[index].border_bottom_px = clamp((bsz + 3) / 6, 1, 6); }
            }
        }
    }
    let _ = has_list;
}

fn resolve_word_rel(book: const opc::Book&, rid: const u8[:]) -> u8[>..] {
    if rid.len == 0 { return []; }
    let rels = opc::read(book, "word/_rels/document.xml.rels");
    if rels.len == 0 { return []; }
    var p = xml::parser_new(rels);
    loop {
        let tok = xml::next_token(p);
        if tok.kind == xml::TOK_ERR || tok.kind == xml::TOK_EOF { return []; }
        if tok.kind != xml::TOK_START_ELEM && tok.kind != xml::TOK_SELF_CLOSE { continue; }
        if xml_dom::local_name(rels[tok.name_start..tok.name_start + tok.name_len]) != "Relationship" { continue; }
        let attrs = rels[tok.data_start..tok.data_start + tok.data_len];
        if xml_dom::get_attr(attrs, "Id")[..] != rid { continue; }
        if xml_dom::get_attr(attrs, "TargetMode")[..] == "External" { return []; }
        let target = xml_dom::get_attr(attrs, "Target");
        if target.len == 0 || contains(target[..], ':') || contains(target[..], '\\') || find(target[..], "..") >= 0 {
            return [];
        }
        if target[0] == '/' { return str(target[1..]); }
        return str("word/", target[..]);
    }
}

fn import_headers_footers(book: const opc::Book&, dxml: const u8[:], section: SectionSpec&) {
    var bgsp: xml_dom::Span[>..] = [];
    if find(dxml, "background") >= 0 && xml_dom::find_spans_at_depth(dxml, "background", 2, bgsp) && bgsp.len > 0 {
        let bgc = word_attr_any(dxml[bgsp[0].start..bgsp[0].end], "color");
        let brgb, bok = parse_doc_rgb(bgc[..]);
        if bok && brgb != 0xFFFFFF { section.page_color_rgb = brgb; }
    }
    var sects: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(dxml, "sectPr", 3, sects) || sects.len == 0 { return; }
    let sect = dxml[sects[sects.len - 1].start..sects[sects.len - 1].end];
    var kids: xml_dom::Span[>..] = [];
    if find(sect, "titlePg") >= 0 && xml_dom::find_spans_at_depth(sect, "titlePg", 2, kids) && kids.len > 0 {
        let tv = word_attr_any(sect[kids[0].start..kids[0].end], "val");
        if tv[..] != "0" && tv[..] != "false" { section.different_first_page = true; }
    }
    if find(sect, "pgBorders") >= 0 && xml_dom::find_spans_at_depth(sect, "pgBorders", 2, kids) && kids.len > 0 {
        section.page_border = true;
    }
    if find(sect, "cols") >= 0 && xml_dom::find_spans_at_depth(sect, "cols", 2, kids) && kids.len > 0 {
        let ce = sect[kids[0].start..kids[0].end];
        let cn = word_attr_any(ce, "num");
        let nv, nok = parse_int(trim(cn[..]));
        if nok && nv >= 2 && nv <= 6 { section.columns = nv; }
        let cs = word_attr_any(ce, "sep");
        if cs[..] == "1" || cs[..] == "true" { section.col_separator = true; }
    }
    if find(sect, "lnNumType") >= 0 && xml_dom::find_spans_at_depth(sect, "lnNumType", 2, kids) && kids.len > 0 {
        section.line_num_mode = LINE_NUM_CONTINUOUS;
    }
    var txt: u8[>..] = [];
    if xml_dom::find_spans_at_depth(sect, "headerReference", 2, kids) && kids.len > 0 {
        for hk in kids {
            let hnode = sect[hk.start..hk.end];
            let htype = word_attr_any(hnode, "type");
            let rid = word_attr_any(hnode, "id");
            let part = resolve_word_rel(book, rid[..]);
            if part.len == 0 { continue; }
            let hxml = opc::read(book, part[..]);
            if hxml.len == 0 { continue; }
            if section.watermark.len == 0 && find(hxml, "textpath") >= 0 {
                var wp = xml::parser_new(hxml);
                loop {
                    let wt = xml::next_token(wp);
                    if wt.kind == xml::TOK_ERR || wt.kind == xml::TOK_EOF { break; }
                    if (wt.kind == xml::TOK_START_ELEM || wt.kind == xml::TOK_SELF_CLOSE) &&
                        xml_dom::local_name(hxml[wt.name_start..wt.name_start + wt.name_len]) == "textpath" {
                        let wattrs = hxml[wt.data_start..wt.data_start + wt.data_len];
                        var wpos = 0; var wk: u8[>..] = []; var wv: u8[>..] = [];
                        while xml::next_attr(wattrs, wpos, wk, wv) {
                            if xml_dom::local_name(wk[..]) == "string" && wv.len > 0 {
                                section.watermark.append(wv[..min(wv.len, 64)]);
                                break;
                            }
                        }
                        break;
                    }
                }
            }
            if xml_dom::extract_t_text(hxml, txt) && txt.len > 0 {
                if htype[..] == "first" {
                    section.header_first.clear();
                    section.header_first.append(txt[..min(txt.len, 128)]);
                } else if section.header_default.len == 0 {
                    section.header_default.clear();
                    section.header_default.append(txt[..min(txt.len, 128)]);
                }
            }
        }
    }
    if xml_dom::find_spans_at_depth(sect, "footerReference", 2, kids) && kids.len > 0 {
        for fk in kids {
            let fnode = sect[fk.start..fk.end];
            let ftype = word_attr_any(fnode, "type");
            let rid = word_attr_any(fnode, "id");
            let part = resolve_word_rel(book, rid[..]);
            if part.len == 0 { continue; }
            let fxml = opc::read(book, part[..]);
            if fxml.len > 0 && xml_dom::extract_t_text(fxml, txt) && txt.len > 0 {
                if ftype[..] == "first" {
                    section.footer_first.clear();
                    section.footer_first.append(txt[..min(txt.len, 128)]);
                } else if section.footer_default.len == 0 {
                    section.footer_default.clear();
                    section.footer_default.append(txt[..min(txt.len, 128)]);
                }
            }
        }
    }
}

fn read_word_body_order(dxml: const u8[:], spans: xml_dom::Span[>..]&, is_table: bool[>..]&) -> bool {
    spans.clear();
    is_table.clear();
    var body_spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(dxml, "body", 2, body_spans) || body_spans.len != 1 { return false; }
    let body = dxml[body_spans[0].start..body_spans[0].end];
    let base = body_spans[0].start;
    var p = xml::parser_new(body);
    var depth = 0;
    var start = 0;
    var cur_kind = 0; // 1=p, 2=tbl
    loop {
        let pos = p.pos;
        let t = xml::next_token(p);
        if t.kind == xml::TOK_ERR { return false; }
        if t.kind == xml::TOK_EOF { return true; }
        let tag = xml_dom::local_name(body[t.name_start..t.name_start + t.name_len]);
        if t.kind == xml::TOK_START_ELEM {
            if depth == 1 && (tag == "p" || tag == "tbl") {
                start = pos;
                cur_kind = if tag == "tbl" { 2 } else { 1 };
            }
            depth++;
        } else if t.kind == xml::TOK_SELF_CLOSE {
            if depth == 1 && tag == "p" {
                spans.push(xml_dom::Span { start: base + pos, end: base + p.pos, inner_start: base + p.pos, inner_end: base + p.pos });
                is_table.push(false);
            }
        } else if t.kind == xml::TOK_END_ELEM {
            if depth <= 0 { return false; }
            depth--;
            if depth == 1 && cur_kind > 0 {
                spans.push(xml_dom::Span { start: base + start, end: base + p.pos, inner_start: base + start, inner_end: base + p.pos });
                is_table.push(cur_kind == 2);
                cur_kind = 0;
            }
        }
    }
}

fn import_word_table(doc: WriterDocument&, tbl_xml: const u8[:]) -> i64 {
    var meta = DocTableMeta { .. };
    if find(tbl_xml, "noHBand=\"0\"") >= 0 { meta.banded_rows = true; }
    var tprs: xml_dom::Span[>..] = [];
    var bdrs: xml_dom::Span[>..] = [];
    var kids: xml_dom::Span[>..] = [];
    if xml_dom::find_spans_at_depth(tbl_xml, "tblPr", 2, tprs) && tprs.len > 0 {
        let tpr = tbl_xml[tprs[0].start..tprs[0].end];
        if xml_dom::find_spans_at_depth(tpr, "tblW", 2, kids) && kids.len > 0 {
            let tw_el = tpr[kids[0].start..kids[0].end];
            let tw_type = word_attr_any(tw_el, "type");
            let tw_v, tw_ok = parse_int(trim(word_attr_any(tw_el, "w")[..]));
            if tw_ok && tw_v > 0 {
                if tw_type[..] == "pct" { meta.width_pct = clamp((tw_v + 25) / 50, 20, 100); }
                else if tw_type[..] == "dxa" { meta.width_pct = clamp((tw_v * 100 + 4513) / 9026, 20, 100); }
            }
        }
        if xml_dom::find_spans_at_depth(tpr, "jc", 2, kids) && kids.len > 0 {
            let jv = word_attr_any(tpr[kids[0].start..kids[0].end], "val");
            if jv[..] == "center" { meta.tbl_align = 1; }
            else if jv[..] == "right" || jv[..] == "end" { meta.tbl_align = 2; }
        }
        if xml_dom::find_spans_at_depth(tpr, "tblCellMar", 2, bdrs) && bdrs.len > 0 {
            let tcm = tpr[bdrs[0].start..bdrs[0].end];
            if xml_dom::find_spans_at_depth(tcm, "left", 2, kids) && kids.len > 0 {
                let lw, lok = parse_int(trim(word_attr_any(tcm[kids[0].start..kids[0].end], "w")[..]));
                if lok && lw >= 0 { meta.cell_pad_x = clamp((lw + 7) / 15, 2, 24); }
            } else if xml_dom::find_spans_at_depth(tcm, "start", 2, kids) && kids.len > 0 {
                let lw, lok = parse_int(trim(word_attr_any(tcm[kids[0].start..kids[0].end], "w")[..]));
                if lok && lw >= 0 { meta.cell_pad_x = clamp((lw + 7) / 15, 2, 24); }
            }
            if xml_dom::find_spans_at_depth(tcm, "top", 2, kids) && kids.len > 0 {
                let tw, tok = parse_int(trim(word_attr_any(tcm[kids[0].start..kids[0].end], "w")[..]));
                if tok && tw >= 0 { meta.cell_pad_y = clamp((tw + 7) / 15, 1, 16); }
            }
        }
        if xml_dom::find_spans_at_depth(tpr, "tblBorders", 2, bdrs) && bdrs.len > 0 {
            let bdr = tpr[bdrs[0].start..bdrs[0].end];
            if xml_dom::find_spans_at_depth(bdr, "top", 2, kids) && kids.len > 0 {
                let rgb, ok = parse_word_bdr_rgb(bdr[kids[0].start..kids[0].end], doc.theme_colors);
                if ok { meta.outer_rgb = rgb; }
            }
            if xml_dom::find_spans_at_depth(bdr, "insideH", 2, kids) && kids.len > 0 {
                let rgb, ok = parse_word_bdr_rgb(bdr[kids[0].start..kids[0].end], doc.theme_colors);
                if ok { meta.border_rgb = rgb; }
            }
            if xml_dom::find_spans_at_depth(bdr, "insideV", 2, kids) && kids.len > 0 {
                let iv = word_attr_any(bdr[kids[0].start..kids[0].end], "val");
                if iv[..] == "none" || iv[..] == "nil" { meta.hide_inside_v = true; }
            }
        }
    }
    let tid = doc.tables.len;
    var grids: xml_dom::Span[>..] = [];
    if xml_dom::find_spans_at_depth(tbl_xml, "tblGrid", 2, grids) && grids.len > 0 {
        let gxml = tbl_xml[grids[0].start..grids[0].end];
        if xml_dom::find_spans_at_depth(gxml, "gridCol", 2, kids) {
            for gsp, gi in kids {
                if gi >= 16 { break; }
                let gw, ok = parse_int(trim(word_attr_any(gxml[gsp.start..gsp.end], "w")[..]));
                if ok && gw > 0 {
                    meta.col_weights[gi] = gw;
                    meta.col_weight_sum += gw;
                }
            }
        }
    }
    var rows: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(tbl_xml, "tr", 2, rows) || rows.len == 0 { return -1; }
    var max_cols = 1;
    var cell_txt: u8[>..] = [];
    for rspan, ri in rows {
        let rxml = tbl_xml[rspan.start..rspan.end];
        if ri == 0 && find(rxml, "tblHeader") >= 0 { meta.repeat_header = true; }
        var row_px = 32;
        var trprs: xml_dom::Span[>..] = [];
        if xml_dom::find_spans_at_depth(rxml, "trPr", 2, trprs) && trprs.len > 0 {
            let trpr = rxml[trprs[0].start..trprs[0].end];
            if xml_dom::find_spans_at_depth(trpr, "trHeight", 2, kids) && kids.len > 0 {
                let hv, ok = parse_int(trim(word_attr_any(trpr[kids[0].start..kids[0].end], "val")[..]));
                if ok && hv > 0 { row_px = clamp((hv + 7) / 15, 22, 240); }
            }
        }
        if ri < 32 {
            meta.row_heights[ri] = row_px;
            meta.row_height_sum += row_px;
        }
        var tcs: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(rxml, "tc", 2, tcs) { continue; }
        var col = 0;
        for cspan in tcs {
            let cxml = rxml[cspan.start..cspan.end];
            var cell = DocTableCell { table_id: tid, row: ri, col: col, col_span: 1, .. };
            var tcprs: xml_dom::Span[>..] = [];
            if xml_dom::find_spans_at_depth(cxml, "tcPr", 2, tcprs) && tcprs.len > 0 {
                let tcpr = cxml[tcprs[0].start..tcprs[0].end];
                if xml_dom::find_spans_at_depth(tcpr, "gridSpan", 2, kids) && kids.len > 0 {
                    let gs, ok = parse_int(trim(word_attr_any(tcpr[kids[0].start..kids[0].end], "val")[..]));
                    if ok && gs >= 1 && gs <= 24 { cell.col_span = gs; }
                }
                if xml_dom::find_spans_at_depth(tcpr, "shd", 2, kids) && kids.len > 0 {
                    let shd_c = tcpr[kids[0].start..kids[0].end];
                    var rgb, ok = parse_doc_rgb(word_attr_any(shd_c, "fill")[..]);
                    if !ok {
                        rgb, ok = resolve_word_theme_rgb(word_attr_any(shd_c, "themeFill")[..], doc.theme_colors);
                        if ok {
                            let th_t = word_attr_any(shd_c, "themeFillTint");
                            let th_t_fb = word_attr_any(shd_c, "themeTint");
                            let th_s = word_attr_any(shd_c, "themeFillShade");
                            let th_s_fb = word_attr_any(shd_c, "themeShade");
                            rgb = apply_word_theme_mod(rgb,
                                if th_t.len > 0 { th_t[..] } else { th_t_fb[..] },
                                if th_s.len > 0 { th_s[..] } else { th_s_fb[..] });
                        }
                    }
                    if ok { cell.fill_set = true; cell.fill_rgb = rgb; }
                }
                if xml_dom::find_spans_at_depth(tcpr, "vAlign", 2, kids) && kids.len > 0 {
                    let va = word_attr_any(tcpr[kids[0].start..kids[0].end], "val");
                    if va[..] == "top" { cell.v_align = 0; }
                    else if va[..] == "bottom" { cell.v_align = 2; }
                    else { cell.v_align = 1; }
                }
                if xml_dom::find_spans_at_depth(tcpr, "tcBorders", 2, kids) && kids.len > 0 {
                    let tcb = tcpr[kids[0].start..kids[0].end];
                    var bkids: xml_dom::Span[>..] = [];
                    if xml_dom::find_spans_at_depth(tcb, "top", 2, bkids) && bkids.len > 0 {
                        let be = tcb[bkids[0].start..bkids[0].end];
                        let bv = word_attr_any(be, "val");
                        if bv[..] == "none" || bv[..] == "nil" { cell.border_mask &= ~1; }
                        else {
                            let bc = word_attr_any(be, "color");
                            let brgb, bok = parse_doc_rgb(bc[..]);
                            if bok { cell.border_rgb_set = true; cell.border_rgb = brgb; }
                        }
                    }
                    if xml_dom::find_spans_at_depth(tcb, "right", 2, bkids) && bkids.len > 0 {
                        let be = tcb[bkids[0].start..bkids[0].end];
                        let bv = word_attr_any(be, "val");
                        if bv[..] == "none" || bv[..] == "nil" { cell.border_mask &= ~2; }
                    }
                    if xml_dom::find_spans_at_depth(tcb, "bottom", 2, bkids) && bkids.len > 0 {
                        let be = tcb[bkids[0].start..bkids[0].end];
                        let bv = word_attr_any(be, "val");
                        if bv[..] == "none" || bv[..] == "nil" { cell.border_mask &= ~4; }
                        else {
                            if bv[..] == "double" { cell.bottom_double = true; }
                            let bsz_s = word_attr_any(be, "sz");
                            let bsz, bsz_ok = parse_int(trim(bsz_s[..]));
                            if bsz_ok && bsz >= 12 { cell.bottom_thick = true; }
                            let bc = word_attr_any(be, "color");
                            var brgb, bok = parse_doc_rgb(bc[..]);
                            if !bok {
                                let btc = word_attr_any(be, "themeColor");
                                brgb, bok = resolve_word_theme_rgb(btc[..], doc.theme_colors);
                            }
                            if bok { cell.border_rgb_set = true; cell.border_rgb = brgb; }
                        }
                    }
                    if xml_dom::find_spans_at_depth(tcb, "left", 2, bkids) && bkids.len > 0 {
                        let be = tcb[bkids[0].start..bkids[0].end];
                        let bv = word_attr_any(be, "val");
                        if bv[..] == "none" || bv[..] == "nil" { cell.border_mask &= ~8; }
                    }
                }
                if xml_dom::find_spans_at_depth(tcpr, "vMerge", 2, kids) && kids.len > 0 {
                    let vm = word_attr_any(tcpr[kids[0].start..kids[0].end], "val");
                    if vm[..] != "restart" {
                        cell.v_merge_cont = true;
                        var prev_i = doc.table_cells.len - 1;
                        while prev_i >= 0 && doc.table_cells[prev_i].table_id == tid {
                            if doc.table_cells[prev_i].col == col && !doc.table_cells[prev_i].v_merge_cont {
                                doc.table_cells[prev_i].row_span++;
                                break;
                            }
                            prev_i--;
                        }
                    }
                }
            }
            var jcs: xml_dom::Span[>..] = [];
            if xml_dom::find_spans_at_depth(cxml, "jc", 4, jcs) && jcs.len > 0 {
                let jv = word_attr_any(cxml[jcs[0].start..jcs[0].end], "val");
                if jv[..] == "center" { cell.align = 1; }
                else if jv[..] == "right" || jv[..] == "end" { cell.align = 2; }
            }
            // Inspect first paragraph run style for bold/color
            var rprs: xml_dom::Span[>..] = [];
            if xml_dom::find_spans_at_depth(cxml, "rPr", 4, rprs) && rprs.len > 0 {
                let rpr = cxml[rprs[0].start..rprs[0].end];
                if xml_dom::find_spans_at_depth(rpr, "b", 2, kids) && kids.len > 0 {
                    let bv = word_attr_any(rpr[kids[0].start..kids[0].end], "val");
                    if bv[..] != "0" && bv[..] != "false" { cell.bold = true; }
                }
                if xml_dom::find_spans_at_depth(rpr, "i", 2, kids) && kids.len > 0 {
                    let iv = word_attr_any(rpr[kids[0].start..kids[0].end], "val");
                    if iv[..] != "0" && iv[..] != "false" { cell.italic = true; }
                }
                if xml_dom::find_spans_at_depth(rpr, "u", 2, kids) && kids.len > 0 {
                    let uv = word_attr_any(rpr[kids[0].start..kids[0].end], "val");
                    if uv[..] != "none" && uv[..] != "0" && uv[..] != "false" { cell.underline = true; }
                }
                if xml_dom::find_spans_at_depth(rpr, "color", 2, kids) && kids.len > 0 {
                    let clr_c = rpr[kids[0].start..kids[0].end];
                    var rgb, ok = parse_doc_rgb(word_attr_any(clr_c, "val")[..]);
                    if !ok {
                        rgb, ok = resolve_word_theme_rgb(word_attr_any(clr_c, "themeColor")[..], doc.theme_colors);
                        if ok {
                            rgb = apply_word_theme_mod(rgb, word_attr_any(clr_c, "themeTint")[..], word_attr_any(clr_c, "themeShade")[..]);
                        }
                    }
                    if ok { cell.text_set = true; cell.text_rgb = rgb; }
                }
            }
            cell_txt.clear();
            var cps: xml_dom::Span[>..] = [];
            if xml_dom::find_spans_at_depth(cxml, "p", 2, cps) && cps.len > 1 {
                var p_buf: u8[>..] = [];
                for cp_sp in cps {
                    p_buf.clear();
                    let _ = xml_dom::extract_t_text(cxml[cp_sp.start..cp_sp.end], p_buf);
                    if p_buf.len > 0 {
                        if cell_txt.len > 0 { cell_txt.push(' '); }
                        cell_txt.append(p_buf[..]);
                    }
                }
            } else {
                let _ = xml_dom::extract_t_text(cxml, cell_txt);
            }
            cell.text_off = doc.text_pool.len;
            cell.text_len = cell_txt.len;
            doc.text_pool.append(cell_txt[..]);
            doc.table_cells.push(cell);
            col += cell.col_span;
        }
        if col > max_cols { max_cols = col; }
    }
    meta.rows = rows.len;
    meta.cols = max_cols;
    doc.tables.push(meta);
    let h = if meta.row_height_sum > 0 && rows.len <= 32 { max(36, meta.row_height_sum + 6) } else { max(36, rows.len * 32 + 6) };
    doc.blocks.push(DocBlock {
        kind: BLK_TABLE, heading_level: -1, height_px: h, space_before_px: 6, space_after_px: 10,
        keep_together: rows.len <= 12, table_id: tid,
        repeat_header_height: if meta.repeat_header { 32 } else { 0 }, ..
    });
    return doc.blocks.len - 1;
}

fn try_import_para_image(book: const opc::Book&, para_xml: const u8[:], doc: WriterDocument&, align: i64) -> i64 {
    if find(para_xml, "blip") < 0 { return -1; }
    var p = xml::parser_new(para_xml);
    var w_px: i64 = 300;
    var h_px: i64 = 160;
    var rid: u8[>..] = [];
    loop {
        let t = xml::next_token(p);
        if t.kind == xml::TOK_ERR || t.kind == xml::TOK_EOF { break; }
        if t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE { continue; }
        let tag = xml_dom::local_name(para_xml[t.name_start..t.name_start + t.name_len]);
        let attrs = para_xml[t.data_start..t.data_start + t.data_len];
        if tag == "extent" {
            let cx, okx = parse_int(trim(xml_dom::get_attr(attrs, "cx")[..]));
            let cy, oky = parse_int(trim(xml_dom::get_attr(attrs, "cy")[..]));
            if okx && cx > 0 { w_px = clamp(cx / 9525, 24, 580); }
            if oky && cy > 0 { h_px = clamp(cy / 9525, 24, 580); }
        } else if tag == "blip" && rid.len == 0 {
            var pos = 0;
            var k: u8[>..] = [];
            var v: u8[>..] = [];
            while xml::next_attr(attrs, pos, k, v) {
                if xml_dom::local_name(k[..]) == "embed" { rid.append(v[..]); break; }
            }
        }
    }
    if rid.len == 0 { return -1; }
    let part = resolve_word_rel(book, rid[..]);
    if part.len == 0 { return -1; }
    let raw = opc::read(book, part[..]);
    if raw.len < 24 { return -1; }
    let img_id = doc.images.len;
    let off = doc.media_pool.len;
    doc.media_pool.append(raw);
    let is_float = find(para_xml, "anchor") >= 0;
    var wside = 0;
    var eff_align = align;
    if is_float {
        if find(para_xml, ">right<") >= 0 { wside = 2; eff_align = 2; }
        else if find(para_xml, ">left<") >= 0 { wside = 1; eff_align = 0; }
    }
    doc.images.push(DocImage { width_px: w_px, height_px: h_px, raw_off: off, raw_len: raw.len, floating: is_float, wrap_side: wside });
    doc.blocks.push(DocBlock {
        kind: BLK_IMAGE, heading_level: -1, height_px: h_px, space_before_px: 8, space_after_px: 10,
        align: eff_align, keep_together: true, image_id: img_id, ..
    });
    return doc.blocks.len - 1;
}

fn try_import_para_math(para_xml: const u8[:], doc: WriterDocument&) -> i64 {
    if find(para_xml, "oMath") < 0 { return -1; }
    var expr: u8[>..] = [];
    var fsp: xml_dom::Span[>..] = [];
    var nsp: xml_dom::Span[>..] = [];
    var dsp: xml_dom::Span[>..] = [];
    var tmp1: u8[>..] = [];
    var tmp2: u8[>..] = [];
    // Search for <m:f><m:num>...</m:num><m:den>...</m:den></m:f> or <m:rad><m:e>...</m:e></m:rad>
    var found_struct = false;
    var depth_f = 2;
    while depth_f <= 5 && !found_struct {
        if xml_dom::find_spans_at_depth(para_xml, "f", depth_f, fsp) && fsp.len > 0 {
            let fxml = para_xml[fsp[0].start..fsp[0].end];
            if xml_dom::find_spans_at_depth(fxml, "num", 2, nsp) && nsp.len > 0 &&
               xml_dom::find_spans_at_depth(fxml, "den", 2, dsp) && dsp.len > 0 {
                let _ = xml_dom::extract_t_text(fxml[nsp[0].start..nsp[0].end], tmp1);
                let _ = xml_dom::extract_t_text(fxml[dsp[0].start..dsp[0].end], tmp2);
                if tmp1.len > 0 && tmp2.len > 0 {
                    expr.append(tmp1[..]);
                    expr.append(" / ");
                    expr.append(tmp2[..]);
                    found_struct = true;
                }
            }
        }
        if !found_struct && xml_dom::find_spans_at_depth(para_xml, "rad", depth_f, fsp) && fsp.len > 0 {
            let rxml = para_xml[fsp[0].start..fsp[0].end];
            if xml_dom::find_spans_at_depth(rxml, "e", 2, nsp) && nsp.len > 0 {
                let _ = xml_dom::extract_t_text(rxml[nsp[0].start..nsp[0].end], tmp1);
                if tmp1.len > 0 {
                    expr.append("sqrt(");
                    expr.append(tmp1[..]);
                    expr.push(')');
                    found_struct = true;
                }
            }
        }
        depth_f++;
    }
    if !found_struct {
        let _ = xml_dom::extract_t_text(para_xml, expr);
    }
    if expr.len == 0 { return -1; }
    let off = doc.text_pool.len;
    let mlen = min(expr.len, 256);
    doc.text_pool.append(expr[..mlen]);
    doc.blocks.push(DocBlock {
        kind: BLK_MATH, heading_level: -1, height_px: 44, space_before_px: 6, space_after_px: 8,
        align: 1, keep_together: true, text_off: off, text_len: mlen, ..
    });
    return doc.blocks.len - 1;
}

fn import_footnotes(book: const opc::Book&, doc: WriterDocument&) {
    if opc::index(book, "word/footnotes.xml") < 0 { return; }
    let fxml = opc::read(book, "word/footnotes.xml");
    if fxml.len == 0 { return; }
    var fspans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(fxml, "footnote", 2, fspans) { return; }
    var ftxt: u8[>..] = [];
    for fsp in fspans {
        let fn_el = fxml[fsp.start..fsp.end];
        let fid_s = word_attr_any(fn_el, "id");
        let fid, ok = parse_int(trim(fid_s[..]));
        if !ok || fid <= 0 { continue; }
        ftxt.clear();
        if xml_dom::extract_t_text(fn_el, ftxt) && ftxt.len > 0 {
            var ni = NoteItem { id: fid, is_endnote: false, anchor_block: 0, .. };
            ni.text.append(ftxt[..min(ftxt.len, 256)]);
            doc.notes.push(ni);
        }
    }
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

fn try_import_para_textbox(para_xml: const u8[:], doc: WriterDocument&) -> i64 {
    let idx = find(para_xml, "txbxContent");
    if idx < 0 { return -1; }
    let gt = find(para_xml[idx..], ">");
    if gt < 0 { return -1; }
    let end_rel = find(para_xml[idx + gt + 1..], "txbxContent>");
    var end_pos = para_xml.len;
    if end_rel > 0 {
        end_pos = idx + gt + 1 + end_rel;
        while end_pos > idx + gt + 1 && para_xml[end_pos - 1] != '<' { end_pos--; }
        if end_pos > idx + gt + 1 && para_xml[end_pos - 1] == '<' { end_pos--; }
    }
    let inner = para_xml[idx + gt + 1..end_pos];
    var txt: u8[>..] = [];
    if !xml_dom::extract_t_text(inner, txt) || txt.len == 0 { return -1; }
    let off = doc.text_pool.len;
    doc.text_pool.append(txt[..]);
    doc.blocks.push(DocBlock {
        kind: BLK_PARA, height_px: 28, space_before_px: 6, space_after_px: 8,
        text_off: off, text_len: txt.len,
        shading_set: true, shading_rgb: 0xF8FAFC,
        border_top_set: true, border_top_rgb: 0xCBD5E1,
        border_bottom_set: true, border_bottom_rgb: 0xCBD5E1,
        border_left_set: true, border_left_rgb: 0x2E74B5,
        border_right_set: true, border_right_rgb: 0xCBD5E1, ..
    });
    return doc.blocks.len - 1;
}
