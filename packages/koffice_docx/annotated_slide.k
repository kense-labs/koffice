namespace ooxml;
import std;
import koffice_xml;
import koffice_opc;
import koffice_formula;

const HIGHLIGHT_RGB: const u8[:] = "000000 0000FF 00FFFF 000080 008080 808080 008000 800080 800000 808000 00FF00 C0C0C0 FF00FF FF0000 FFFFFF FFFF00";

// Share the Word highlight vocabulary, except none which removes the node.
fn drawing_highlight(value: const u8[:], to_rgb: bool) -> u8[>..] {
    let key = docx_format::normalized_label(value);
    var offset = 0;
    for name in split(docx_format::HIGHLIGHTS,'|') {
        if name == "none" { continue; }
        let rgb = HIGHLIGHT_RGB[offset..offset+6];
        if to_rgb && key[..] == docx_format::normalized_label(name)[..] { return str(rgb); }
        if !to_rgb && sheet_equal(value,rgb) { return str(name); }
        offset += 7;
    }
    return str(if to_rgb { "" } else { value });
}

fn drawing_run_properties(src: const u8[:], props: ViewProperties&) {
    view_copy(props,src,"b","bold");
    view_copy(props,src,"i","italic");
    view_copy(props,src,"lang","language");
    view_copy(props,src,"kumimoji","kumimoji");
    let underline = view_attr(src,"u");
    if underline.len > 0 {
        view_property(props,"underline",if underline[..] == "sng" { "single" } else if underline[..] == "dbl" { "double" } else { underline[..] });
    }
    let cap = view_attr(src,"cap");
    if cap.len > 0 {
        view_property(props,"textCase",if cap[..] == "all" { "all-caps" } else if cap[..] == "small" { "small-caps" } else { "none" });
    }
    let offset,baseline = parse_int(view_attr(src,"baseline")[..]);
    if baseline { view_property(props,"script",if offset < 0 { "subscript" } else if offset > 0 { "superscript" } else { "baseline" }); }
    let size,ok = parse_int(view_attr(src,"sz")[..]);
    if ok && size >= 0 {
        var pts = str(size/100);
        if size%100 != 0 {
            pts.push('.');
            format(pts,size/10%10);
            if size%10 != 0 { format(pts,size%10); }
        }
        pts.append("pt");
        view_property(props,"size",pts[..]);
    }
    view_copy(props,view_first(src,"latin"),"typeface","font");
    view_copy(props,view_first(view_first(src,"solidFill"),"srgbClr"),"val","color");
    let highlight = view_first(src,"highlight");
    if highlight.len > 0 {
        var cursor = view_cursor(highlight);
        let child = view_next(cursor);
        let value = view_attr(child,"val");
        if view_tag(child) == "srgbClr" { view_property(props,"highlight",drawing_highlight(value[..],false)[..]); }
        else { view_property(props,"highlight",value[..]); }
    }
}

fn drawing_body(book: const opc::Book&, report: Inspection&, body: const u8[:], owner: const u8[:],
                path: const u8[:], level: i64, background: const u8[:]) -> bool {
    var paragraphs: xml_dom::Span[>..] = [];
    var items: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(body,"p",2,paragraphs) { return false; }
    for span,i in paragraphs {
        let p = body[span.start..span.end];
        let target = str(path,"/paragraph[",i+1,"]");
        var text: u8[>..] = [];
        if !view_children(p,items) { return false; }
        var props = ViewProperties { .. };
        let style = view_first(p,"pPr");
        view_copy(props,style,"algn","alignment");
        view_copy(props,style,"lvl","level");
        var runs = 0;
        for item in items {
            let child = p[item.start..item.end];
            if view_tag(child) != "r" && view_tag(child) != "fld" { continue; }
            var value: u8[>..] = [];
            if !xml_dom::extract_t_text(child,value) { return false; }
            text.append(value[..]);
            runs++;
        }
        if runs == 0 { drawing_run_properties(view_first(p,"endParaRPr"),props); }
        inspect_entry(book,report,target[..],"Paragraph",level,text[..],props);
        runs = 0;
        for item in items {
            let child = p[item.start..item.end];
            if view_tag(child) != "r" && view_tag(child) != "fld" { continue; }
            runs++;
            var value: u8[>..] = [];
            if !xml_dom::extract_t_text(child,value) { return false; }
            var format = ViewProperties { .. };
            drawing_run_properties(view_first(child,"rPr"),format);
            inspect_entry(book,report,str(target[..],"/run[",runs,"]")[..],"Run",level+1,value[..],format,owner,background);
        }
    }
    return true;
}

fn drawing_cm(props: ViewProperties&, src: const u8[:], name: const u8[:], key: const u8[:]) {
    let n,ok = parse_int(view_attr(src,name)[..]);
    if !ok { return; }
    var value: u8[>..] = [];
    if n < 0 { value.push('-'); }
    let units = cm_four_places(n);
    format(value,units/10000,".");
    format_int(value,units%10000,10,4,'0');
    value.append("cm");
    view_property(props,key,value[..]);
}

