// Tables, rows and cells share one traversal for direct get and document trees.
// The active frames retain each ancestor's XML cursor and namespace bindings.
namespace ooxml;
import std;
import encoding.xml;
import koffice_xml;
import koffice_opc;
import .word_inline;
import .word_table_grid;

struct WordTableFrame {
    first: i64 = 0, last: i64, cursor: i64 = 0,
    path: i64 = 0, text: i64 = 0, nodes: i64 = 0,
    attrs: i64 = 0, children: i64 = 0, tables: i64 = 0,
    grid: i64 = 0, position: i64 = 0,
}

fn table_node(book: const opc::Book&, owner: const u8[:], table: const u8[:], path: const u8[:],
              depth: i64, text: u8[>..]&, out: u8[>..]&, inherited: const u8[:] = "") -> bool {
    var count = 0;
    return word_table_content(book,owner,table,path,depth,text,out,inherited,count);
}

fn word_table_content(book: const opc::Book&, owner: const u8[:], table: const u8[:], path: const u8[:],
                      depth: i64, text: u8[>..]&, out: u8[>..]&, inherited: const u8[:], count: i64&) -> bool {
    text.clear();
    var stack: WordTableFrame[..128] = [];
    var current = str(path);
    var attrs = if inherited.len > 0 { str(inherited) } else { word_story_attrs(opc::read(book,owner)) };
    var nodes: u8[>..] = [];
    var child_json: u8[>..] = [];
    var paragraph: u8[>..] = [];
    var grid: WordCell[>..] = [];
    var position = 0;
    var info: u8[>..] = [];
    // Direct row/cell gets still need the surrounding rows for merge spans.
    if depth >= 0 && view_tag(table) != "tbl" {
        let row = rfind(path,"/tr[");
        let start = find(path[1..],"/")+1;
        if start < 1 || row <= start+1 { return false; }
        let story = path[..start];
        let document = opc::read(book,owner);
        var scope = xml_dom::Span { .. };
        var selected = xml_dom::Span { .. };
        var outer: u8[>..] = [];
        if !word_location_with_attrs(document,story,path[start+1..row],scope,outer) ||
           !word_location(document,story,path[start+1..],selected) ||
           !read_word_grid(document[scope.start..scope.end],outer,grid) { return false; }
        while position < grid.len && grid[position].offset < selected.start-scope.start { position++; }
    }
    stack.push(WordTableFrame { last:table.len,.. });
    while stack.len > 0 {
        let n = stack.len-1;
        let level = depth-n;
        let frame = stack[n];
        let src = table[frame.first..frame.last];
        let tag = view_tag(src);
        var reader = view_cursor(src);
        if frame.cursor > 0 { reader.pos = frame.cursor; }
        else {
            stack[n].attrs = inherit_word_attrs(attrs,src);
            stack[n].position = position;
            if depth >= 0 && tag == "tbl" {
                stack[n].grid = grid.len;
                position = grid.len;
                if !read_word_grid(src,attrs,grid) { return false; }
            } else if depth >= 0 && tag == "tc" {
                if position >= grid.len { return false; }
                position++;
            }
        }
        let child = view_next(reader);
        if child.len == 0 {
            if n == 0 { count = frame.children; }
            if level >= 0 {
                child_json.clear();
                child_json.append(nodes[frame.nodes..]);
                nodes.resize(frame.nodes,0);
                let kind = if tag == "tbl" { "table" } else if tag == "tr" { "table-row" } else { "table-cell" };
                info.clear();
                if tag == "tc" { word_cell_format(grid[..],stack[n].position,current[..],info); }
                append_node_json(nodes,current[..],tag,kind,text[frame.text..],frame.children,child_json[..],info[..]);
            }
            if tag == "tbl" {
                position = stack[n].position;
                while grid.len > stack[n].grid { grid.pop(); }
            }
            restore_word_attrs(attrs,stack[n].attrs);
            current.resize(frame.path,0);
            stack.pop();
            continue;
        }
        stack[n].cursor = reader.pos;
        let name = view_tag(child);
        if (tag == "tbl" && name != "tr") || (tag == "tr" && name != "tc") ||
           (tag == "tc" && name != "p" && name != "tbl") || !word_fragment(child,attrs[..]) { continue; }
        if frame.children > 0 {
            text.push(if tag == "tr" { '\t' } else { '\n' });
            if level > 0 { nodes.push(','); }
        }
        stack[n].children++;
        if name == "tbl" { stack[n].tables++; }
        let number = if name == "tbl" { stack[n].tables } else { stack[n].children-frame.tables };
        let length = current.len;
        format(current,"/",name,"[",number,"]");
        if name == "p" {
            if !word_paragraph_node(book,owner,child,current[..],"",level-1,paragraph,nodes,attrs[..]) { return false; }
            text.append(paragraph[..]);
            current.resize(length,0);
        } else {
            if stack.len >= 128 { return false; }
            let end = frame.first+reader.pos;
            stack.push(WordTableFrame { first:end-child.len,last:end,path:length,text:text.len,nodes:nodes.len,.. });
        }
    }
    out.append(nodes[..]);
    return true;
}

fn word_table_get(book: const opc::Book&, path: const u8[:], depth: i64, out: u8[>..]&) -> bool {
    let start = find(path[1..],"/")+1;
    if start <= 0 { return false; }
    let story = path[..start];
    let owner = word_story_part(book,story);
    if owner.len == 0 { return false; }
    let src = opc::read(book,owner[..]);
    var span = xml_dom::Span { .. };
    var attrs: u8[>..] = [];
    if !word_location_with_attrs(src,story,path[start+1..],span,attrs) { return false; }
    var text: u8[>..] = [];
    return table_node(book,owner[..],src[span.start..span.end],path,depth,text,out,attrs[..]);
}
