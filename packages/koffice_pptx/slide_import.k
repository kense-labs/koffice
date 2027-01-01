// PresentationML projection. Keep the editor's coordinates in 96 dpi pixels,
// matching slide_save::text_shape; the renderer scales relative to the stage.
namespace slide_import;
import std;
import encoding.xml;
import text.unicode;
import koffice_docx;
import koffice_opc;
import .deck;
import koffice_xml;
import koffice_grapheme;

const EMU: f64 = 9525.0;

struct Node {
    token: xml::Token,
    start: i64,
    end: i64,
    next: i64,
}

struct Tree {
    src: const u8[:],
    nodes: const Node[:],
}

// Store subtree end indices so direct-child traversal skips nested elements
// (for example a group transform or an extension containing a second shape).
fn index_xml(src: const u8[:], nodes: Node[>..]&) -> bool {
    var p = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    var stack: i64[..128] = [];
    loop {
        let start = p.pos;
        let t = xml::next_token(p);
        if !xml_dom::step_nest(nest, src, t) { return false; }
        if t.kind == xml::TOK_EOF { return nodes.len > 0; }
        if t.kind == xml::TOK_END_ELEM {
            let i = stack[stack.len-1];
            nodes[i].end = p.pos;
            nodes[i].next = nodes.len;
            stack.pop();
        } else if t.kind == xml::TOK_START_ELEM || t.kind == xml::TOK_SELF_CLOSE {
            if t.kind == xml::TOK_START_ELEM { stack.push(nodes.len); }
            let next = nodes.len + 1;
            nodes.push(Node { token: t, start: start, end: p.pos, next: next });
        }
    }
}

fn name(t: Tree, i: i64) -> const u8[:] {
    if i < 0 { return ""; }
    let tok = t.nodes[i].token;
    return xml_dom::local_name(t.src[tok.name_start..tok.name_start + tok.name_len]);
}

fn attr(t: Tree, i: i64, key: const u8[:]) -> u8[>..] {
    if i < 0 { return []; }
    let tok = t.nodes[i].token;
    return xml_dom::get_attr(t.src[tok.data_start..tok.data_start + tok.data_len], key);
}

fn number(t: Tree, i: i64, key: const u8[:], fallback: f64 = 0.0) -> f64 {
    let raw = attr(t, i, key);
    let value, ok = parse_int(raw[..]);
    if !ok || value < -27273042329600 || value > 27273042329600 { return fallback; }
    return value as f64;
}

fn child(t: Tree, parent: i64, key: const u8[:], deep: bool = false) -> i64 {
    if parent < 0 { return -1; }
    var i = parent + 1;
    while i < t.nodes[parent].next {
        if name(t,i) == key { return i; }
        i = if deep { i + 1 } else { t.nodes[i].next };
    }
    return -1;
}

struct Box {
    x: f64 = 0.0, y: f64 = 0.0, w: f64 = 0.0, h: f64 = 0.0,
    rotation: i64 = 0,
    flip_h: bool = false,
    flip_v: bool = false,
    known: bool = false,
}

struct Placeholder {
    idx: u8[..32] = "",
    kind: u8[..32] = "body",
    box: Box = Box { .. },
}

struct Mapping {
    x: f64 = 0.0, y: f64 = 0.0, sx: f64 = 1.0, sy: f64 = 1.0,
    group: i64 = 0,
    rotation: i64 = 0,
}

fn box(t: Tree, node: i64) -> Box {
    let host = if name(t,node) == "graphicFrame" { node } else { child(t,node,"spPr") };
    let xf = child(t,host,"xfrm");
    let off = child(t,xf,"off");
    let ext = child(t,xf,"ext");
    if off < 0 || ext < 0 { return Box { .. }; }
    let fh = attr(t, xf, "flipH");
    let fv = attr(t, xf, "flipV");
    return Box { x: number(t,off,"x"), y: number(t,off,"y"),
        w: abs(number(t,ext,"cx")), h: abs(number(t,ext,"cy")),
        rotation: (number(t,xf,"rot") / 60000.0) as i64,
        flip_h: fh[..] == "1" || fh[..] == "true",
        flip_v: fv[..] == "1" || fv[..] == "true", known: true };
}

fn placeholder(t: Tree, i: i64) -> Placeholder {
    let idx = attr(t,i,"idx");
    let kind = attr(t,i,"type");
    var ph = Placeholder { .. };
    ph.idx.append(unicode::truncate_utf8(idx[..],32));
    if kind.len > 0 {
        ph.kind.clear();
        ph.kind.append(unicode::truncate_utf8(kind[..],32));
    }
    return ph;
}

// Follow only package-internal links from slide to layout to master.
// Relative ".." segments never reach the filesystem.
fn related(book: const opc::Book&, part: const u8[:], suffix: const u8[:]) -> u8[>..] {
    let slash = rfind(part,"/");
    if slash < 0 { return []; }
    let key = str(part[..slash+1], "_rels/", part[slash+1..], ".rels");
    let rels = opc::read(book,key[..]);
    var p = xml::parser_new(rels);
    loop {
        let tok = xml::next_token(p);
        if tok.kind == xml::TOK_ERR || tok.kind == xml::TOK_EOF { return []; }
        if tok.kind != xml::TOK_START_ELEM && tok.kind != xml::TOK_SELF_CLOSE { continue; }
        if xml_dom::local_name(rels[tok.name_start..tok.name_start+tok.name_len]) != "Relationship" { continue; }
        let attrs = rels[tok.data_start..tok.data_start+tok.data_len];
        if !ends_with(xml_dom::get_attr(attrs,"Type")[..],suffix) ||
            xml_dom::get_attr(attrs,"TargetMode")[..] == "External" { continue; }
        let target = xml_dom::get_attr(attrs,"Target");
        if target.len == 0 || contains(target[..],':') || contains(target[..],'\\') { return []; }
        if target[0] == '/' { return str(target[1..]); }
        var end = slash + 1;
        var at = 0;
        while starts_with(target[at..],"../") {
            if end == 0 { return []; }
            end = rfind(part[..end-1],"/") + 1;
            at += 3;
        }
        if starts_with(target[at..],"./") { at += 2; }
        return str(part[..end],target[at..]);
    }
}

