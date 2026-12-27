// Keep only the active ancestor chain, a merge grid for each enclosing
// table, and the current paragraph's inline nodes in the selector index.
namespace ooxml;
import std;
import koffice_xml;
import koffice_opc;
import .word_table_nodes;
import .word_links_read;
import .selector_nodes;

root struct WordQuery {
    grid: WordCell[>..] = [],
    position: i64 = 0,
    document: bool = false,
    body: bool = false,
    stories: bool = false,
    comments: bool = false,
    tables: bool = false,
    rows: bool = false,
    cells: bool = false,
    paragraphs: bool = false,
    inlines: bool = false,
    last: bool = false,
}

// Avoid assembling ancestor text and grids when a query only needs runs.
fn word_interest(plan: const SelectorPlan&, query: WordQuery&) {
    query.last = find(plan.text[..],"last()") >= 0;
    for term in plan.chain {
        let raw = plan.text[term.start..term.end];
        var n = 0;
        while n < raw.len && raw[n] != '[' && raw[n] != ':' { n++; }
        let key = trim(raw[..n]);
        if sheet_equal(key,"document") { query.document = true; }
        if sheet_equal(key,"body") { query.body = true; }
        if sheet_equal(key,"header") || sheet_equal(key,"footer") { query.stories = true; }
        if sheet_equal(key,"comment") || sheet_equal(key,"note-comment") { query.comments = true; }
        if sheet_equal(key,"table") || sheet_equal(key,"tbl") { query.tables = true; }
        if sheet_equal(key,"row") || sheet_equal(key,"tr") { query.rows = true; }
        if sheet_equal(key,"cell") || sheet_equal(key,"tc") { query.cells = true; }
        if sheet_equal(key,"p") || sheet_equal(key,"paragraph") { query.paragraphs = true; }
        if sheet_equal(key,"r") || sheet_equal(key,"run") || sheet_equal(key,"hyperlink") ||
           picture_selector(key) { query.inlines = true; }
    }
}

fn query_word(book: const opc::Book&, selector: const u8[:], limit: i64, out: u8[>..]&, total: i64&) -> bool {
    var plan = SelectorPlan { .. };
    if !selector_plan(selector,plan) { return false; }
    var tree = SelectorTree { .. };
    var query = WordQuery { .. };
    word_interest(plan,query);
    var root: u8[>..] = [];
    if query.document {
        if !get_node_json(book,"/",0,root) { return false; }
    } else { append_node_json(root,"/","document","document","",0); }
    var view = SemanticView { .. };
    return query_word_root(book,root[..],query,tree,plan,limit,out,total,view);
}

fn query_word_root(book: const opc::Book&, root: const u8[:], query: WordQuery&, tree: SelectorTree&,
                   plan: const SelectorPlan&, limit: i64, out: u8[>..]&, total: i64&, view: SemanticView&) -> bool {
    if !selector_index(root[..],tree) { return false; }
    if !collect_semantics(root[..],tree,plan,limit,out,total,0,view) { return false; }
    let doc = opc::read(book,"word/document.xml");
    let body = view_first(doc,"body");
    if body.len == 0 || !xml_dom::validate(doc) ||
       !word_story_query(book,"word/document.xml",body,"/body",query,tree,plan,limit,out,total,true,view) { return false; }
    if query.comments && !visit_comment_nodes(book,"","",limit,out,total,plan,tree) { return false; }
    return visit_word_stories(book,0,out,total,query,tree,plan,limit,view);
}

fn word_story_query(book: const opc::Book&, owner: const u8[:], src: const u8[:], path: const u8[:],
                    query: WordQuery&, tree: SelectorTree&, plan: const SelectorPlan&,
                    limit: i64, out: u8[>..]&, total: i64&, last: bool, view: SemanticView&) -> bool {
    var node: u8[>..] = [];
    let tag = named_base(path[1..]);
    if (tag == "body" && query.body) || (tag != "body" && query.stories) {
        if !word_story_node(book,owner,path,0,node) { return false; }
    } else { append_node_json(node,path,tag,tag,"",0); }
    if !selector_index(node[..],tree,0) { return false; }
    tree.nodes[1].last = if last { 1 } else { 0 };
    if !collect_semantics(node[..],tree,plan,limit,out,total,1,view) { return false; }
    if query.paragraphs || query.inlines || query.tables || query.rows || query.cells {
        var attrs = word_story_attrs(opc::read(book,owner));
        if !query_word_children(book,owner,src,path,query,tree,plan,limit,out,total,attrs,view) { return false; }
    }
    selector_reset(tree,1);
    return true;
}

