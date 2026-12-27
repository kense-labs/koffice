// A worksheet has ordered row subtrees followed by independent annotations,
// filters and drawings. Retain the workbook and worksheet for ancestor tests,
// but release each row as soon as its matches have been counted.
namespace ooxml;
import std;
import koffice_opc;
import koffice_formula;
import .selector_nodes;

fn query_workbook(book: const opc::Book&, sheets: const SheetList&, selector: const u8[:],
                  limit: i64, out: u8[>..]&, total: i64&) -> bool {
    var plan = SelectorPlan { .. };
    if !selector_plan(selector,plan) { return false; }
    var view = SemanticView { .. };
    return read_workbook(book,sheets,plan,limit,out,total,view);
}

fn read_workbook(book: const opc::Book&, sheets: const SheetList&, plan: const SelectorPlan&,
                 limit: i64, out: u8[>..]&, total: i64&, view: SemanticView&) -> bool {
    var tree = SelectorTree { .. };
    var workbook = false;
    var sheet = view.mode == OUTLINE_VIEW;
    var rows = view.mode > 0;
    for term in plan.chain {
        let raw = plan.text[term.start..term.end];
        var n = 0;
        while n < raw.len && raw[n] != '[' && raw[n] != ':' { n++; }
        let key = trim(raw[..n]);
        if sheet_equal(key,"workbook") { workbook = true; }
        if sheet_equal(key,"worksheet") || sheet_equal(key,"sheet") { sheet = true; }
        // Column letters are selectors for materialized cells, too.
        if key.len <= 3 || sheet_equal(key,"cell") || sheet_equal(key,"comment") ||
           sheet_equal(key,"note-comment") || sheet_equal(key,"hyperlink") { rows = true; }
    }
    var node: u8[>..] = [];
    if workbook {
        if !get_node_json(book,"/",0,node) { return false; }
    } else { append_node_json(node,"/","workbook","workbook","",0); }
    if !selector_index(node[..],tree) { return false; }
    if !collect_semantics(node[..],tree,plan,limit,out,total,0,view) { return false; }
    var pool: u8[>..] = [];
    var starts: i64[>..] = [];
    var lengths: i64[>..] = [];
    if sheet || rows { parse_shared_strings(book,pool,starts,lengths); }
    for i in sheets.items.len {
        selector_reset(tree,1);
        var text: u8[>..] = [];
        node.clear();
        if sheet {
            if !worksheet_node(book,sheets,i,0,pool[..],starts[..],lengths[..],text,node) { return false; }
        } else { append_node_json(node,str("/",sheet_name(sheets,i)),"sheet","worksheet","",0); }
        if !selector_index(node[..],tree,0) { return false; }
        tree.nodes[1].last = if i+1 == sheets.items.len { 1 } else { 0 };
        if !collect_semantics(node[..],tree,plan,limit,out,total,1,view) { return false; }
        text.clear();
        let depth = if view.mode == OUTLINE_VIEW { 1 } else if view.mode == TEXT_VIEW { 2 } else { 6 };
        if !visit_worksheet(book,sheets,i,depth,pool[..],starts[..],lengths[..],text,out,0,plan,tree,limit,total,rows,view) { return false; }
    }
    if view.mode == TEXT_VIEW || view.mode == OUTLINE_VIEW { return true; }
    var names = NamedRanges { .. };
    if read_named_ranges(book,sheets,names).len > 0 { return false; }
    if names.items.len > 0 {
        selector_reset(tree,1);
        node.clear();
        named_collection(names,sheets,1,node);
        if !selector_index(node[..],tree,0) { return false; }
        if !collect_semantics(node[..],tree,plan,limit,out,total,1,view) { return false; }
    }
    return true;
}

fn column_request(segment: const u8[:], area: CellRect&, column: u8[>..]&) -> bool {
    if !starts_with(segment,"col[") || !ends_with(segment,"]") || segment.len < 6 { return false; }
    let key = segment[4..segment.len-1];
    if named_digits(key) {
        let n = conditional_uint(key,16384);
        if n < 1 { return false; }
        area.left = n-1;
    } else {
        let _,c,ok = formula::parse_a1(str(key,"1")[..]);
        if !ok { return false; }
        area.left = c;
    }
    col_to_letters(area.left,column);
    if !named_digits(key) && !sheet_equal(key,column[..]) { return false; }
    area.bottom = 1048575;
    area.right = area.left;
    return true;
}