fn related_by_id(book: const opc::Book&, part: const u8[:], rid: const u8[:]) -> u8[>..] {
    if rid.len == 0 { return []; }
    let slash = rfind(part, "/");
    if slash < 0 { return []; }
    let key = str(part[..slash + 1], "_rels/", part[slash + 1..], ".rels");
    let rels = opc::read(book, key[..]);
    var p = xml::parser_new(rels);
    loop {
        let tok = xml::next_token(p);
        if tok.kind == xml::TOK_ERR || tok.kind == xml::TOK_EOF { return []; }
        if tok.kind != xml::TOK_START_ELEM && tok.kind != xml::TOK_SELF_CLOSE { continue; }
        if xml_dom::local_name(rels[tok.name_start..tok.name_start + tok.name_len]) != "Relationship" { continue; }
        let attrs = rels[tok.data_start..tok.data_start + tok.data_len];
        if xml_dom::get_attr(attrs, "Id")[..] != rid || xml_dom::get_attr(attrs, "TargetMode")[..] == "External" { continue; }
        let target = xml_dom::get_attr(attrs, "Target");
        if target.len == 0 || contains(target[..], ':') || contains(target[..], '\\') { return []; }
        if target[0] == '/' { return str(target[1..]); }
        var end = slash + 1;
        var at = 0;
        while starts_with(target[at..], "../") {
            if end == 0 { return []; }
            end = rfind(part[..end - 1], "/") + 1;
            at += 3;
        }
        if starts_with(target[at..], "./") { at += 2; }
        return str(part[..end], target[at..]);
    }
}

fn attr_local_node(t: Tree, i: i64, local: const u8[:]) -> u8[>..] {
    if i < 0 { return []; }
    let tok = t.nodes[i].token;
    let attrs = t.src[tok.data_start..tok.data_start + tok.data_len];
    var pos = 0;
    var k: u8[>..] = [];
    var v: u8[>..] = [];
    while xml::next_attr(attrs, pos, k, v) {
        if xml_dom::local_name(k[..]) == local { return v; }
    }
    return [];
}

fn collect_places(book: const opc::Book&, part: const u8[:], places: Placeholder[>..]&) -> bool {
    if part.len == 0 || opc::index(book,part) < 0 { return true; }
    let src = opc::read(book,part);
    var nodes: Node[>..] = [];
    if !index_xml(src,nodes) { return false; }
    let t = Tree { src: src, nodes: nodes[..] };
    for _, i in nodes {
        if name(t,i) != "sp" { continue; }
        let ph = child(t,i,"ph",true);
        if ph < 0 { continue; }
        var entry = placeholder(t,ph);
        entry.box = box(t,i);
        if entry.box.known { places.push(entry); }
    }
    return true;
}

fn inherited(places: const Placeholder[:], ph: Placeholder) -> Box {
    var by_type = Box { .. };
    for n in places.len {
        let p = places[places.len - n - 1];
        if ph.idx.len > 0 && p.idx[..] == ph.idx[..] { return p.box; }
        if p.kind[..] == ph.kind[..] && !by_type.known { by_type = p.box; }
    }
    return by_type;
}

fn resolve_scheme_rgb(t: Tree, sf_node: i64, clr_scheme: const u32[6]) -> u32, bool {
    if sf_node < 0 { return 0, false; }
    let sc_node = child(t, sf_node, "schemeClr");
    if sc_node < 0 { return 0, false; }
    let sc_val = attr(t, sc_node, "val");
    var base_rgb: u32 = 0xDCE6FB;
    if sc_val[..] == "accent1" { base_rgb = clr_scheme[0]; }
    else if sc_val[..] == "accent2" { base_rgb = clr_scheme[1]; }
    else if sc_val[..] == "accent3" { base_rgb = clr_scheme[2]; }
    else if sc_val[..] == "accent4" { base_rgb = clr_scheme[3]; }
    else if sc_val[..] == "accent5" { base_rgb = clr_scheme[4]; }
    else if sc_val[..] == "accent6" { base_rgb = clr_scheme[5]; }
    else if sc_val[..] == "dk1" || sc_val[..] == "tx1" { base_rgb = 0x1E293B; }
    else if sc_val[..] == "dk2" || sc_val[..] == "tx2" { base_rgb = 0x44546A; }
    else if sc_val[..] == "lt1" || sc_val[..] == "bg1" { base_rgb = 0xFFFFFF; }
    else if sc_val[..] == "lt2" || sc_val[..] == "bg2" { base_rgb = 0xE7E6E6; }
    else { return 0, false; }
    var cr = ((base_rgb >> 16) & 0xFF) as i64;
    var cg = ((base_rgb >> 8) & 0xFF) as i64;
    var cb = (base_rgb & 0xFF) as i64;
    let tint_n = child(t, sc_node, "tint");
    if tint_n >= 0 {
        let tv = clamp((number(t, tint_n, "val", 100000.0) / 1000.0) as i64, 0, 100);
        cr = cr + ((255 - cr) * (100 - tv) + 50) / 100;
        cg = cg + ((255 - cg) * (100 - tv) + 50) / 100;
        cb = cb + ((255 - cb) * (100 - tv) + 50) / 100;
    }
    let shade_n = child(t, sc_node, "shade");
    if shade_n >= 0 {
        let sv = clamp((number(t, shade_n, "val", 100000.0) / 1000.0) as i64, 0, 100);
        cr = (cr * sv + 50) / 100;
        cg = (cg * sv + 50) / 100;
        cb = (cb * sv + 50) / 100;
    }
    let lm_n = child(t, sc_node, "lumMod");
    let lo_n = child(t, sc_node, "lumOff");
    if lm_n >= 0 || lo_n >= 0 {
        let lm = if lm_n >= 0 { clamp((number(t, lm_n, "val", 100000.0) / 1000.0) as i64, 0, 200) } else { 100 };
        let lo = if lo_n >= 0 { clamp((number(t, lo_n, "val", 0.0) / 1000.0) as i64, -100, 100) } else { 0 };
        cr = (cr * lm + 50) / 100 + (255 * lo + 50) / 100;
        cg = (cg * lm + 50) / 100 + (255 * lo + 50) / 100;
        cb = (cb * lm + 50) / 100 + (255 * lo + 50) / 100;
    }
    return ((clamp(cr, 0, 255) << 16) | (clamp(cg, 0, 255) << 8) | clamp(cb, 0, 255)) as u32, true;
}

