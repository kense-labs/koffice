// Word tables may be nested inside a cell. Grid columns are independent of
// row lengths, so extend the grid without padding any existing row.
namespace ooxml_rich;
import std;
import encoding.xml;
import koffice_policy;
import koffice_xml;
import koffice_opc;
import .semantic;
import .word_edit;
import .replace_runs;

const TABLE_LIMIT: const u8[:] = "use.office.word_table_limit";
const TABLE_DIMS: const u8[:] = "use.office.word_table_dimensions_invalid";

fn word_declaration(src: const u8[:], attrs: const u8[:], native: bool = false) -> u8[>..] {
    if native { return str(" xmlns:w=\"",markup::WORD_NS,"\""); }
    if xml_dom::tag_prefix(src) == "w:" { return str(""); }
    var parser = xml::parser_new(src);
    let token = xml::next_token(parser);
    let parents: xml::Token[..1] = [];
    let uri = ooxml::filter_namespace(src,token,parents[..],attrs);
    return str(" xmlns:w=\"",uri[..],"\"");
}

fn cell_xml(cols: i64, text: const u8[:], decl: const u8[:], out: u8[>..]&, native: bool = false) {
    format(out,"<w:tc",decl,"><w:tcPr><w:tcW w:w=\"",9360/cols,"\" w:type=\"dxa\"/></w:tcPr><w:p>");
    if native {
        out.append("<w:r>");
        word_edit::text_element("w:",text,out,true);
        out.append("</w:r>");
    } else { word_edit::new_run("w:",text,out); }
    out.append("</w:p></w:tc>");
}

fn row_xml(cols: i64, decl: const u8[:], out: u8[>..]&, native: bool = false) {
    format(out,"<w:tr",decl,">");
    for _ in cols { cell_xml(cols,"",if native { decl } else { "" },out,native); }
    out.append("</w:tr>");
}

fn grid_columns(first: i64, cols: i64, decl: const u8[:], out: u8[>..]&) {
    for _ in (cols-first) { format(out,"<w:gridCol",decl," w:w=\"",9360/cols,"\"/>"); }
}

// v1 replay tables had fixed grid columns and no explicit cell widths.
fn replay_v1_table(book: opc::Book&, rows: i64, cols: i64) -> bool {
    if !policy::table_dims_ok(rows,cols) { return false; }
    var tbl = str("<w:tbl><w:tblPr><w:tblBorders>");
    for side in split("top bottom left right insideH insideV",' ') {
        format(tbl,"<w:",side," w:val=\"single\" w:sz=\"4\"/>");
    }
    tbl.append("</w:tblBorders></w:tblPr><w:tblGrid>");
    for _ in cols { tbl.append("<w:gridCol w:w=\"2400\"/>"); }
    tbl.append("</w:tblGrid>");
    for _ in rows {
        tbl.append("<w:tr>");
        for _ in cols { tbl.append("<w:tc><w:p><w:r><w:t></w:t></w:r></w:p></w:tc>"); }
        tbl.append("</w:tr>");
    }
    tbl.append("</w:tbl>");
    return insert_before_body_end(book,tbl[..]);
}

fn insert_word_table(book: opc::Book&, parent: const u8[:], rows: i64, cols: i64,
                     path: u8[>..]&, node: u8[>..]&) -> const u8[:] {
    if opc::detect_kind(book) != opc::KIND_WORD { return word_edit::TYPE; }
    if rows == 0 || cols == 0 { return TABLE_DIMS; }
    if !policy::table_dims_ok(rows,cols) { return TABLE_LIMIT; }
    let src = opc::read(book,word_edit::DOCUMENT);
    let target = if parent == "/" { "/body" } else { parent };
    var span = xml_dom::Span { .. };
    var attrs: u8[>..] = [];
    let err = word_edit::lookup(src,target,span,attrs);
    if err.len > 0 { return err; }
    let container = src[span.start..span.end];
    if target != "/body" && ooxml::view_tag(container) != "tc" { return word_edit::PATH; }
    var tables: xml_dom::Span[>..] = [];
    if !ooxml::word_children(container,attrs[..],"tbl",tables) { return word_edit::XML_ERROR; }
    let native = native_template::matches(book);
    let decl = word_declaration(container,attrs[..],native);
    var tbl = str("<w:tbl",decl[..],"><w:tblPr><w:tblW w:w=\"0\" w:type=\"auto\"/><w:tblLayout w:type=\"autofit\"/><w:tblBorders>");
    for side in split("top left bottom right insideH insideV",' ') {
        format(tbl,"<w:",side," w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"auto\"/>");
    }
    tbl.append("</w:tblBorders></w:tblPr><w:tblGrid>");
    grid_columns(0,cols,"",tbl);
    tbl.append("</w:tblGrid>");
    var row: u8[>..] = [];
    row_xml(cols,if native { decl[..] } else { "" },row,native);
    for _ in rows { tbl.append(row[..]); }
    tbl.append("</w:tbl>");
    var updated: u8[>..] = [];
    if !word_edit::insert_block(src,span,attrs[..],tbl[..],updated) { return word_edit::XML_ERROR; }
    path.clear();
    format(path,target,"/tbl[",tables.len+1,"]");
    return word_edit::store(book,updated[..],path[..],node,2);
}

