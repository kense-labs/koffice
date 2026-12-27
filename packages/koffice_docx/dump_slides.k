namespace office_dump;
import std;
import koffice_opc;
import koffice_xml;
import .semantic;
import .slide_shape_edit;

fn presentation_table(frame: const u8[:], parent: const u8[:], path: const u8[:], plan: Plan&) -> bool {
    let table = ooxml::slide_frame_table(frame);
    var grid = ooxml::SlideGrid { .. };
    if !ooxml::read_slide_grid(table,grid) || grid.columns < 1 || grid.rows.len < 1 { return false; }
    for row in grid.rows {
        if row.count != grid.columns || row.explicit_cells { return false; }
    }
    if !start(plan,"add-table") { return false; }
    field(plan.mutations,"parent",parent);
    format(plan.mutations,",\"rows\":",grid.rows.len,",\"columns\":",grid.columns,"}");
    var text: u8[>..] = [];
    var children: u8[>..] = [];
    for cell in grid.cells {
        if cell.width != 1 || cell.height != 1 || cell.column != cell.ordinal { return false; }
        text.clear();
        if ooxml::slide_cell_body(table[cell.start..cell.end],"",0,text,children) != 1 { return false; }
        if text.len == 0 { continue; }
        if !start(plan,"set-text") { return false; }
        field(plan.mutations,"path",str(path,"/tr[",cell.row,"]/tc[",cell.ordinal,"]")[..]);
        field(plan.mutations,"text",text[..]);
        plan.mutations.push('}');
    }
    var count = 0;
    for raw in split(grid.widths[..],',') {
        let width,ok = parse_int(raw);
        count++;
        if !ok || width < 1 { return false; }
        if width == ooxml::slide_column_width(grid.columns,count-1) { continue; }
        if !start(plan,"set-table-column-width") { return false; }
        field(plan.mutations,"path",str(path,"/col[",count,"]")[..]);
        format(plan.mutations,",\"widthEmu\":",width,"}");
    }
    return count == grid.columns;
}

fn presentation(book: const opc::Book&, plan: Plan&) -> bool {
    var slides = ooxml::SheetList { .. };
    if !ooxml::list_slides(book,slides) { return false; }
    var shapes: xml_dom::Span[>..] = [];
    var frames: xml_dom::Span[>..] = [];
    for i in slides.items.len {
        let parent = str("/slide[",i+1,"]");
        let src = opc::read(book,ooxml::sheet_part(slides,i));
        var title: u8[>..] = [];
        if !xml_dom::find_spans_at_depth(src,"sp",4,shapes) || !ooxml::slide_table_frames(src,frames) {
            plan.path.append(parent[..]);
            return false;
        }
        var shape = 0;
        var frame = 0;
        if shapes.len > 0 && (frames.len == 0 || shapes[0].start < frames[0].start) {
            let first = src[shapes[0].start..shapes[0].end];
            let ph = ooxml::view_first(first,"ph",0);
            if !xml_dom::extract_t_text(first,title) { return false; }
            if ooxml::view_attr(ph,"type")[..] == "title" ||
               (title.len > 0 && first == ooxml_rich::slide_text_box(2,true,title[..])[..]) {
                shape++;
            } else { title.clear(); }
        }
        if !start(plan,"add-slide") { return false; }
        field(plan.mutations,"parent","/");
        let empty_title = shape > 0 && title.len == 0;
        field(plan.mutations,"title",if empty_title { "aster-replay-title" } else { title[..] });
        plan.mutations.push('}');
        if empty_title {
            if !start(plan,"set-text") { return false; }
            field(plan.mutations,"path",str(parent[..],"/shape[1]")[..]);
            field(plan.mutations,"text","");
            plan.mutations.push('}');
        }
        // Drawing order determines both the generated object ids and z-order.
        while shape < shapes.len || frame < frames.len {
            if frame == frames.len || (shape < shapes.len && shapes[shape].start < frames[frame].start) {
                let span = shapes[shape];
                var text: u8[>..] = [];
                if !xml_dom::extract_t_text(src[span.start..span.end],text) || !start(plan,"add-shape") { return false; }
                field(plan.mutations,"parent",parent[..]);
                field(plan.mutations,"text",text[..]);
                plan.mutations.push('}');
                shape++;
            } else {
                let span = frames[frame];
                frame++;
                let path = str(parent[..],"/table[",frame,"]");
                if !presentation_table(src[span.start..span.end],parent[..],path[..],plan) {
                    plan.path.append(path[..]);
                    return false;
                }
            }
        }
    }
    return true;
}