fn drawing_props(src: const u8[:], label: const u8[:], props: ViewProperties&) {
    let meta = view_first(src,"cNvPr",0);
    view_copy(props,meta,"name","name");
    view_copy(props,meta,"title","titleText");
    view_copy(props,meta,"hidden","hidden");
    let alt = view_attr(meta,"descr",view_attr(meta,"title","\x00")[..]);
    if alt[..] != "\x00" { view_property(props,"alt",alt[..],true); }
    if label == "Group" { return; }
    let transform = view_first(src,"xfrm",0);
    let pos = view_first(transform,"off");
    let size = view_first(transform,"ext");
    drawing_cm(props,pos,"x","x");
    drawing_cm(props,pos,"y","y");
    drawing_cm(props,size,"cx","width");
    drawing_cm(props,size,"cy","height");
    let angle,rotated = parse_int(view_attr(transform,"rot")[..]);
    if rotated { view_property(props,"rotation",str(angle/60000.0,"deg")[..]); }
    if label == "Picture" {
        let blip = view_first(src,"blip",0);
        view_copy(props,blip,"embed","relationshipId");
        view_copy(props,blip,"link","linkRelationshipId");
        view_pixels(props,size,"cx","widthPx");
        view_pixels(props,size,"cy","heightPx");
    } else if label == "Chart" {
        view_copy(props,view_first(src,"chart",0),"id","relationshipId");
    } else if label == "Shape" || label == "Placeholder" {
        let solid = view_first(view_first(src,"spPr"),"solidFill");
        view_copy(props,view_first(solid,"srgbClr"),"val","fill");
        if label == "Placeholder" {
            let ph = view_first(src,"ph",0);
            let kind = view_attr(ph,"type","body");
            view_property(props,"placeholderType",kind[..]);
            view_copy(props,ph,"idx","placeholderIndex");
            if kind[..] == "title" || kind[..] == "ctrTitle" { view_property(props,"title","true"); }
        }
    }
}

recursive fn drawing_text(src: const u8[:], out: u8[>..]&) -> bool {
    var cursor = view_cursor(src);
    let parent = view_tag(src);
    let start = out.len;
    loop {
        let item = view_next(cursor);
        if item.len == 0 { break; }
        let tag = view_tag(item);
        let before = out.len;
        if before > start { out.push(if parent == "tr" { '\t' } else { '\n' }); }
        let after = out.len;
        if tag == "p" {
            var text: u8[>..] = [];
            if !xml_dom::extract_t_text(item,text) { return false; }
            out.append(text[..]);
        } else if tag == "sp" || tag == "grpSp" || tag == "txBody" || tag == "tc" || tag == "tr" {
            if !drawing_text(item,out) { return false; }
        } else if tag == "graphicFrame" {
            let table = view_first(item,"tbl",0);
            if table.len > 0 && !drawing_text(table,out) { return false; }
        }
        if out.len == after && before < after { out.pop(); }
    }
    return true;
}

fn inspect_drawing_table(book: const opc::Book&, report: Inspection&, table: const u8[:], owner: const u8[:],
                         path: const u8[:], level: i64) -> bool {
    var rows: xml_dom::Span[>..] = [];
    var cells: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(table,"tr",2,rows) { return false; }
    for sp,r in rows {
        let row = table[sp.start..sp.end];
        if !xml_dom::find_spans_at_depth(row,"tc",2,cells) { return false; }
        for item,c in cells {
            let body = view_first(row[item.start..item.end],"txBody");
            let target = str(path,"/tr[",r+1,"]/tc[",c+1,"]");
            if body.len > 0 && !drawing_body(book,report,body,owner,target[..],level,"") { return false; }
        }
    }
    return true;
}

