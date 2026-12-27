// A presentation table is one DrawingML grid inside a graphic frame. Commit
// the edited slide only after its grid, content and frame extents agree.
namespace slide_tables;
import std;
import text.unicode;
import encoding.xml;
import koffice_docx;
import koffice_opc;
import koffice_xml;
import .slide_save;
import .slide_table_columns;

const ROW_HEIGHT: i64 = 370840;
const MAX_EMU: i64 = 9223372036854775807;
const MISSING: const u8[:] = "use.office.node_not_found";
const INVALID: const u8[:] = "use.office.presentation_table_invalid";
const LIMIT: const u8[:] = "use.office.presentation_table_limit";
const MERGED: const u8[:] = "use.office.presentation_table_merge_unsupported";
const WIDTH: const u8[:] = "use.office.presentation_table_width_invalid";
const PARENT: const u8[:] = "use.office.mutation_parent_unsupported";
const UNSUPPORTED: const u8[:] = "use.office.mutation_path_unsupported";

const ADD_ROW: i64 = 1;
const ADD_CELL: i64 = 2;
const ADD_COLUMN: i64 = 3;
const SET_TEXT: i64 = 4;
const SET_WIDTH: i64 = 5;
const REMOVE: i64 = 6;
const MOVE: i64 = 7;
const COPY: i64 = 8;
const SWAP: i64 = 9;

struct Edit {
    kind: i64,
    text: const u8[:] = "",
    columns: i64 = -1,
    width: i64 = 0,
    parent: const u8[:] = "",
    position: ooxml_rich::BlockPosition = ooxml_rich::BlockPosition { .. },
}

root struct Grid {
    rows: xml_dom::Span[>..] = [],
    cols: xml_dom::Span[>..] = [],
    grid: xml_dom::Span = xml_dom::Span { .. },
    width: i64 = 0,
    height: i64 = 0,
}

fn dimensions(rows: i64, columns: i64) -> const u8[:] {
    if rows < 1 || columns < 1 { return "use.office.presentation_table_dimensions_invalid"; }
    if rows > 5000 || columns > 5000 || rows*columns > 100000 { return LIMIT; }
    return "";
}

fn insert(book: opc::Book&, parent: const u8[:], rows: i64, cols: i64, path: u8[>..]&) -> const u8[:] {
    let error = dimensions(rows,cols);
    if error.len > 0 { return error; }
    let page = ooxml::parse_one_based_index(parent,"/slide[");
    if page < 1 || parent != str("/slide[",page,"]")[..] { return UNSUPPORTED; }
    var slides = ooxml::SheetList { .. };
    if !ooxml::list_slides(book,slides) || page > slides.items.len { return MISSING; }
    let part = ooxml::sheet_part(slides,page-1);
    let src = opc::read(book,part);
    var frames: xml_dom::Span[>..] = [];
    if !ooxml::slide_table_frames(src,frames) { return INVALID; }
    let ordinal = frames.len+1;
    let id = slide_save::next_id(src,"cNvPr",1);
    if id < 0 { return "use.office.presentation_shape_limit"; }
    if !xml_dom::find_spans_at_depth(src,"spTree",3,frames) || frames.len != 1 { return INVALID; }
    let p = xml_dom::tag_prefix(src[frames[0].start..frames[0].end]);
    let strict = ooxml::hyperlink_rel_ns(book) != opc::R;
    let uri = if strict { "http://purl.oclc.org/ooxml/drawingml/main" } else { markup::DRAW_NS };
    let table_uri = if strict { "http://purl.oclc.org/ooxml/drawingml/table" } else { "http://schemas.openxmlformats.org/drawingml/2006/table" };
    let a = if p == "a:" { "d:" } else { "a:" };
    var frame: u8[>..] = [];
    format(frame,"<",p,"graphicFrame xmlns:",a[..1],"=\"",uri,"\"><",p,"nvGraphicFramePr><",p,"cNvPr id=\"",id,
           "\" name=\"Table ",ordinal,"\"/><",p,"cNvGraphicFramePr/><",p,"nvPr/></",p,"nvGraphicFramePr><",p,"xfrm><",a,
           "off x=\"457200\" y=\"1600200\"/><",a,"ext cx=\"",ooxml::SLIDE_TABLE_WIDTH,"\" cy=\"",rows*ROW_HEIGHT,"\"/></",p,"xfrm><",a,
           "graphic><",a,"graphicData uri=\"",table_uri,"\"><",a,"tbl><",a,"tblPr firstRow=\"1\" bandRow=\"1\"/><",a,"tblGrid>");
    for i in 0..cols {
        let w = ooxml::slide_column_width(cols,i);
        format(frame,"<",a,"gridCol w=\"",w,"\"/>");
    }
    format(frame,"</",a,"tblGrid>");
    for i in 0..rows { empty_row(a,cols,frame); }
    format(frame,"</",a,"tbl></",a,"graphicData></",a,"graphic></",p,"graphicFrame>");
    var updated: u8[>..] = [];
    if !slide_save::insert_child(src,"spTree",3,frame[..],updated) { return INVALID; }
    if !opc::set_part(book,part,updated[..]) { return LIMIT; }
    format(path,parent,"/table[",ordinal,"]");
    return "";
}

