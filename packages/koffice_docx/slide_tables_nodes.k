namespace ooxml;
import std;
import koffice_xml;
import koffice_formula;
import koffice_opc;
import .slide_objects;

fn slide_table_selector(selector: const u8[:]) -> i64 {
    let name = named_base(selector);
    if sheet_equal(name,"table") || sheet_equal(name,"tbl") { return 1; }
    if sheet_equal(name,"tr") || sheet_equal(name,"row") { return 2; }
    if sheet_equal(name,"tc") || sheet_equal(name,"cell") { return 3; }
    return 0;
}

fn slide_filter_value(key: const u8[:], text: const u8[:], path: const u8[:], kind: const u8[:],
                      props: const ViewProperties&) -> const u8[:] {
    if sheet_equal(key,"text") || sheet_equal(key,"value") { return text; }
    if sheet_equal(key,"path") { return path; }
    if sheet_equal(key,"type") { return kind; }
    for field in props.fields {
        if sheet_equal(key,field.key[..]) { return field_value(props,field); }
    }
    return "";
}

fn slide_node_matches(filters: const u8[:], position: i64, path: const u8[:], kind: const u8[:],
                      text: const u8[:], props: const ViewProperties&) -> bool {
    var cursor = 0;
    var key: u8[>..] = [];
    var expected: u8[>..] = [];
    var presence = false;
    while cursor < filters.len {
        if starts_with(filters[cursor..],":contains(") {
            let end = selector_separator(filters,cursor+10,')');
            if end < 0 { return false; }
            let raw = trim(filters[cursor+10..end]);
            let quoted = raw.len >= 2 && (raw[0] == 34 || raw[0] == 39) && raw[0] == raw[raw.len-1];
            let needle = if quoted { raw[1..raw.len-1] } else { raw };
            if find(formula::lower_ascii(text)[..],formula::lower_ascii(needle)[..]) < 0 { return false; }
            cursor = end+1;
            continue;
        }
        if !next_sheet_filter(filters,cursor,key,expected,presence) { return false; }
        if presence && named_digits(key[..]) {
            if key[..] != str(position)[..] { return false; }
            continue;
        }
        let value = slide_filter_value(key[..],text,path,kind,props);
        if value.len == 0 || (presence && value == "false") || (!presence && !sheet_equal(value,expected[..])) { return false; }
    }
    return true;
}

fn slide_node(out: u8[>..]&, path: const u8[:], tag: const u8[:], kind: const u8[:], text: const u8[:],
              count: i64, children: const u8[:], props: const ViewProperties&) {
    var fields: u8[>..] = [];
    for field in props.fields { format_property(fields,field.key[..],field_value(props,field)); }
    if fields.len > 0 { fields.push('}'); }
    if out.len > 0 && out[out.len-1] != '[' { out.push(','); }
    append_node_json(out,path,tag,kind,text,count,children,fields[..]);
}

fn slide_cell_body(cell: const u8[:], path: const u8[:], depth: i64, text: u8[>..]&, children: u8[>..]&) -> i64 {
    let body = view_first(cell,"txBody");
    if body.len == 0 { return 0; }
    var paragraphs: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(body,"p",2,paragraphs) { return -1; }
    for span,i in paragraphs {
        let source = body[span.start..span.end];
        if i > 0 { text.push('\n'); }
        let target = str(path,"/paragraph[",i+1,"]");
        if !slide_paragraph_node(source,target[..],depth-1,text,children) { return -1; }
    }
    return paragraphs.len;
}

fn slide_cell_props(grid: const SlideGrid&, item: SlideGridCell, path: const u8[:], props: ViewProperties&) {
    view_property(props,"row",str(item.row)[..]);
    view_property(props,"column",str(item.column)[..]);
    view_property(props,"rowSpan",str(item.height)[..]);
    view_property(props,"columnSpan",str(item.width)[..]);
    view_property(props,"mergeAnchor",str(item.anchor<0)[..]);
    if item.anchor >= 0 {
        let anchor = grid.cells[item.anchor];
        view_property(props,"mergeAnchorPath",str(path,"/tr[",anchor.row,"]/tc[",anchor.ordinal,"]")[..]);
    }
}

