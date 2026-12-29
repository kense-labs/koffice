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
    return Box { x: number(t,off,"x"), y: number(t,off,"y"),
        w: abs(number(t,ext,"cx")), h: abs(number(t,ext,"cy")),
        rotation: (number(t,xf,"rot") / 60000.0) as i64, known: true };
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

fn run_style(t: Tree, props: i64, base: pptx::SlideTextRun, end: i64) -> pptx::SlideTextRun {
    var style = base;
    style.end = end;
    if props < 0 { return style; }
    let size = number(t,props,"sz");
    // DrawingML stores hundredths of a point. The stage uses 96 dpi.
    if size > 0.0 { style.font_px = size / 75.0; }
    let bold = attr(t,props,"b");
    let italic = attr(t,props,"i");
    style.bold = bold[..] == "1" || bold[..] == "true";
    style.italic = italic[..] == "1" || italic[..] == "true";
    let color = attr(t,child(t,child(t,props,"solidFill"),"srgbClr"),"val");
    let r,g,b,solid = ooxml_issues::parse_rgb_hex(color[..]);
    style.rgb = if solid { ((r << 16) | (g << 8) | b) as u32 } else { 0x172033 };
    return style;
}

fn shape_text(t: Tree, body: i64, text: u8[>..]&, runs: pptx::SlideTextRun[>..]&) -> bool {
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
            let bullet = child(t,props,"buChar");
            if bullet >= 0 {
                let b = attr(t,bullet,"char");
                text.append(if b.len > 0 { b[..] } else { "•" });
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
                        let style = run_style(t,if rp >= 0 { rp } else { defaults },base,text.len);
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
    let color = attr(t, child(t,child(t,props,"solidFill"),"srgbClr"), "val");
    let r,g,blue,solid = ooxml_issues::parse_rgb_hex(color[..]);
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
        if !shape_text(t,child(t,i,"txBody"),text,runs) { return false; }
        let geom = attr(t,child(t,props,"prstGeom"),"prst");
        let tx = attr(t,child(t,i,"cNvSpPr",true),"txBox");
        let ph_type = attr(t,ph,"type");
        let is_text = ph >= 0 && ph_type[..] != "pic" && ph_type[..] != "chart" &&
            ph_type[..] != "tbl" && ph_type[..] != "media" && ph_type[..] != "obj";
        if geom[..] == "line" { kind = pptx::ELEM_LINE; }
        else if is_text || tx[..] == "1" || tx[..] == "true" || (text.len > 0 && !solid) { kind = pptx::ELEM_TEXT; }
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
    if solid { deck.elements[at].fill_rgb = ((r << 16) | (g << 8) | blue) as u32; }
    else if kind == pptx::ELEM_SHAPE { deck.elements[at].fill_rgb = 0xDCE6FB; }
    let prst_node = child(t, i, "prstGeom", true);
    if prst_node >= 0 {
        let prst = attr_local_node(t, prst_node, "prst");
        if prst[..] == "roundRect" { deck.elements[at].shape_geom = 1; }
        else if prst[..] == "ellipse" { deck.elements[at].shape_geom = 2; }
        else if prst[..] == "rightArrow" || prst[..] == "arrow" { deck.elements[at].shape_geom = 3; }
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
    } else if kind != pptx::ELEM_TABLE {
        let tx_body = child(t, i, "txBody");
        let ppr = child(t, tx_body, "pPr", true);
        let algn = attr(t, ppr, "algn");
        if algn[..] == "ctr" { deck.elements[at].align = 1; }
        else if algn[..] == "r" { deck.elements[at].align = 2; }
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

fn read_bg_rgb(t: Tree, csld: i64) -> u32, bool {
    let bg = child(t, csld, "bg");
    if bg < 0 { return 0xFFFFFF, false; }
    let pr = child(t, bg, "bgPr");
    if pr < 0 { return 0xFFFFFF, false; }
    let solid = child(t, pr, "solidFill");
    if solid >= 0 {
        let color = attr(t, child(t, solid, "srgbClr"), "val");
        let r, g, b, ok = ooxml_issues::parse_rgb_hex(color[..]);
        if ok { return ((r << 16) | (g << 8) | b) as u32, true; }
    }
    let grad = child(t, pr, "gradFill");
    if grad >= 0 {
        let srgb = child(t, grad, "srgbClr", true);
        if srgb >= 0 {
            let color = attr(t, srgb, "val");
            let r, g, b, ok = ooxml_issues::parse_rgb_hex(color[..]);
            if ok { return ((r << 16) | (g << 8) | b) as u32, true; }
        }
    }
    return 0xFFFFFF, false;
}

fn read_part_bg(book: const opc::Book&, part: const u8[:]) -> u32, bool {
    if part.len == 0 || opc::index(book, part) < 0 { return 0xFFFFFF, false; }
    let src = opc::read(book, part);
    var nodes: Node[>..] = [];
    if !index_xml(src, nodes) { return 0xFFFFFF, false; }
    let t = Tree { src: src, nodes: nodes[..] };
    return read_bg_rgb(t, child(t, 0, "cSld"));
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
        var bg_rgb, has_bg = read_bg_rgb(t, csld);
        if !has_bg { bg_rgb, has_bg = read_part_bg(book, layout[..]); }
        if !has_bg { bg_rgb, has_bg = read_part_bg(book, master[..]); }
        if has_bg {
            deck.slides[slide].bg_override = true;
            deck.slides[slide].bg_rgb = bg_rgb;
        }
        if !project(book,part,t,root,Mapping { .. },places[..],deck,slide) { return false; }
    }
    deck.dirty = false;
    return true;
}