fn run_style(t: Tree, props: i64, base: pptx::SlideTextRun, end: i64, clr_scheme: const u32[6]) -> pptx::SlideTextRun {
    var style = base;
    style.end = end;
    if props < 0 { return style; }
    let size = number(t,props,"sz");
    // DrawingML stores hundredths of a point. The stage uses 96 dpi.
    if size > 0.0 { style.font_px = size / 75.0; }
    let bold = attr(t,props,"b");
    let italic = attr(t,props,"i");
    let u_attr = attr(t,props,"u");
    let st_attr = attr(t,props,"strike");
    style.bold = bold[..] == "1" || bold[..] == "true";
    style.italic = italic[..] == "1" || italic[..] == "true";
    style.underline = u_attr.len > 0 && u_attr[..] != "none";
    style.strike = st_attr.len > 0 && st_attr[..] != "noStrike";
    let bl = number(t, props, "baseline", 0.0);
    if bl > 0.0 { style.baseline = 1; }
    else if bl < 0.0 { style.baseline = -1; }
    let sf = child(t,props,"solidFill");
    let color = attr(t,child(t,sf,"srgbClr"),"val");
    let r,g,b,solid = ooxml_issues::parse_rgb_hex(color[..]);
    if solid { style.rgb = ((r << 16) | (g << 8) | b) as u32; }
    else {
        let sc_rgb, sc_ok = resolve_scheme_rgb(t, sf, clr_scheme);
        style.rgb = if sc_ok { sc_rgb } else { 0x172033 };
    }
    return style;
}

fn shape_text(t: Tree, body: i64, text: u8[>..]&, runs: pptx::SlideTextRun[>..]&,
              clr_scheme: const u32[6] = [0x2563EB, 0xEA580C, 0x64748B, 0xEAB308, 0x0EA5E9, 0x16A34A]) -> bool {
    if body < 0 { return true; }
    var count = 0;
    var i = body + 1;
    var line: u8[>..] = [];
    var base = pptx::SlideTextRun { .. };
    while i < t.nodes[body].next && text.len <= 256 {
        let node = t.nodes[i];
        if name(t,i) == "p" {
            if count > 0 { text.push('\n'); }
            count++;
            let props = child(t,i,"pPr");
            let lvl = clamp(number(t, props, "lvl", 0.0) as i64, 0, 4);
            for _ in lvl * 2 { text.push(' '); }
            let bullet = child(t,props,"buChar");
            if bullet >= 0 {
                let b = attr(t,bullet,"char");
                if b.len > 0 { text.append(b[..]); }
                else if lvl == 1 || lvl == 3 { text.append("◦"); }
                else if lvl >= 2 { text.append("▪"); }
                else { text.append("•"); }
                text.push(' ');
            } else if child(t,props,"buAutoNum") >= 0 { format(text,count,". "); }
            let defaults = child(t,props,"defRPr");
            var j = i + 1;
            while j < node.next && text.len <= 256 {
                let tag = name(t,j);
                if tag == "br" || tag == "cr" { text.push('\n'); }
                else if tag == "tab" { text.push('\t'); }
                else if tag == "r" || tag == "fld" || tag == "t" {
                    let part = t.nodes[j];
                    if !xml_dom::extract_t_text(t.src[part.start..part.end],line) { return false; }
                    if line.len > 0 {
                        text.append(line[..]);
                        let rp = child(t,j,"rPr");
                        let style = run_style(t,if rp >= 0 { rp } else { defaults },base,text.len,clr_scheme);
                        if runs.len == 0 { base = style; }
                        runs.push(style);
                    }
                }
                j = t.nodes[j].next;
            }
        }
        i = node.next;
    }
    return true;
}

fn table_text(t: Tree, table: i64, text: u8[>..]&) -> bool {
    var ignored: pptx::SlideTextRun[>..] = [];
    var row = table+1;
    var rows = 0;
    while row < t.nodes[table].next {
        if name(t,row) == "tr" {
            if rows > 0 { text.push('\n'); }
            rows++;
            var cell = row+1;
            var cols = 0;
            while cell < t.nodes[row].next {
                if name(t,cell) == "tc" {
                    if cols > 0 { text.push('\t'); }
                    cols++;
                    if !shape_text(t,child(t,cell,"txBody"),text,ignored) { return false; }
                }
                cell = t.nodes[cell].next;
            }
        }
        row = t.nodes[row].next;
    }
    return true;
}

