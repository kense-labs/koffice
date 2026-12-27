// The same sort state drives worksheet reads, order edits and replay.
namespace ooxml;
import std;
import encoding.xml;
import koffice_xml;
import koffice_formula;

struct SortKey {
    col: i64,
    asc: bool,
}

struct SortPlan {
    keys: SortKey[..64] = [],
    header: bool = false,
    sensitive: bool = false,
    top: i64 = 1048576,
    left: i64 = 16384,
    bottom: i64 = -1,
    right: i64 = -1,
}

fn parse_sort_range(s: const u8[:], plan: SortPlan&) -> bool {
    let sep = find(s, ":");
    if sep < 0 {
        let row,col,valid = formula::parse_a1(s);
        if !valid { return false; }
        plan.top = row; plan.bottom = row; plan.left = col; plan.right = col;
        return true;
    }
    if sep == 0 { return false; }
    let r,c,ok = formula::parse_a1(s[..sep]);
    let end,last,valid = formula::parse_a1(s[sep+1..]);
    if !ok || !valid || end < r || last < c { return false; }
    plan.top = r; plan.left = c; plan.bottom = end; plan.right = last;
    return true;
}

fn sort_attributes(fragment: const u8[:], allowed: const u8[:]) -> bool {
    var parser = xml::parser_new(fragment);
    let tok = xml::next_token(parser);
    let attrs = fragment[tok.data_start..tok.data_start+tok.data_len];
    var pos = 0;
    var key: u8[>..] = [];
    var value: u8[>..] = [];
    while xml::next_attr(attrs,pos,key,value) {
        if key[..] == "ref" { continue; }
        if key[..] != allowed || (value[..] != "1" && value[..] != "0" && value[..] != "true" && value[..] != "false") { return false; }
    }
    return true;
}

fn read_sort_state(state: const u8[:], plan: SortPlan&) -> bool {
    if !sort_attributes(state,"caseSensitive") || !parse_sort_range(element_attr(state,"ref")[..],plan) { return false; }
    let cs = element_attr(state,"caseSensitive");
    plan.sensitive = cs[..] == "1" || cs[..] == "true";
    var keys: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(state,"sortCondition",2,keys) || keys.len == 0 || keys.len > 64 { return false; }
    var pos = find(state,">")+1;
    for span,i in keys {
        if trim(state[pos..span.start]).len > 0 || span.inner_end > span.inner_start { return false; }
        pos = span.end;
        let item = state[span.start..span.end];
        var k = SortPlan { .. };
        if !sort_attributes(item,"descending") || !parse_sort_range(element_attr(item,"ref")[..],k) ||
           k.left != k.right || k.left < plan.left || k.left > plan.right || k.bottom != plan.bottom { return false; }
        if i == 0 { plan.header = k.top == plan.top+1; }
        if k.top != plan.top + (if plan.header { 1 } else { 0 }) { return false; }
        let desc = element_attr(item,"descending");
        for prior in plan.keys { if prior.col == k.left { return false; } }
        plan.keys.push(SortKey { col: k.left, asc: desc[..] != "1" && desc[..] != "true" });
    }
    return starts_with(trim(state[pos..]),"</");
}