recursive fn inspect_drawing(book: const opc::Book&, report: Inspection&, tree: const u8[:], owner: const u8[:],
                   path: const u8[:], level: i64) -> bool {
    var cursor = view_cursor(tree);
    let keys: const u8[:][6] = ["shape","picture","chart","connector","group","table"];
    let labels: const u8[:][6] = ["Shape","Picture","Chart","Connector","Group","Table"];
    var counts: i64[6] = [0,0,0,0,0,0];
    loop {
        let src = view_next(cursor);
        if src.len == 0 { break; }
        let tag = view_tag(src);
        var kind = 0;
        if tag == "pic" { kind = 1; }
        else if tag == "cxnSp" { kind = 3; }
        else if tag == "grpSp" { kind = 4; }
        else if tag == "graphicFrame" {
            if view_first(src,"tbl",0).len > 0 { kind = 5; }
            else if view_first(src,"chart",0).len > 0 { kind = 2; }
        } else if tag != "sp" { continue; }
        counts[kind]++;
        var child: u8[..4096] = "";
        format(child,path,"/",keys[kind],"[",counts[kind],"]");
        if kind == 4 {
            {
                var fields = ViewProperties { .. };
                var group: u8[>..] = [];
                drawing_props(src,"Group",fields);
                if !grouped_text(src,group) { return false; }
                inspect_entry(book,report,child[..],"Group",level,group[..],fields,owner);
            }
            if !inspect_drawing(book,report,src,owner,child[..],level+1) { return false; }
            continue;
        }
        let label = if kind == 0 && view_first(src,"ph",0).len > 0 { "Placeholder" } else { labels[kind] };
        var props = ViewProperties { .. };
        drawing_props(src,label,props);
        var text: u8[>..] = [];
        let body = view_first(src,"txBody");
        var ignored: u8[>..] = [];
        if body.len > 0 && slide_cell_body(src,"",-1,text,ignored) < 0 { return false; }
        let table = view_first(src,"tbl",0);
        if kind == 5 {
            var size = 0;
            let address = SlideTablePath { .. };
            if !slide_table_nodes(src,address,-1,"",0,size,ignored,text) { return false; }
            let grid = view_first(table,"tblGrid");
            var columns: xml_dom::Span[>..] = [];
            if grid.len > 0 && xml_dom::find_spans_at_depth(grid,"gridCol",2,columns) {
                var widths: u8[>..] = [];
                for sp,j in columns {
                    if j > 0 { widths.push(','); }
                    widths.append(view_attr(grid[sp.start..sp.end],"w","0")[..]);
                }
                view_property(props,"columns",str(columns.len)[..]);
                view_property(props,"columnWidthsEmu",widths[..]);
            }
        }
        inspect_entry(book,report,child[..],label,level,text[..],props,owner);
        if kind == 5 && !inspect_drawing_table(book,report,table,owner,child[..],level+1) { return false; }
        if body.len > 0 && !drawing_body(book,report,body,owner,child[..],level+1,view_value(props,"fill")) { return false; }
        if report.issues && tag == "sp" {
            let link = view_first(view_first(src,"cNvPr",0),"hlinkClick");
            if link.len > 0 {
                var fields = ViewProperties { .. };
                view_copy(fields,link,"id","relationshipId");
                inspect_entry(book,report,str(child[..],"/hyperlink")[..],"Hyperlink",level+1,"",fields,owner);
            }
        }
    }
    return true;
}

fn inspect_presentation(book: const opc::Book&, report: Inspection&) -> bool {
    var slides = SheetList { .. };
    if !list_slides(book,slides) { return false; }
    for i in slides.items.len {
        let owner = sheet_part(slides,i);
        let path = str("/",sheet_name(slides,i));
        let slide = view_first(opc::read(book,owner),"sld",1);
        if slide.len == 0 || !xml_dom::validate(slide) { return false; }
        let tree = view_first(view_first(slide,"cSld"),"spTree");
        var text: u8[>..] = [];
        if tree.len > 0 && !grouped_text(tree,text) { return false; }
        var props = ViewProperties { .. };
        view_copy(props,slide,"show","visible");
        inspect_entry(book,report,path[..],"Slide",0,text[..],props,owner);
        if tree.len > 0 && !inspect_drawing(book,report,tree,owner,path[..],1) { return false; }
        if !report.issues && (!inspect_slide_comments(book,report,owner,path[..]) ||
                              !inspect_slide_notes(book,report,owner,path[..])) { return false; }
    }
    return true;
}

fn inspect_slide_notes(book: const opc::Book&, report: Inspection&, owner: const u8[:], path: const u8[:]) -> bool {
    let part = view_related_part(book,owner,"/notesSlide");
    if part.len == 0 { return true; }
    let src = opc::read(book,part[..]);
    if src.len == 0 { return true; }
    if !xml_dom::validate(src) { return false; }
    let tree = view_first(src,"spTree",0);
    var text: u8[>..] = [];
    if tree.len > 0 && !drawing_text(tree,text) { return false; }
    var props = ViewProperties { .. };
    inspect_entry(book,report,str(path,"/notes")[..],"Notes",1,text[..],props,part[..]);
    return true;
}

// The native presentation reader rounds the binary64 centimetre value to
// nearest, ties to even. Scaling the float again can erase the deciding bit.
// 10000 = 625 * 2^4. The 53-bit significand times 625 fits in 63 bits.
fn cm_four_places(emu: i64) -> i64 {
    if emu > -18 && emu < 18 { return 0; }
    let bits = float_text::bits_of(emu/360000.0);
    let one: u64 = 1;
    let significand = (bits & 0xfffffffffffff) | (one << 52);
    let product = significand * 625;
    // 18..2^63 EMU bounds the right shift to 4..63.
    let shift: u64 = 1071 - ((bits >> 52) & 2047);
    let units = product >> shift;
    let remainder = product - (units << shift);
    let half = one << (shift-one);
    if remainder > half || (remainder == half && (units & one) != 0) { return (units+one) as! i64; }
    return units as! i64;
}