recursive fn query_word_children(book: const opc::Book&, owner: const u8[:], src: const u8[:], path: const u8[:],
                                 query: WordQuery&, tree: SelectorTree&, plan: const SelectorPlan&,
                                 limit: i64, out: u8[>..]&, total: i64&, attrs: u8[>..]&, view: SemanticView&) -> bool {
    let first = tree.nodes.len;
    if first > 129 { return false; }
    var cursor = view_cursor(src);
    var p = 0;
    var table = 0;
    var row = 0;
    var cell = 0;
    let owner_tag = view_tag(src);
    var last_p = 0;
    var last_table = 0;
    var last_row = 0;
    var last_cell = 0;
    if query.last {
        var scan = view_cursor(src);
        loop {
            let item = view_next(scan);
            if item.len == 0 { break; }
            if !word_fragment(item,attrs[..]) { continue; }
            let tag = view_tag(item);
            if tag == "p" { last_p = scan.pos; }
            if tag == "tbl" { last_table = scan.pos; }
            if tag == "tr" { last_row = scan.pos; }
            if tag == "tc" { last_cell = scan.pos; }
        }
    }
    loop {
        let item = view_next(cursor);
        if item.len == 0 { break; }
        let tag = view_tag(item);
        if (owner_tag == "tbl" && tag != "tr") || (owner_tag == "tr" && tag != "tc") ||
           (owner_tag != "tbl" && owner_tag != "tr" && tag != "p" && tag != "tbl") { continue; }
        if !word_fragment(item,attrs[..]) { continue; }
        var index = 0;
        var last = 0;
        if tag == "p" { p++; index = p; last = last_p; }
        else if tag == "tbl" { table++; index = table; last = last_table; }
        else if tag == "tr" { row++; index = row; last = last_row; }
        else { cell++; index = cell; last = last_cell; }
        var target: u8[..4096] = "";
        format(target,path,"/",tag,"[",index,"]");
        if !word_query_block(book,owner,item,target[..],tag,query,tree,plan,limit,out,total,attrs[..],cursor.pos == last,view) {
            return false;
        }
        if tag != "p" {
            if tag == "tc" && query.cells { query.position++; }
            let prefix = inherit_word_attrs(attrs,item);
            let previous = query.position;
            let size = query.grid.len;
            if tag == "tbl" && query.cells {
                if !read_word_grid(item,attrs,query.grid) { return false; }
                query.position = size;
            }
            if !query_word_children(book,owner,item,target[..],query,tree,plan,limit,out,total,attrs,view) { return false; }
            if tag == "tbl" && query.cells {
                query.position = previous;
                while query.grid.len > size { query.grid.pop(); }
            }
            restore_word_attrs(attrs,prefix);
        }
        selector_reset(tree,first);
    }
    return true;
}

fn word_query_block(book: const opc::Book&, owner: const u8[:], src: const u8[:], path: const u8[:],
                    tag: const u8[:], query: const WordQuery&, tree: SelectorTree&, plan: const SelectorPlan&,
                    limit: i64, out: u8[>..]&, total: i64&, attrs: const u8[:], last: bool, view: SemanticView&) -> bool {
    var text: u8[>..] = [];
    var node: u8[>..] = [];
    if tag == "p" {
        if !query.paragraphs && !query.inlines { return true; }
        if !word_paragraph_node(book,owner,src,path,"",if query.inlines { 2 } else { 0 },text,node,attrs) { return false; }
    } else {
        var info: u8[>..] = [];
        var count = 0;
        let kind = if tag == "tbl" { "table" } else if tag == "tr" { "table-row" } else { "table-cell" };
        if (tag == "tbl" && query.tables) || (tag == "tr" && query.rows) || (tag == "tc" && query.cells) {
            if !word_table_content(book,owner,src,path,-1,text,info,attrs,count) { return false; }
            if tag == "tc" {
                if query.position >= query.grid.len { return false; }
                word_cell_format(query.grid[..],query.position,path,info);
            }
        }
        append_node_json(node,path,tag,kind,text[..],count,"",info[..]);
    }
    let first = tree.nodes.len;
    if !selector_index(node[..],tree,first-1) { return false; }
    tree.nodes[first].last = if last { 1 } else { 0 };
    if !collect_semantics(node[..],tree,plan,limit,out,total,first,view) { return false; }
    return true;
}