fn empty_row(a: const u8[:], cols: i64, out: u8[>..]&) {
    format(out,"<",a,"tr h=\"",ROW_HEIGHT,"\">");
    for i in 0..cols { new_cell(a,"",out); }
    format(out,"</",a,"tr>");
}

fn new_cell(a: const u8[:], text: const u8[:], out: u8[>..]&) {
    format(out,"<",a,"tc><",a,"txBody><",a,"bodyPr/><",a,"lstStyle/><",a,"p>");
    if text.len > 0 { text_run(a,text,out); }
    format(out,"<",a,"endParaRPr lang=\"en-US\"/></",a,"p></",a,"txBody><",a,"tcPr/></",a,"tc>");
}

fn text_run(a: const u8[:], text: const u8[:], out: u8[>..]&) {
    format(out,"<",a,"r><",a,"rPr lang=\"en-US\"/><",a,"t>");
    ooxml_rich::escape_xml(text,out);
    format(out,"</",a,"t></",a,"r>");
}

fn apply(book: opc::Book&, path: const u8[:], op: Edit, result: u8[>..]&) -> const u8[:] {
    if op.kind == SET_WIDTH && op.width < 1 { return WIDTH; }
    if !unicode::valid_utf8(op.text) { return INVALID; }
    each_utf8(op.text) { cp =>
        if (cp < 32 && cp != 9 && cp != 10 && cp != 13) || cp == 65534 || cp == 65535 { return INVALID; }
    }
    var pos = ooxml::SlideTablePath { .. };
    if !ooxml::slide_table_path(path,pos) { return MISSING; }
    var slides = ooxml::SheetList { .. };
    if !ooxml::list_slides(book,slides) || pos.slide > slides.items.len { return MISSING; }
    let part = ooxml::sheet_part(slides,pos.slide-1);
    let source = opc::read(book,part);
    var spans: xml_dom::Span[>..] = [];
    if !ooxml::slide_table_frames(source,spans) || pos.table > spans.len { return MISSING; }
    let location = spans[pos.table-1];
    if !table_namespaces(source,location) { return INVALID; }
    let frame = source[location.start..location.end];
    var updated: u8[>..] = [];
    if op.kind != REMOVE || pos.row > 0 || pos.col > 0 {
        if !xml_dom::find_spans_at_depth(frame,"tbl",4,spans) || spans.len != 1 { return INVALID; }
        let table = spans[0];
        let src = frame[table.start..table.end];
        var grid = Grid { .. };
        if !xml_dom::find_spans_at_depth(src,"tblGrid",2,spans) || spans.len != 1 { return INVALID; }
        grid.grid = spans[0];
        if !xml_dom::find_spans_at_depth(src[grid.grid.start..grid.grid.end],"gridCol",2,grid.cols) ||
           !xml_dom::find_spans_at_depth(src,"tr",2,grid.rows) { return INVALID; }
        let error = dimensions(grid.rows.len,grid.cols.len);
        if error.len > 0 { return error; }
        if pos.row > grid.rows.len || pos.col > grid.cols.len { return MISSING; }
        var changed: u8[>..] = [];
        let failed = if op.kind == ADD_COLUMN || pos.col > 0 {
            edit_columns(src,grid,pos,op,changed,result)
        } else { edit_row(src,grid,path,pos,op,changed,result) };
        if failed.len > 0 { return failed; }
        // A compact row can be full even when it has fewer physical cells
        // than columns. Validate the result before any caller can commit it.
        var logical = ooxml::SlideGrid { .. };
        if !ooxml::read_slide_grid(changed[..],logical) { return "use.office.batch_validation_failed"; }
        if grid.width > 0 || grid.height > 0 {
            if !xml_dom::find_spans_at_depth(frame,"xfrm",2,spans) || spans.len != 1 { return INVALID; }
            let transform = spans[0];
            if !xml_dom::find_spans_at_depth(frame[transform.start..transform.end],"ext",2,spans) || spans.len != 1 { return INVALID; }
            let start = transform.start+spans[0].start;
            let end = transform.start+spans[0].end;
            if end > table.start { return INVALID; }
            updated.append(frame[..start]);
            if !coordinate(frame[start..end],if grid.width > 0 { "cx" } else { "cy" },grid.width+grid.height,updated) { return INVALID; }
            updated.append(frame[end..table.start]);
        } else { updated.append(frame[..table.start]); }
        updated.append(changed[..]);
        updated.append(frame[table.end..]);
    }
    var slide: u8[>..] = [];
    xml_dom::replace_span(source,location,updated[..],slide);
    if !xml_dom::validate(slide[..]) { return INVALID; }
    if !opc::set_part(book,part,slide[..]) { return LIMIT; }
    if result.len == 0 { result.append(path); }
    return "";
}