fn element(book: const opc::Book&, part: const u8[:], t: Tree, i: i64, map: Mapping, places: const Placeholder[:],
    deck: pptx::PresentationDeck&, slide: i64) -> bool {
    let tag = name(t,i);
    let ph = child(t,i,"ph",true);
    var b = box(t,i);
    if !b.known && ph >= 0 { b = inherited(places,placeholder(t,ph)); }
    if !b.known {
        b = Box { x: deck.stage_w*EMU*0.1, y: deck.stage_h*EMU*0.1,
            w: deck.stage_w*EMU*0.4, h: deck.stage_h*EMU*0.15, .. };
    }
    let x = (map.x + b.x * map.sx) / EMU;
    let y = (map.y + b.y * map.sy) / EMU;
    let w = max(deck.stage_w*0.005, b.w * map.sx / EMU);
    let h = max(deck.stage_h*0.005, b.h * map.sy / EMU);
    if !(abs(x) <= 2147483647.0 && abs(y) <= 2147483647.0 && w <= 2147483647.0 && h <= 2147483647.0) { return false; }
    let props = child(t,i,"spPr");
    let sf_fill = child(t,props,"solidFill");
    let color = attr(t, child(t,sf_fill,"srgbClr"), "val");
    let r,g,blue,solid = ooxml_issues::parse_rgb_hex(color[..]);
    let has_scheme_fill = !solid && child(t,sf_fill,"schemeClr") >= 0;
    var kind = pptx::ELEM_SHAPE;
    var text: u8[>..] = [];
    var runs: pptx::SlideTextRun[>..] = [];
    if tag == "pic" { kind = pptx::ELEM_IMAGE; }
    else if tag == "cxnSp" { kind = pptx::ELEM_LINE; }
    else if tag == "graphicFrame" {
        let table = child(t,i,"tbl",true);
        if table >= 0 {
            kind = pptx::ELEM_TABLE;
            if !table_text(t,table,text) { return false; }
        } else if child(t,i,"chart",true) >= 0 { kind = pptx::ELEM_CHART; }
    } else {
        if !shape_text(t,child(t,i,"txBody"),text,runs,deck.master.clr_scheme) { return false; }
        let geom = attr(t,child(t,props,"prstGeom"),"prst");
        let tx = attr(t,child(t,i,"cNvSpPr",true),"txBox");
        let ph_type = attr(t,ph,"type");
        let is_text = ph >= 0 && ph_type[..] != "pic" && ph_type[..] != "chart" &&
            ph_type[..] != "tbl" && ph_type[..] != "media" && ph_type[..] != "obj";
        if geom[..] == "line" { kind = pptx::ELEM_LINE; }
        else if is_text || tx[..] == "1" || tx[..] == "true" || (text.len > 0 && !solid && !has_scheme_fill) { kind = pptx::ELEM_TEXT; }
    }
    var length = text.len;
    if length > 256 {
        // One more scalar determines whether the 256-byte boundary splits a cluster.
        var ends: i64[>..] = [];
        grapheme::offsets(unicode::truncate_utf8(text[..],260),ends);
        length = 0;
        for end in ends {
            if end > 256 { break; }
            length = end;
        }
    }
    if pptx::add_element(deck,slide,kind,x,y,w,h,text[..length]) < 0 { return false; }
    let at = deck.elements.len - 1;
    deck.elements[at].run_start = deck.text_runs.len;
    for run in runs {
        var visible = run;
        visible.end = min(run.end,length);
        deck.text_runs.push(visible);
        if run.end >= length { break; }
    }
    deck.elements[at].run_end = deck.text_runs.len;
    deck.elements[at].group_id = map.group;
    deck.elements[at].rotation_deg = pptx::normalize_deg(b.rotation + map.rotation);
    deck.elements[at].flip_h = b.flip_h;
    deck.elements[at].flip_v = b.flip_v;
    if solid { deck.elements[at].fill_rgb = ((r << 16) | (g << 8) | blue) as u32; }
    else if kind == pptx::ELEM_SHAPE {
        if child(t, props, "noFill") >= 0 {
            deck.elements[at].fill_alpha = 0;
        } else {
            let sf_sc = child(t, child(t, i, "spPr"), "solidFill");
            let sc_rgb, sc_ok = resolve_scheme_rgb(t, sf_sc, deck.master.clr_scheme);
            deck.elements[at].fill_rgb = if sc_ok { sc_rgb } else { 0xDCE6FB };
        }
    }
    let sf_alpha = child(t, props, "solidFill");
    if sf_alpha >= 0 {
        let al_n = child(t, sf_alpha, "alpha", true);
        if al_n >= 0 {
            let av = number(t, al_n, "val", 100000.0);
            deck.elements[at].fill_alpha = clamp((av * 255.0 / 100000.0 + 0.5) as i64, 0, 255);
        }
    }
    let prst_node = child(t, i, "prstGeom", true);
    if prst_node >= 0 {
        let prst = attr_local_node(t, prst_node, "prst");
        if prst[..] == "roundRect" { deck.elements[at].shape_geom = 1; }
        else if prst[..] == "ellipse" { deck.elements[at].shape_geom = 2; }
        else if prst[..] == "rightArrow" || prst[..] == "arrow" { deck.elements[at].shape_geom = 3; }
        else if prst[..] == "diamond" { deck.elements[at].shape_geom = 4; }
        else if prst[..] == "triangle" || prst[..] == "rtTriangle" { deck.elements[at].shape_geom = 5; }
        else if prst[..] == "star5" { deck.elements[at].shape_geom = 6; }
        else if prst[..] == "homePlate" || prst[..] == "pentagon" || prst[..] == "chevron" { deck.elements[at].shape_geom = 7; }
        else if prst[..] == "wedgeRoundRectCallout" || prst[..] == "wedgeRectCallout" || prst[..] == "callout1" || prst[..] == "callout2" { deck.elements[at].shape_geom = 8; }
        else if prst[..] == "leftArrow" { deck.elements[at].shape_geom = 9; }
        else if prst[..] == "upArrow" { deck.elements[at].shape_geom = 10; }
        else if prst[..] == "downArrow" { deck.elements[at].shape_geom = 11; }
        else if prst[..] == "hexagon" { deck.elements[at].shape_geom = 12; }
        else if prst[..] == "parallelogram" || prst[..] == "flowChartInputOutput" { deck.elements[at].shape_geom = 13; }
    }
    if kind == pptx::ELEM_LINE {
        let ln_node = child(t, i, "ln", true);
        if ln_node >= 0 {
            let tail_t = attr(t, child(t, ln_node, "tailEnd"), "type");
            let head_t = attr(t, child(t, ln_node, "headEnd"), "type");
            let has_tail = tail_t.len > 0 && tail_t[..] != "none";
            let has_head = head_t.len > 0 && head_t[..] != "none";
            if has_tail && has_head { deck.elements[at].shape_geom = 2; }
            else if has_tail || has_head { deck.elements[at].shape_geom = 1; }
            else {
                let dash_v = attr(t, child(t, ln_node, "prstDash"), "val");
                if dash_v.len > 0 && dash_v[..] != "solid" { deck.elements[at].shape_geom = 3; }
            }
        }
    } else if !solid && kind == pptx::ELEM_SHAPE {
        let gf = child(t, i, "gradFill", true);
        if gf >= 0 {
            var first_ok = false;
            var c1: u32 = 0xDCE6FB;
            var c2: u32 = 0xDCE6FB;
            for k in (gf + 1)..t.nodes[gf].next {
                if name(t, k) == "srgbClr" {
                    let gv = attr(t, k, "val");
                    let gr, gg, gb, gok = ooxml_issues::parse_rgb_hex(gv[..]);
                    if gok {
                        let packed = ((gr << 16) | (gg << 8) | gb) as u32;
                        if !first_ok { c1 = packed; first_ok = true; }
                        c2 = packed;
                    }
                } else if name(t, k) == "gs" {
                    let srgb, sok = resolve_scheme_rgb(t, k, deck.master.clr_scheme);
                    if sok {
                        if !first_ok { c1 = srgb; first_ok = true; }
                        c2 = srgb;
                    }
                }
            }
            if first_ok {
                deck.elements[at].fill_rgb = c1;
                deck.elements[at].fill_rgb2 = c2;
                deck.elements[at].fill_gradient = (c1 != c2);
                let lin_n = child(t, gf, "lin");
                if lin_n >= 0 {
                    let deg = ((number(t, lin_n, "ang", 5400000.0) / 60000.0) as i64) % 180;
                    let norm_deg = if deg < 0 { deg + 180 } else { deg };
                    if norm_deg < 45 || norm_deg > 135 { deck.elements[at].fill_grad_horiz = true; }
                }
            }
        }
    }
    if kind == pptx::ELEM_SHAPE || kind == pptx::ELEM_LINE {
        let ln_s = child(t, i, "ln", true);
        if ln_s >= 0 && child(t, ln_s, "noFill") < 0 {
            let lw_emu = number(t, ln_s, "w", 0.0);
            if lw_emu > 0.0 {
                deck.elements[at].stroke_w_px = clamp(lw_emu / EMU, 1.0, 12.0);
            }
            if kind == pptx::ELEM_SHAPE {
                let dash_s = attr(t, child(t, ln_s, "prstDash"), "val");
                if dash_s.len > 0 && dash_s[..] != "solid" { deck.elements[at].stroke_dashed = true; }
            }
            let lsf = child(t, ln_s, "solidFill");
            if lsf >= 0 {
                let lc_v = attr(t, child(t, lsf, "srgbClr"), "val");
                let lr, lg, lb, lok = ooxml_issues::parse_rgb_hex(lc_v[..]);
                if lok {
                    deck.elements[at].stroke_set = true;
                    deck.elements[at].stroke_rgb = ((lr << 16) | (lg << 8) | lb) as u32;
                } else {
                    let srgb, sok = resolve_scheme_rgb(t, lsf, deck.master.clr_scheme);
                    if sok {
                        deck.elements[at].stroke_set = true;
                        deck.elements[at].stroke_rgb = srgb;
                    }
                }
            }
        }
        if kind == pptx::ELEM_SHAPE && child(t, i, "outerShdw", true) >= 0 {
            deck.elements[at].has_shadow = true;
        }
    }
    if kind == pptx::ELEM_IMAGE {
        let blip = child(t, i, "blip", true);
        let rid = attr_local_node(t, blip, "embed");
        let media_part = related_by_id(book, part, rid[..]);
        if media_part.len > 0 {
            let raw = opc::read(book, media_part[..]);
            if raw.len >= 24 {
                deck.elements[at].media_off = deck.media_pool.len;
                deck.elements[at].media_len = raw.len;
                deck.media_pool.append(raw);
            }
        }
        let srect = child(t, i, "srcRect", true);
        if srect >= 0 {
            let cl = (number(t, srect, "l", 0.0) / 100.0 + 0.5) as i64;
            let ct = (number(t, srect, "t", 0.0) / 100.0 + 0.5) as i64;
            let cr = (number(t, srect, "r", 0.0) / 100.0 + 0.5) as i64;
            let cb = (number(t, srect, "b", 0.0) / 100.0 + 0.5) as i64;
            if cl > 0 { deck.elements[at].crop_l = clamp(cl, 0, 900); }
            if ct > 0 { deck.elements[at].crop_t = clamp(ct, 0, 900); }
            if cr > 0 { deck.elements[at].crop_r = clamp(cr, 0, 900); }
            if cb > 0 { deck.elements[at].crop_b = clamp(cb, 0, 900); }
        }
    } else if kind == pptx::ELEM_CHART {
        let rid = attr_local_node(t,child(t,i,"chart",true),"id");
        let target = related_by_id(book,part,rid[..]);
        if starts_with(target[..],"ppt/charts/") {
            read_columns(opc::read(book,target[..]),deck,at);
        }
    } else if kind == pptx::ELEM_TABLE {
        let tbl_n = child(t, i, "tbl", true);
        if tbl_n >= 0 {
            let tg = child(t, tbl_n, "tblGrid");
            if tg >= 0 {
                var gc = tg + 1;
                var ci = 0;
                while gc < t.nodes[tg].next && ci < 12 {
                    if name(t, gc) == "gridCol" {
                        let gw = (number(t, gc, "w", 0.0) / EMU) as i64;
                        if gw > 0 {
                            deck.elements[at].tbl_col_weights[ci] = gw;
                            deck.elements[at].tbl_col_sum += gw;
                        }
                        ci++;
                    }
                    gc = t.nodes[gc].next;
                }
            }
            deck.elements[at].tbl_cell_start = deck.table_cells.len;
            var tr = tbl_n + 1;
            var r_idx = 0;
            var max_c = 0;
            var c_txt: u8[>..] = [];
            var c_runs: pptx::SlideTextRun[>..] = [];
            while tr < t.nodes[tbl_n].next {
                if name(t, tr) == "tr" {
                    var tc = tr + 1;
                    var ci = 0;
                    while tc < t.nodes[tr].next {
                        if name(t, tc) == "tc" {
                            var sc = pptx::SlideTableCell { row: r_idx, col: ci, .. };
                            let gs = number(t, tc, "gridSpan", 1.0) as i64;
                            let rs = number(t, tc, "rowSpan", 1.0) as i64;
                            if gs > 1 { sc.col_span = clamp(gs, 1, 12); }
                            if rs > 1 { sc.row_span = clamp(rs, 1, 32); }
                            let hm = attr(t, tc, "hMerge");
                            let vm = attr(t, tc, "vMerge");
                            sc.h_merge = hm[..] == "1" || hm[..] == "true";
                            sc.v_merge = vm[..] == "1" || vm[..] == "true";
                            let tc_pr = child(t, tc, "tcPr");
                            if tc_pr >= 0 {
                                let tsf = child(t, tc_pr, "solidFill");
                                if tsf >= 0 {
                                    let tcv = attr(t, child(t, tsf, "srgbClr"), "val");
                                    let tr_c, tg_c, tb_c, tok_c = ooxml_issues::parse_rgb_hex(tcv[..]);
                                    if tok_c {
                                        sc.fill_set = true;
                                        sc.fill_rgb = ((tr_c << 16) | (tg_c << 8) | tb_c) as u32;
                                    } else {
                                        let srgb, sok = resolve_scheme_rgb(t, tsf, deck.master.clr_scheme);
                                        if sok { sc.fill_set = true; sc.fill_rgb = srgb; }
                                    }
                                }
                            }
                            let ppr_c = child(t, tc, "pPr", true);
                            if ppr_c >= 0 {
                                let al_c = attr(t, ppr_c, "algn");
                                if al_c[..] == "ctr" {
                                    sc.align = 1;
                                    if r_idx < 2 && ci < 12 { deck.elements[at].tbl_col_align[ci] = 1; }
                                } else if al_c[..] == "r" {
                                    sc.align = 2;
                                    if r_idx < 2 && ci < 12 { deck.elements[at].tbl_col_align[ci] = 2; }
                                }
                            }
                            c_txt.clear();
                            c_runs.clear();
                            let _ = shape_text(t, child(t, tc, "txBody"), c_txt, c_runs, deck.master.clr_scheme);
                            sc.text.append(unicode::truncate_utf8(c_txt[..], 96));
                            if c_runs.len > 0 {
                                sc.bold = c_runs[0].bold;
                                if c_runs[0].rgb != 0x172033 {
                                    sc.text_set = true;
                                    sc.text_rgb = c_runs[0].rgb;
                                }
                            }
                            deck.table_cells.push(sc);
                            ci++;
                        }
                        tc = t.nodes[tc].next;
                    }
                    if ci > max_c { max_c = ci; }
                    r_idx++;
                }
                tr = t.nodes[tr].next;
            }
            deck.elements[at].tbl_cell_end = deck.table_cells.len;
            deck.elements[at].tbl_rows = r_idx;
            deck.elements[at].tbl_cols = max_c;
        }
    } else {
        let tx_body = child(t, i, "txBody");
        let body_pr = child(t, tx_body, "bodyPr");
        let v_anc = attr(t, body_pr, "anchor");
        if v_anc[..] == "t" { deck.elements[at].v_align = 0; }
        else if v_anc[..] == "b" { deck.elements[at].v_align = 2; }
        else if v_anc[..] == "ctr" { deck.elements[at].v_align = 1; }
        if body_pr >= 0 {
            if attr(t, body_pr, "lIns").len > 0 { deck.elements[at].pad_l = clamp((number(t, body_pr, "lIns", 0.0) / EMU + 0.5) as i64, 0, 120); }
            if attr(t, body_pr, "rIns").len > 0 { deck.elements[at].pad_r = clamp((number(t, body_pr, "rIns", 0.0) / EMU + 0.5) as i64, 0, 120); }
            if attr(t, body_pr, "tIns").len > 0 { deck.elements[at].pad_t = clamp((number(t, body_pr, "tIns", 0.0) / EMU + 0.5) as i64, 0, 120); }
            if attr(t, body_pr, "bIns").len > 0 { deck.elements[at].pad_b = clamp((number(t, body_pr, "bIns", 0.0) / EMU + 0.5) as i64, 0, 120); }
        }
        let ppr = child(t, tx_body, "pPr", true);
        let algn = attr(t, ppr, "algn");
        if algn[..] == "ctr" { deck.elements[at].align = 1; }
        else if algn[..] == "r" { deck.elements[at].align = 2; }
        if ppr >= 0 {
            let ln_spc = child(t, ppr, "lnSpc");
            if ln_spc >= 0 {
                let spc_pct = child(t, ln_spc, "spcPct");
                if spc_pct >= 0 {
                    let pct_v = (number(t, spc_pct, "val", 120000.0) / 1000.0 + 0.5) as i64;
                    if pct_v >= 80 { deck.elements[at].line_spacing_pct = clamp(pct_v, 90, 250); }
                }
            }
            let spc_aft = child(t, ppr, "spcAft");
            if spc_aft >= 0 {
                let spc_pts = child(t, spc_aft, "spcPts");
                if spc_pts >= 0 {
                    let gap_px = (number(t, spc_pts, "val", 0.0) / 75.0 + 0.5) as i64;
                    if gap_px > 0 { deck.elements[at].para_gap_px = clamp(gap_px, 0, 48); }
                }
            }
        }
    }
    let nv = child(t,i,"cNvPr",true);
    let descr = attr(t,nv,"descr");
    let title = attr(t,nv,"title");
    let alt = if descr.len > 0 { descr[..] } else { title[..] };
    deck.elements[at].alt_text.append(unicode::truncate_utf8(alt,128));
    return true;
}

