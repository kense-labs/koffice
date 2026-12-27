// Reuse the semantic node stream in get order. A consumer can keep a parent
// and rewind each page or row after counting matches, even for a small limit.
namespace ooxml;
import std;
import json;
import koffice_formula;
import .tables_selector;
import .selector_filters;

struct SelectorNode {
    parent: i64 = -1,
    depth: i64 = 0,
    last: i64 = -1,
    start: i64 = 0,
    end: i64 = 0,
    children: i64 = 0,
    tail: i64 = 0,
    fields: i64 = 0,
    pool: i64 = 0,
    head: i64 = -1,
    after: i64 = 0,
}

struct SelectorField {
    key: i64 = 0,
    value: i64 = 0,
    end: i64 = 0,
    next: i64 = -1,
    property: bool = false,
}

root struct SelectorTree {
    nodes: SelectorNode[>..] = [],
    fields: SelectorField[>..] = [],
    pool: u8[>..] = [],
}

struct SelectorTerm {
    start: i64,
    end: i64,
}

struct SelectorBranch {
    prefix: SelectorTerm,
    first: i64,
    end: i64,
}

root struct SelectorPlan {
    text: u8[>..] = [],
    chain: SelectorTerm[>..] = [],
    branches: SelectorBranch[>..] = [],
}

fn selector_plan(selector: const u8[:], plan: SelectorPlan&) -> bool {
    if !valid_sheet_selector(selector) { return false; }
    plan.text.clear();
    plan.chain.clear();
    plan.branches.clear();
    var cursor = 0;
    while cursor < selector.len {
        let end = selector_separator(selector,cursor,',');
        if end < 0 { return false; }
        let branch = trim(selector[cursor..end]);
        cursor = end+1;
        let bang = find(branch,"!");
        var offset = 0;
        let start = plan.text.len;
        let first = plan.chain.len;
        if bang > 0 && trim(branch[bang+1..]).len > 0 { offset = bang+1; }
        else if starts_with(branch,"/") { offset = find(branch[1..],"/")+2; }
        if offset > 1 {
            var prefix = trim(branch[..offset-1]);
            if starts_with(prefix,"/") { prefix = prefix[1..]; }
            if ends_with(prefix,"/") { prefix = prefix[..prefix.len-1]; }
            format(plan.text,"/",prefix,"/");
        }
        let scope = SelectorTerm { start:start, end:plan.text.len };
        while offset < branch.len {
            let at = selector_separator(branch,offset,'>');
            if at < 0 { return false; }
            let from = plan.text.len;
            plan.text.append(trim(branch[offset..at]));
            plan.chain.push(SelectorTerm { start:from, end:plan.text.len });
            offset = at+1;
        }
        plan.branches.push(SelectorBranch { prefix:scope, first:first, end:plan.chain.len });
    }
    return true;
}

fn selector_field(r: json::Reader&, tree: SelectorTree&, index: i64, key: const u8[:], property: bool) {
    if json::peek(r) != '"' { json::skip(r); return; }
    var decoded: u8[>..] = [];
    let value = json::read_string(r,decoded);
    let start = tree.pool.len;
    tree.pool.append(key);
    let offset = tree.pool.len;
    tree.pool.append(value);
    let field = SelectorField { key:start, value:offset, end:tree.pool.len, next:tree.nodes[index].head, property:property };
    tree.nodes[index].head = tree.fields.len;
    tree.fields.push(field);
}

recursive fn selector_read(r: json::Reader&, tree: SelectorTree&, parent: i64, depth: i64) {
    if depth > 128 || json::peek(r) != '{' { json::fail(r,"expected semantic node"); return; }
    let index = tree.nodes.len;
    tree.nodes.push(SelectorNode { parent:parent, depth:depth, start:r.pos, fields:tree.fields.len, pool:tree.pool.len, .. });
    var previous = r.pos;
    json::each_member(r) { key =>
        if key == "children" {
            tree.nodes[index].children = previous;
            json::each_element(r) { selector_read(r,tree,index,depth+1); }
            tree.nodes[index].tail = r.pos;
        } else if key == "format" {
            json::each_member(r) { name => selector_field(r,tree,index,name,true); }
        } else { selector_field(r,tree,index,key,false); }
        previous = r.pos;
    }
    tree.nodes[index].after = tree.nodes.len;
    tree.nodes[index].end = r.pos;
}

fn selector_reset(tree: SelectorTree&, first: i64) {
    if first < 0 || first >= tree.nodes.len { return; }
    let node = tree.nodes[first];
    tree.pool.resize(node.pool,0);
    tree.fields.resize(node.fields,SelectorField { .. });
    tree.nodes.resize(first,SelectorNode { .. });
}