// Span selection uses local names. Resolve inherited declarations on the
// original slide so ignorable extensions cannot impersonate editable nodes.
fn table_namespaces(src: const u8[:], frame: xml_dom::Span) -> bool {
    var parser = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    var base = -1;
    var text = false;
    while parser.pos < frame.end {
        let token = xml::next_token(parser);
        if token.kind == xml::TOK_EOF { return false; }
        // Replacing a run replaces the entire content of its text element.
        if text {
            if token.kind == xml::TOK_END_ELEM { text = false; }
            else if token.kind != xml::TOK_TEXT && token.kind != xml::TOK_CDATA { return false; }
        }
        let parents = nest.names.len;
        if !xml_dom::step_nest(nest,src,token) { return false; }
        if token.kind != xml::TOK_START_ELEM && token.kind != xml::TOK_SELF_CLOSE { continue; }
        if token.name_start < frame.start { continue; }
        if base < 0 { base = parents; }
        let depth = parents-base;
        let tag = xml_dom::local_name(src[token.name_start..token.name_start+token.name_len]);
        let presentation = depth == 0 || (depth == 1 && tag == "xfrm");
        let drawing = (depth == 1 && tag == "graphic") ||
                      (depth == 2 && (tag == "ext" || tag == "graphicData")) ||
                      (depth == 3 && tag == "tbl") ||
                      (depth == 4 && (tag == "tr" || tag == "tblGrid")) ||
                      (depth == 5 && (tag == "tc" || tag == "gridCol")) ||
                      (depth == 6 && tag == "txBody") || (depth == 7 && tag == "p") ||
                      (depth == 8 && (tag == "r" || tag == "endParaRPr")) ||
                      (depth == 9 && tag == "t");
        if !presentation && !drawing { continue; }
        text = depth == 9 && tag == "t" && token.kind == xml::TOK_START_ELEM;
        let ns = ooxml::filter_namespace(src,token,nest.names[..parents],"");
        if presentation {
            if ns[..] != markup::PPT_NS && ns[..] != "http://purl.oclc.org/ooxml/presentationml/main" { return false; }
        } else if ns[..] != markup::DRAW_NS && ns[..] != "http://purl.oclc.org/ooxml/drawingml/main" { return false; }
    }
    return base >= 0;
}

// Keep the original attribute order, prefix, whitespace and quote style.
fn coordinate(src: const u8[:], field: const u8[:], value: i64, out: u8[>..]&) -> bool {
    var parser = xml::parser_new(src);
    let tok = xml::next_token(parser);
    let attrs = src[tok.data_start..tok.data_start+tok.data_len];
    var key: u8[>..] = [];
    var raw: u8[>..] = [];
    var pos = 0;
    while xml::next_attr(attrs,pos,key,raw) {
        if key[..] != field { continue; }
        let end = tok.data_start+pos-1;
        let start = rfind(src[..end],src[end..end+1]);
        if start < tok.data_start { return false; }
        format(out,src[..start+1],value,src[end..]);
        return true;
    }
    return false;
}