recursive fn project(book: const opc::Book&, part: const u8[:], t: Tree, root: i64, map: Mapping, places: const Placeholder[:],
    deck: pptx::PresentationDeck&, slide: i64) -> bool {
    var i = root + 1;
    while i < t.nodes[root].next {
        let tag = name(t,i);
        if tag == "grpSp" {
            let xf = child(t,child(t,i,"grpSpPr"),"xfrm");
            let off = child(t,xf,"off");
            let ext = child(t,xf,"ext");
            let ch_off = child(t,xf,"chOff");
            let ch_ext = child(t,xf,"chExt");
            let w = number(t,ext,"cx",deck.stage_w*EMU);
            let h = number(t,ext,"cy",deck.stage_h*EMU);
            let sx = map.sx*w / max(1.0,number(t,ch_ext,"cx",w));
            let sy = map.sy*h / max(1.0,number(t,ch_ext,"cy",h));
            let group = Mapping {
                x: map.x + map.sx * number(t,off,"x") - sx * number(t,ch_off,"x"),
                y: map.y + map.sy * number(t,off,"y") - sy * number(t,ch_off,"y"),
                sx: sx, sy: sy, group: deck.next_group_id,
                rotation: if map.group == 0 { (number(t,xf,"rot") / 60000.0) as i64 } else { map.rotation },
            };
            deck.next_group_id++;
            if !project(book,part,t,i,group,places,deck,slide) { return false; }
        } else if tag == "sp" || tag == "pic" || tag == "cxnSp" || tag == "graphicFrame" {
            if !element(book,part,t,i,map,places,deck,slide) { return false; }
        }
        i = t.nodes[i].next;
    }
    return true;
}