fn slide_column_node(grid: const SlideGrid&, table: const u8[:], col: i64, out: u8[>..]&) -> bool {
    if col > grid.columns || grid.widths.len == 0 { return false; }
    return slide_column_value(grid.widths[..],str(table,"/col[",col,"]")[..],col,out);
}

fn slide_column_value(widths: const u8[:], path: const u8[:], col: i64, out: u8[>..]&) -> bool {
    if col < 1 || widths.len == 0 { return false; }
    var index = 0;
    for width in split(widths,',') {
        index++;
        if col != index { continue; }
        var props = ViewProperties { .. };
        view_property(props,"index",str(col)[..]);
        view_property(props,"widthEmu",width);
        slide_node(out,path,"col","table-column","",0,"",props);
        return true;
    }
    return false;
}

// The same pass emits get subtrees and query matches. Queries keep counting
// after reaching the limit but do not serialize unreturned descendants.
fn slide_table_nodes(frame: const u8[:], request: SlideTablePath, depth: i64, selector: const u8[:],
                     limit: i64, total: i64&, out: u8[>..]&, text: u8[>..]&, target: const u8[:] = "") -> bool {
    let table = slide_frame_table(frame);
    var grid = SlideGrid { .. };
    if !read_slide_grid(table,grid) || request.row > grid.rows.len { return false; }
    let path = if target.len > 0 { str(target) } else { str("/slide[",request.slide,"]/table[",request.table,"]") };
    if request.col > 0 { return slide_column_node(grid,path[..],request.col,out); }
    let query = slide_table_selector(selector);
    let filters = selector[named_base(selector).len..];
    let row_depth = if request.row == 0 { depth-1 } else { depth };
    let cell_depth = if request.cell == 0 { row_depth-1 } else { depth };
    var rows: u8[>..] = [];
    for row,r in grid.rows {
        if request.row > 0 && request.row != r+1 { continue; }
        if request.cell > row.count { return false; }
        let row_path = str(path[..],"/tr[",r+1,"]");
        var row_text: u8[>..] = [];
        var cells: u8[>..] = [];
        for j in row.count {
            if request.cell > 0 && request.cell != j+1 { continue; }
            let item = grid.cells[row.first+j];
            let cell_path = str(row_path[..],"/tc[",j+1,"]");
            var value: u8[>..] = [];
            var children: u8[>..] = [];
            let count = slide_cell_body(table[item.start..item.end],cell_path[..],cell_depth,value,children);
            if count < 0 { return false; }
            if query != 3 {
                if j > 0 { row_text.push('\t'); }
                row_text.append(value[..]);
            }
            if query == 3 || cell_depth >= 0 {
                var props = ViewProperties { .. };
                slide_cell_props(grid,item,path[..],props);
                if query == 3 || request.cell > 0 {
                    if !slide_node_matches(filters,j+1,cell_path[..],"TableCell",value[..],props) { continue; }
                    total++;
                    if total <= limit { slide_node(out,cell_path[..],"tc","table-cell",value[..],count,children[..],props); }
                } else { slide_node(cells,cell_path[..],"tc","table-cell",value[..],count,children[..],props); }
            }
        }
        if query == 3 || request.cell > 0 { continue; }
        if query != 2 {
            if r > 0 { text.push('\n'); }
            text.append(row_text[..]);
        }
        var props = ViewProperties { .. };
        if query == 2 || request.row > 0 {
            if !slide_node_matches(filters,r+1,row_path[..],"TableRow",row_text[..],props) { continue; }
            total++;
            if total <= limit { slide_node(out,row_path[..],"tr","table-row",row_text[..],row.count,cells[..],props); }
        } else if row_depth >= 0 { slide_node(rows,row_path[..],"tr","table-row",row_text[..],row.count,cells[..],props); }
    }
    if query > 1 || request.row > 0 || depth < 0 { return true; }
    var props = ViewProperties { .. };
    drawing_props(frame,"Table",props);
    view_copy(props,view_first(frame,"cNvPr",0),"id","id");
    view_property(props,"columns",str(grid.columns)[..]);
    view_property(props,"columnWidthsEmu",grid.widths[..]);
    if slide_node_matches(filters,request.table,path[..],"Table",text[..],props) {
        total++;
        if total <= limit { slide_node(out,path[..],"table","table",text[..],grid.rows.len,rows[..],props); }
    }
    return true;
}