fn selector_index(src: const u8[:], tree: SelectorTree&, parent: i64 = -1) -> bool {
    if parent >= tree.nodes.len { return false; }
    let first = tree.nodes.len;
    var r = json::reader(src);
    selector_read(r,tree,parent,0);
    if json::finish(r) { return true; }
    selector_reset(tree,first);
    return false;
}

fn selector_get(tree: const SelectorTree&, index: i64, name: const u8[:], property: bool = false) -> const u8[:] {
    var i = tree.nodes[index].head;
    while i >= 0 {
        let field = tree.fields[i];
        if field.property == property && sheet_equal(name,tree.pool[field.key..field.value]) {
            return tree.pool[field.value..field.end];
        }
        i = field.next;
    }
    return "";
}

fn selector_tag(tree: const SelectorTree&, index: i64, key: const u8[:]) -> bool {
    let tag = selector_get(tree,index,"tag");
    let kind = selector_get(tree,index,"type");
    if sheet_equal(key,"paragraph") || sheet_equal(key,"p") { return kind == "paragraph"; }
    if sheet_equal(key,"run") || sheet_equal(key,"r") { return kind == "run"; }
    if sheet_equal(key,"table") || sheet_equal(key,"tbl") { return kind == "table"; }
    if sheet_equal(key,"range") { return kind == "range"; }
    if sheet_equal(key,"row") { return kind == "row" || kind == "table-row"; }
    if sheet_equal(key,"cell") { return kind == "cell" || kind == "table-cell"; }
    if sheet_equal(key,"column") || sheet_equal(key,"col") { return kind == "column"; }
    if sheet_equal(key,"sheet") || sheet_equal(key,"worksheet") { return kind == "worksheet"; }
    if sheet_equal(key,"textbox") || sheet_equal(key,"shape") { return kind == "shape" || kind == "placeholder"; }
    if sheet_equal(key,"title") {
        return (kind == "shape" || kind == "placeholder") && selector_get(tree,index,"title",true) == "true";
    }
    if sheet_equal(key,"placeholder") { return kind == "placeholder"; }
    if sheet_equal(key,"pic") || sheet_equal(key,"image") || sheet_equal(key,"img") { return kind == "picture"; }
    if sheet_equal(key,"connection") { return kind == "connector"; }
    if sheet_equal(key,"note-comment") { return kind == "comment"; }
    if sheet_equal(key,"validation") || sheet_equal(key,"data-validation") || sheet_equal(key,"dataValidation") {
        return kind == "data-validation";
    }
    if sheet_equal(key,"namedRange") || sheet_equal(key,"named-range") ||
       sheet_equal(key,"definedName") || sheet_equal(key,"defined-name") { return kind == "named-range"; }
    if sheet_equal(key,"namedRanges") || sheet_equal(key,"named-range-list") ||
       sheet_equal(key,"definedNames") { return kind == "named-range-collection"; }
    if sheet_equal(key,"freeze") || sheet_equal(key,"frozenPane") || sheet_equal(key,"frozen-pane") {
        return kind == "frozen-pane";
    }
    return sheet_equal(tag,key) || (kind == "cell" && sheet_equal(key,selector_get(tree,index,"column",true)));
}

fn selector_match(tree: const SelectorTree&, plan: const SelectorPlan&, index: i64) -> bool {
    let path = selector_get(tree,index,"path");
    for branch in plan.branches {
        let prefix = plan.text[branch.prefix.start..branch.prefix.end];
        if prefix.len > 0 && (prefix.len > path.len || !sheet_equal(path[..prefix.len],prefix)) { continue; }
        var current = index;
        var i = branch.end;
        var matched = i > branch.first;
        while i > branch.first {
            i--;
            let term = plan.chain[i];
            if current < 0 || !selector_term(tree,current,plan.text[term.start..term.end]) { matched = false; break; }
            current = tree.nodes[current].parent;
        }
        if matched { return true; }
    }
    return false;
}

fn selector_collect(src: const u8[:], tree: const SelectorTree&, plan: const SelectorPlan&, limit: i64,
                    out: u8[>..]&, total: i64&, first: i64 = 0) {
    for i in first..tree.nodes.len {
        if !selector_match(tree,plan,i) { continue; }
        total++;
        if total > limit { continue; }
        let item = tree.nodes[i];
        if out.len > 0 { out.push(','); }
        if item.children > 0 {
            out.append(src[item.start..item.children]);
            out.append(src[item.tail..item.end]);
        } else { out.append(src[item.start..item.end]); }
    }
}