fn read_bg_rgb(t: Tree, csld: i64, clr_scheme: const u32[6]) -> u32, u32, bool, bool {
    let bg = child(t, csld, "bg");
    if bg < 0 { return 0xFFFFFF, 0xFFFFFF, false, false; }
    let pr = child(t, bg, "bgPr");
    if pr < 0 { return 0xFFFFFF, 0xFFFFFF, false, false; }
    let solid = child(t, pr, "solidFill");
    if solid >= 0 {
        let color = attr(t, child(t, solid, "srgbClr"), "val");
        let r, g, b, ok = ooxml_issues::parse_rgb_hex(color[..]);
        if ok {
            let packed = ((r << 16) | (g << 8) | b) as u32;
            return packed, packed, false, true;
        }
        let srgb, sok = resolve_scheme_rgb(t, solid, clr_scheme);
        if sok { return srgb, srgb, false, true; }
    }
    let grad = child(t, pr, "gradFill");
    if grad >= 0 {
        var first_ok = false;
        var c1: u32 = 0xFFFFFF;
        var c2: u32 = 0xFFFFFF;
        for k in (grad + 1)..t.nodes[grad].next {
            if name(t, k) == "srgbClr" {
                let color = attr(t, k, "val");
                let r, g, b, ok = ooxml_issues::parse_rgb_hex(color[..]);
                if ok {
                    let packed = ((r << 16) | (g << 8) | b) as u32;
                    if !first_ok { c1 = packed; first_ok = true; }
                    c2 = packed;
                }
            } else if name(t, k) == "gs" {
                let srgb, sok = resolve_scheme_rgb(t, k, clr_scheme);
                if sok {
                    if !first_ok { c1 = srgb; first_ok = true; }
                    c2 = srgb;
                }
            }
        }
        if first_ok { return c1, c2, c1 != c2, true; }
    }
    return 0xFFFFFF, 0xFFFFFF, false, false;
}