fn edit_row(src: const u8[:], grid: Grid&, path: const u8[:], pos: ooxml::SlideTablePath, op: Edit,
            out: u8[>..]&, result: u8[>..]&) -> const u8[:] {
    if op.kind == SET_WIDTH { return MISSING; }
    if op.kind == ADD_ROW || (op.kind == REMOVE && pos.cell == 0) {
        let add = op.kind == ADD_ROW;
        if add && pos.row > 0 { return UNSUPPORTED; }
        if add && op.columns >= 0 && op.columns != grid.cols.len { return "use.office.presentation_table_row_grid_mismatch"; }
        if add && dimensions(grid.rows.len+1,grid.cols.len).len > 0 { return LIMIT; }
        if !add {
            let error = check_rows(src,grid,false);
            if error.len > 0 { return error; }
            if grid.rows.len == 1 { return "use.office.presentation_last_table_row"; }
        }
        var height = if add { ROW_HEIGHT } else { 0 };
        for i in 0..grid.rows.len {
            let row = grid.rows[i];
            let raw = ooxml::element_attr(src[row.start..row.inner_start],"h");
            let h,ok = parse_int(raw[..]);
            if raw.len > 0 && (!ok || h < 0) { return INVALID; }
            if i+1 == pos.row { continue; }
            let value = if raw.len > 0 { h } else { ROW_HEIGHT };
            if value > MAX_EMU-height { return LIMIT; }
            height += value;
        }
        if height == 0 { return INVALID; }
        grid.height = height;
        if add {
            let at = grid.rows[grid.rows.len-1].end;
            out.append(src[..at]);
            empty_row(xml_dom::tag_prefix(src),grid.cols.len,out);
            out.append(src[at..]);
            format(result,path,"/tr[",grid.rows.len+1,"]");
        } else { xml_dom::replace_span(src,grid.rows[pos.row-1],"",out); }
        return "";
    }
    if pos.row < 1 { return UNSUPPORTED; }
    let row = grid.rows[pos.row-1];
    let data = src[row.start..row.end];
    var cells: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(data,"tc",2,cells) { return INVALID; }
    if pos.cell > cells.len { return MISSING; }
    if op.kind == ADD_CELL && pos.cell == 0 {
        var occupied = 0;
        for c in cells {
            let attrs = ooxml::validation_attrs(data[c.start..c.inner_start]);
            let n,ok = parse_int(xml_dom::get_attr(attrs,"gridSpan","1")[..]);
            if !ok || n < 1 || n > MAX_EMU-occupied { return INVALID; }
            occupied += n;
        }
        if occupied >= grid.cols.len { return "use.office.presentation_table_cell_grid_full"; }
        if row.inner_end == row.end { return INVALID; }
        let at = if cells.len == 0 { row.inner_start } else { row.start+cells[cells.len-1].end };
        out.append(src[..at]);
        new_cell(xml_dom::tag_prefix(data),op.text,out);
        out.append(src[at..]);
        format(result,path,"/tc[",cells.len+1,"]");
        return "";
    }
    if pos.cell == 0 || (op.kind != REMOVE && op.kind != SET_TEXT) { return UNSUPPORTED; }
    let c = cells[pos.cell-1];
    out.append(src[..row.start+c.start]);
    if op.kind == REMOVE {
        let error = check_rows(src,grid,false);
        if error.len > 0 { return error; }
        if cells.len <= grid.cols.len { return "use.office.presentation_table_cell_grid_invalid"; }
    } else if !cell_text(data[c.start..c.end],op.text,out) { return INVALID; }
    out.append(src[row.start+c.end..]);
    return "";
}

// Update text nodes only. Rich runs retain their original formatting. Do not
// flatten fields, line breaks or multiple paragraphs into a single string.
fn cell_text(src: const u8[:], value: const u8[:], out: u8[>..]&) -> bool {
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"txBody",2,spans) || spans.len != 1 { return false; }
    let body = spans[0];
    let text = src[body.start..body.end];
    if !xml_dom::find_spans_at_depth(text,"p",2,spans) || spans.len != 1 { return false; }
    let p = spans[0];
    let para = text[p.start..p.end];
    let a = xml_dom::tag_prefix(para);
    if !xml_dom::find_spans_at_depth(para,"fld",2,spans) || spans.len > 0 ||
       !xml_dom::find_spans_at_depth(para,"br",2,spans) || spans.len > 0 { return false; }
    out.append(src[..body.start+p.start]);
    if !xml_dom::find_spans_at_depth(para,"r",2,spans) { return false; }
    if spans.len > 0 {
        var cursor = 0;
        var texts: xml_dom::Span[>..] = [];
        for i in 0..spans.len {
            let run = spans[i];
            let frag = para[run.start..run.end];
            if !xml_dom::find_spans_at_depth(frag,"t",2,texts) || texts.len != 1 { return false; }
            let t = texts[0];
            if t.inner_end == t.end {
                out.append(para[cursor..run.start+t.end-2]);
                out.push('>');
                if i == 0 { ooxml_rich::escape_xml(value,out); }
                format(out,"</",xml_dom::tag_prefix(frag[t.start..t.end]),"t>");
                cursor = run.start+t.end;
            } else {
                out.append(para[cursor..run.start+t.inner_start]);
                if i == 0 { ooxml_rich::escape_xml(value,out); }
                cursor = run.start+t.inner_end;
            }
        }
        out.append(para[cursor..]);
    } else if p.inner_end == p.end {
        format(out,para[..para.len-2],">");
        text_run(a,value,out);
        format(out,"</",a,"p>");
    } else {
        if !xml_dom::find_spans_at_depth(para,"endParaRPr",2,spans) { return false; }
        let at = if spans.len > 0 { spans[0].start } else { p.inner_end-p.start };
        out.append(para[..at]);
        text_run(a,value,out);
        out.append(para[at..]);
    }
    out.append(src[body.start+p.end..]);
    return true;
}