fn append_table_child(book: opc::Book&, parent: const u8[:], row: bool, columns: i64, value: const u8[:],
                      path: u8[>..]&, node: u8[>..]&) -> const u8[:] {
    if opc::detect_kind(book) != opc::KIND_WORD { return word_edit::TYPE; }
    if !docx_search::valid_text(value) { return "use.cli.invalid_usage"; }
    let src = opc::read(book,word_edit::DOCUMENT);
    var target = xml_dom::Span { .. };
    var attrs: u8[>..] = [];
    let err = word_edit::lookup(src,parent,target,attrs);
    if err.len > 0 { return err; }
    let container = src[target.start..target.end];
    if ooxml::view_tag(container) != (if row { "tbl" } else { "tr" }) { return word_edit::PATH; }
    var children: xml_dom::Span[>..] = [];
    if !ooxml::word_children(container,attrs[..],if row { "tr" } else { "tc" },children) { return word_edit::XML_ERROR; }
    let number = children.len+1;
    if row && !policy::table_dims_ok(number,1) { return TABLE_LIMIT; }
    let native = native_template::matches(book);
    let decl = word_declaration(container,attrs[..],native);
    var table = target;
    if !row {
        attrs.clear();
        let error = word_edit::lookup(src,parent[..rfind(parent,"/")],table,attrs);
        if error.len > 0 { return error; }
    }
    let tbl = src[table.start..table.end];
    var grids: xml_dom::Span[>..] = [];
    if !ooxml::word_children(tbl,attrs[..],"tblGrid",grids) || grids.len > 1 { return word_edit::XML_ERROR; }
    var spans: xml_dom::Span[>..] = [];
    var existing = 0;
    if grids.len > 0 {
        let grid = tbl[grids[0].start..grids[0].end];
        let marker = ooxml::inherit_word_attrs(attrs,grid);
        if !ooxml::word_children(grid,attrs[..],"gridCol",spans) { return word_edit::XML_ERROR; }
        existing = spans.len;
        ooxml::restore_word_attrs(attrs,marker);
    }
    var cols = if row { columns } else { number };
    if row && columns == -1 {
        cols = max(1,existing);
        for child in children {
            let tr = tbl[child.start..child.end];
            let marker = ooxml::inherit_word_attrs(attrs,tr);
            if !ooxml::word_children(tr,attrs[..],"tc",spans) { return word_edit::XML_ERROR; }
            cols = max(cols,spans.len);
            ooxml::restore_word_attrs(attrs,marker);
        }
    }
    if cols <= 0 { return TABLE_DIMS; }
    if !policy::table_dims_ok(1,cols) { return TABLE_LIMIT; }
    var child: u8[>..] = [];
    if row { row_xml(cols,decl[..],child,native); }
    else { cell_xml(cols,value,decl[..],child,native); }
    // Stage both edits on the table fragment. Appending a child preserves
    // the offsets of the existing grid, including a self-closing tblGrid.
    var relative = target;
    relative.start -= table.start;
    relative.end -= table.start;
    relative.inner_start -= table.start;
    relative.inner_end -= table.start;
    var expanded: u8[>..] = [];
    ooxml::insert_word_child(tbl,relative,child[..],expanded);
    var updated: u8[>..] = [];
    updated.append(src[..table.start]);
    if existing >= cols { updated.append(expanded[..]); }
    else if grids.len > 0 {
        if grids[0].end > relative.inner_end { return word_edit::XML_ERROR; }
        let grid = tbl[grids[0].start..grids[0].end];
        var extra: u8[>..] = [];
        grid_columns(existing,cols,word_declaration(grid,attrs[..],native)[..],extra);
        ooxml::insert_word_child(expanded[..],grids[0],extra[..],updated);
    } else {
        if !ooxml::word_children(expanded[..],attrs[..],"tr",spans) || spans.len == 0 { return word_edit::XML_ERROR; }
        format(updated,expanded[..spans[0].start],"<w:tblGrid",word_declaration(tbl,attrs[..],native)[..],">");
        grid_columns(0,cols,if native { decl[..] } else { "" },updated);
        format(updated,"</w:tblGrid>",expanded[spans[0].start..]);
    }
    updated.append(src[table.end..]);
    path.clear();
    format(path,parent,if row { "/tr[" } else { "/tc[" },number,"]");
    return word_edit::store(book,updated[..],path[..],node,2);
}

fn insert_word_row(book: opc::Book&, parent: const u8[:], columns: i64, path: u8[>..]&, node: u8[>..]&) -> const u8[:] {
    return append_table_child(book,parent,true,columns,"",path,node);
}

fn insert_word_cell(book: opc::Book&, parent: const u8[:], text: const u8[:], path: u8[>..]&, node: u8[>..]&) -> const u8[:] {
    return append_table_child(book,parent,false,0,text,path,node);
}