fn read_part_bg(book: const opc::Book&, part: const u8[:], clr_scheme: const u32[6]) -> u32, u32, bool, bool {
    if part.len == 0 || opc::index(book, part) < 0 { return 0xFFFFFF, 0xFFFFFF, false, false; }
    let src = opc::read(book, part);
    var nodes: Node[>..] = [];
    if !index_xml(src, nodes) { return 0xFFFFFF, 0xFFFFFF, false, false; }
    let t = Tree { src: src, nodes: nodes[..] };
    return read_bg_rgb(t, child(t, 0, "cSld"), clr_scheme);
}

fn project_decor(book: const opc::Book&, part: const u8[:], deck: pptx::PresentationDeck&, slide: i64) -> bool {
    if part.len == 0 || opc::index(book, part) < 0 { return true; }
    let src = opc::read(book, part);
    var nodes: Node[>..] = [];
    if !index_xml(src, nodes) { return true; }
    let t = Tree { src: src, nodes: nodes[..] };
    let csld = child(t, 0, "cSld");
    let root = child(t, csld, "spTree");
    if root < 0 { return true; }
    var empty_places: Placeholder[>..] = [];
    var i = root + 1;
    while i < t.nodes[root].next {
        let tag = name(t, i);
        if (tag == "sp" || tag == "pic" || tag == "cxnSp") && child(t, i, "ph", true) < 0 {
            if !element(book, part, t, i, Mapping { .. }, empty_places[..], deck, slide) { return false; }
        }
        i = t.nodes[i].next;
    }
    return true;
}

fn load(book: const opc::Book&, deck: pptx::PresentationDeck&) -> bool {
    pptx::deck_init(deck);
    var slides = ooxml::SheetList { .. };
    if !ooxml::list_slides(book,slides) { return false; }
    let pres = opc::read(book,"ppt/presentation.xml");
    var parts: Node[>..] = [];
    if !index_xml(pres,parts) { return false; }
    let pt = Tree { src: pres, nodes: parts[..] };
    let size = child(pt,0,"sldSz");
    let w = number(pt,size,"cx");
    let h = number(pt,size,"cy");
    deck.stage_w = (if w > 0.0 { w } else { 12192000.0 }) / EMU;
    deck.stage_h = (if h > 0.0 { h } else { 6858000.0 }) / EMU;
    if opc::index(book, "ppt/theme/theme1.xml") >= 0 {
        let th_src = opc::read(book, "ppt/theme/theme1.xml");
        var th_nodes: Node[>..] = [];
        if index_xml(th_src, th_nodes) {
            let tt = Tree { src: th_src, nodes: th_nodes[..] };
            let cs = child(tt, child(tt, 0, "themeElements"), "clrScheme");
            let anames: const u8[:][6] = ["accent1", "accent2", "accent3", "accent4", "accent5", "accent6"];
            if cs >= 0 {
                for ai in 6 {
                    let an = child(tt, cs, anames[ai]);
                    if an >= 0 {
                        let av = attr(tt, child(tt, an, "srgbClr"), "val");
                        let ar, ag, ab, aok = ooxml_issues::parse_rgb_hex(av[..]);
                        if aok { deck.master.clr_scheme[ai] = ((ar << 16) | (ag << 8) | ab) as u32; }
                    }
                }
            }
        }
    }
    for i in slides.items.len {
        let part = ooxml::sheet_part(slides,i);
        let src = opc::read(book,part);
        var nodes: Node[>..] = [];
        if !index_xml(src,nodes) { return false; }
        let t = Tree { src: src, nodes: nodes[..] };
        let csld = child(t,0,"cSld");
        let root = child(t,csld,"spTree");
        if name(t,0) != "sld" || root < 0 { return false; }
        let layout = related(book,part,"/slideLayout");
        let master = related(book,layout[..],"/slideMaster");
        var places: Placeholder[>..] = [];
        if !collect_places(book,master[..],places) || !collect_places(book,layout[..],places) { return false; }
        let slide = pptx::add_slide(deck,pptx::LAYOUT_BLANK);
        let transition = child(t,0,"transition");
        if transition >= 0 {
            let ms = number(t,transition,"advTm",0.0);
            if ms >= 100 && ms <= 86400000 { deck.slides[slide].advance_ms = ms as i64; }
            if child(t,transition,"fade") >= 0 { deck.slides[slide].transition = pptx::TRANS_FADE; }
            else if child(t,transition,"wipe") >= 0 { deck.slides[slide].transition = pptx::TRANS_WIPE; }
            else if child(t,transition,"zoom") >= 0 { deck.slides[slide].transition = pptx::TRANS_ZOOM; }
            let push = child(t,transition,"push");
            if push >= 0 && attr(t,push,"dir")[..] == "l" { deck.slides[slide].transition = pptx::TRANS_PUSH; }
        }
        var bg_rgb, bg_rgb2, bg_grad, has_bg = read_bg_rgb(t, csld, deck.master.clr_scheme);
        if !has_bg { bg_rgb, bg_rgb2, bg_grad, has_bg = read_part_bg(book, layout[..], deck.master.clr_scheme); }
        if !has_bg { bg_rgb, bg_rgb2, bg_grad, has_bg = read_part_bg(book, master[..], deck.master.clr_scheme); }
        if has_bg {
            deck.slides[slide].bg_override = true;
            deck.slides[slide].bg_rgb = bg_rgb;
            deck.slides[slide].bg_gradient = bg_grad;
            deck.slides[slide].bg_rgb2 = bg_rgb2;
        }
        let show_m = attr(t, 0, "showMasterSp");
        if show_m[..] != "0" && show_m[..] != "false" {
            if !project_decor(book, master[..], deck, slide) { return false; }
            if !project_decor(book, layout[..], deck, slide) { return false; }
        }
        if !project(book,part,t,root,Mapping { .. },places[..],deck,slide) { return false; }
    }
    deck.dirty = false;
    return true;
}