fn get_slide_table(book: const opc::Book&, slides: const SheetList&, path: const u8[:], depth: i64, out: u8[>..]&) -> bool {
    var target = SlideTablePath { .. };
    let para = find(path,"/paragraph[");
    let owner = if para > 0 { path[..para] } else { path };
    if !slide_table_path(owner,target) || target.slide > slides.items.len { return false; }
    let src = opc::read(book,sheet_part(slides,target.slide-1));
    var frames: xml_dom::Span[>..] = [];
    if !slide_table_frames(src,frames) || target.table > frames.len { return false; }
    let frame = frames[target.table-1];
    if para > 0 { return target.cell > 0 && get_drawing_text(src,path,depth,out); }
    var total = 0;
    var text: u8[>..] = [];
    return slide_table_nodes(src[frame.start..frame.end],target,depth,"",1,total,out,text);
}

fn query_slide_tables(book: const opc::Book&, slides: const SheetList&, selector: const u8[:],
                      limit: i64, out: u8[>..]&, total: i64&) -> bool {
    var frames: xml_dom::Span[>..] = [];
    for i in slides.items.len {
        let src = opc::read(book,sheet_part(slides,i));
        if !slide_table_frames(src,frames) { return false; }
        for frame,j in frames {
            let target = SlideTablePath { slide:i+1,table:j+1,.. };
            var text: u8[>..] = [];
            if !slide_table_nodes(src[frame.start..frame.end],target,0,selector,limit,total,out,text) { return false; }
        }
    }
    return true;
}

fn slide_tree_node(book: const opc::Book&, slides: const SheetList&, page: i64, depth: i64,
                   out: u8[>..]&, text: u8[>..]&) -> bool {
    let part = sheet_part(slides,page);
    var root = xml_dom::Span { .. };
    var children: u8[>..] = [];
    var count = 0;
    let target = str("/slide[",page+1,"]");
    let tree = DrawingRequest { .. };
    if !drawing_root(opc::read(book,part),root) ||
       !drawing_nodes(book,slides,page,root,target[..],depth-1,tree,count,children,text) { return false; }
    if depth >= 0 {
        if !presentation_extras(book,part,target[..],depth,children,count) { return false; }
        let ref = slides.items[page];
        var props = ViewProperties { .. };
        view_property(props,"part",part);
        view_copy(props,view_first(opc::read(book,part),"sld",1),"show","visible");
        view_property(props,"slideId",slides.pool[ref.id_off..ref.id_off+ref.id_len]);
        slide_node(out,target[..],"slide","slide",text[..],count,children[..],props);
    }
    return true;
}

fn get_presentation_tree(book: const opc::Book&, slides: const SheetList&, depth: i64, out: u8[>..]&) -> bool {
    var text: u8[>..] = [];
    var children: u8[>..] = [];
    for i in slides.items.len {
        var value: u8[>..] = [];
        if !slide_tree_node(book,slides,i,depth-1,children,value) { return false; }
        if i > 0 { text.push('\n'); }
        text.append(value[..]);
    }
    var props = ViewProperties { .. };
    let size = view_first(opc::read(book,"ppt/presentation.xml"),"sldSz");
    drawing_cm(props,size,"cx","slideWidth");
    drawing_cm(props,size,"cy","slideHeight");
    slide_node(out,"/","presentation","presentation",text[..],slides.items.len,children[..],props);
    return true;
}