// Only replace an unmodified RGB accent. Preserve font schemes and effects.
fn write_accent(book: opc::Book&, part: const u8[:], rgb: const u8[:]) -> bool {
    let src = opc::read(book,part);
    var nodes: Node[>..] = [];
    if !index_xml(src,nodes) || rgb.len != 6 { return false; }
    let tree = Tree { src: src, nodes: nodes[..] };
    if name(tree,0) != "theme" { return false; }
    let scheme = child(tree,child(tree,0,"themeElements"),"clrScheme");
    let accent = child(tree,scheme,"accent1");
    let color = child(tree,accent,"srgbClr");
    if color < 0 || nodes[accent].next != accent+2 { return false; }
    let n = nodes[color];
    let out = str(src[..n.start],"<a:srgbClr xmlns:a=\"",markup::DRAW_NS,"\" val=\"",rgb,"\"/>",src[n.end..]);
    return xml_dom::validate(out[..]) && opc::set_part(book,part,out[..]);
}

// Keep timing/extension trees intact. Refuse to discard embedded transition audio.
fn write_transition(book: opc::Book&, part: const u8[:], effect: const u8[:], ms: i64) -> bool {
    if (effect != "none" && effect != "fade" && effect != "push") ||
        ms < 0 || ms > 86400000 || (ms > 0 && (ms < 100 || effect == "none")) { return false; }
    let src = opc::read(book,part);
    var nodes: Node[>..] = [];
    if !index_xml(src,nodes) { return false; }
    let tree = Tree { src: src, nodes: nodes[..] };
    let common = child(tree,0,"cSld");
    if name(tree,0) != "sld" || common < 0 { return false; }
    let mapping = child(tree,0,"clrMapOvr");
    var start = nodes[if mapping < 0 { common } else { mapping }].end;
    var end = start;
    let old = child(tree,0,"transition");
    if child(tree,0,"AlternateContent") >= 0 { return false; }
    if old >= 0 {
        if nodes[old].next > old+2 || child(tree,old,"sndAc") >= 0 || child(tree,old,"extLst") >= 0 { return false; }
        start = nodes[old].start;
        end = nodes[old].end;
    }
    var out = str(src[..start]);
    if effect != "none" {
        format(out,"<p:transition xmlns:p=\"",markup::PPT_NS,"\" spd=\"med\" advClick=\"1\"");
        if ms > 0 { format(out," advTm=\"",ms,"\""); }
        out.append(if effect == "fade" { "><p:fade/></p:transition>" } else { "><p:push dir=\"l\"/></p:transition>" });
    }
    out.append(src[end..]);
    return xml_dom::validate(out[..]) && opc::set_part(book,part,out[..]);
}

// Chart caches are local snapshots. Never open linked workbooks while rendering.
fn point_value(t: Tree, cache: i64, idx: i64) -> u8[>..] {
    if cache < 0 { return []; }
    var i = cache+1;
    while i < t.nodes[cache].next {
        if name(t,i) == "pt" && number(t,i,"idx",-1) == idx {
            let v = child(t,i,"v");
            if v < 0 { return []; }
            let n = t.nodes[v];
            let raw = t.src[n.start..n.end];
            let a = find(raw,">");
            let b = rfind(raw,"<");
            var text: u8[>..] = [];
            if a < 0 || b <= a || b-a > 512 || !xml::unescape(raw[a+1..b],text) { return []; }
            return text;
        }
        i = t.nodes[i].next;
    }
    return [];
}

fn read_columns(src: const u8[:], deck: pptx::PresentationDeck&, at: i64) {
    var nodes: Node[>..] = [];
    if src.len > 1048576 || !index_xml(src,nodes) { return; }
    let t = Tree { src:src, nodes:nodes[..] };
    let chart = child(t,0,"chart");
    let plot_area = child(t,chart,"plotArea");
    var ck = 0;
    var container = child(t,plot_area,"barChart");
    if container >= 0 {
        if attr(t,child(t,container,"barDir"),"val")[..] != "col" { return; }
    } else if child(t,plot_area,"lineChart") >= 0 { container = child(t,plot_area,"lineChart"); ck = 1; }
    else if child(t,plot_area,"pieChart") >= 0 { container = child(t,plot_area,"pieChart"); ck = 2; }
    else if child(t,plot_area,"areaChart") >= 0 { container = child(t,plot_area,"areaChart"); ck = 3; }
    else if child(t,plot_area,"doughnutChart") >= 0 { container = child(t,plot_area,"doughnutChart"); ck = 6; }
    else if child(t,plot_area,"radarChart") >= 0 { container = child(t,plot_area,"radarChart"); ck = 8; }
    else { return; }
    let series = child(t,container,"ser");
    if series < 0 { return; }
    deck.elements[at].chart_kind = ck;
    let labels = child(t,child(t,series,"cat"),"strCache",true);
    let values = child(t,child(t,series,"val"),"numCache",true);
    let count = number(t,child(t,values,"ptCount"),"val") as i64;
    if count < 1 || count > 64 || labels < 0 { return; }
    var points: pptx::ColumnPoint[>..] = [];
    for j in count {
        let label = point_value(t,labels,j);
        let raw = point_value(t,values,j);
        let v,ok = parse_flt(trim(raw[..]));
        if !ok || !(abs(v) <= 1.0e100) || raw.len > 32 || label.len == 0 { return; }
        var pt = pptx::ColumnPoint { value:v, .. };
        pt.category.append(unicode::truncate_utf8(label[..],48));
        pt.label.append(raw[..]);
        points.push(pt);
    }
    let title = child(t,chart,"title");
    if title >= 0 {
        var caption: u8[>..] = [];
        if xml_dom::extract_t_text(src[nodes[title].start..nodes[title].end],caption) {
            deck.elements[at].text.append(unicode::truncate_utf8(caption[..],256));
        }
    }
    deck.elements[at].chart_start = deck.points.len;
    for pt in points { deck.points.push(pt); }
    deck.elements[at].chart_end = deck.points.len;
}
