// Semantic predicates are evaluated only after the shared syntax check.
namespace ooxml;
import std;
import text.unicode;
import .named_chars;
import .named_identity;
import koffice_formula;
import .selector_nodes;
import .tables_selector;

fn selector_unquote(src: const u8[:]) -> const u8[:] {
    let raw = trim(src);
    if raw.len > 1 && (raw[0] == '"' || raw[0] == '\'') && raw[0] == raw[raw.len-1] { return raw[1..raw.len-1]; }
    return raw;
}

fn selector_value(tree: const SelectorTree&, index: i64, key: const u8[:]) -> const u8[:] {
    if sheet_equal(key,"text") || sheet_equal(key,"value") { return selector_get(tree,index,"text"); }
    if sheet_equal(key,"path") || sheet_equal(key,"style") { return selector_get(tree,index,key); }
    if sheet_equal(key,"type") {
        let value = selector_get(tree,index,"valueType",true);
        if value.len > 0 { return value; }
        let kind = selector_get(tree,index,"type");
        if kind == "data-validation" || kind == "conditional-formatting" {
            let name = selector_get(tree,index,"type",true);
            if name.len > 0 { return name; }
        }
        if kind == "table-cell" { return "TableCell"; }
        if kind == "table-row" { return "TableRow"; }
        if kind == "table-column" { return "TableColumn"; }
        if kind == "conditional-formatting" { return "ConditionalFormatting"; }
        if kind == "data-validation" { return "DataValidation"; }
        if kind == "named-range" { return "NamedRange"; }
        if kind == "named-range-collection" { return "NamedRangeCollection"; }
        if kind == "auto-filter" { return "AutoFilter"; }
        if kind == "filter-column" { return "FilterColumn"; }
        if kind == "filter-value" { return "FilterValue"; }
        if kind == "sort-state" { return "SortState"; }
        if kind == "sort-key" { return "SortKey"; }
        if kind == "frozen-pane" { return "FrozenPane"; }
        return kind;
    }
    return selector_get(tree,index,key,true);
}

fn selector_measure(src: const u8[:]) -> f64, bool {
    let value = trim(src);
    var n = 0;
    while n < value.len && (ascii::is_digit(value[n]) || value[n] == '.' || value[n] == '-' || value[n] == '+') { n++; }
    let amount,ok = formula::parse_f64_strict(value[..n]);
    if !ok { return 0.0,false; }
    let unit = trim(value[n..]);
    if unit.len == 0 || sheet_equal(unit,"pt") { return amount,true; }
    if sheet_equal(unit,"in") { return amount*72.0,true; }
    if sheet_equal(unit,"cm") { return amount*72.0/2.54,true; }
    if sheet_equal(unit,"mm") { return amount*72.0/25.4,true; }
    if sheet_equal(unit,"px") { return amount*72.0/96.0,true; }
    return 0.0,false;
}

fn selector_followed_by_cased(text: const u8[:], start: i64) -> bool {
    var pos = start;
    var cp: u32 = 0;
    var width = 0;
    while pos < text.len && unicode::decode_rune(text,pos,cp,width) {
        let kind = named_lookup(named_chars::SIGMA_CONTEXT[..],cp);
        if kind != 2 { return kind == 1; }
        pos += width;
    }
    return false;
}

fn selector_lower(text: const u8[:]) -> u8[>..] {
    var out: u8[>..] = [];
    let sigma = find(text,"Σ") >= 0;
    var prior_cased = false;
    var pos = 0;
    var rune: u32 = 0;
    var width = 0;
    while pos < text.len {
        if !unicode::decode_rune(text,pos,rune,width) { return formula::lower_ascii(text); }
        let cp = rune as i64;
        pos += width;
        if cp < 128 { out.push(formula::ascii_lower_byte(text[pos-1])); }
        else if cp == 0x130 { out.append("i̇"); }
        else if cp == 0x3a3 && prior_cased && !selector_followed_by_cased(text,pos) { out.append("ς"); }
        else {
            let delta = named_lookup(named_chars::LOWER[..],cp);
            if !unicode::encode_rune((cp+delta) as! u32,out) { return formula::lower_ascii(text); }
        }
        if sigma {
            let kind = named_lookup(named_chars::SIGMA_CONTEXT[..],cp);
            if kind != 2 { prior_cased = kind == 1; }
        }
    }
    return out;
}

fn selector_contains(text: const u8[:], needle: const u8[:]) -> bool {
    return find(selector_lower(text)[..],selector_lower(needle)[..]) >= 0;
}

fn selector_equal(left: const u8[:], right: const u8[:]) -> bool {
    var i = 0;
    var j = 0;
    while i < left.len && left[i] == '#' { i++; }
    while j < right.len && right[j] == '#' { j++; }
    return sheet_equal(left[i..],right[j..]);
}

fn selector_test(tree: const SelectorTree&, index: i64, raw: const u8[:]) -> bool {
    let operators: const u8[:][7] = [">=","<=","!=","~=","=",">","<"];
    for op in operators {
        var quote: u8 = 0;
        for ch,i in raw {
            if quote != 0 {
                if ch == quote { quote = 0; }
                continue;
            }
            if ch == '"' || ch == '\'' { quote = ch; continue; }
            if !starts_with(raw[i..],op) { continue; }
            let end = if op == "!=" && i > 0 && raw[i-1] == '\\' { i-1 } else { i };
            let actual = selector_value(tree,index,selector_unquote(raw[..end]));
            let expected = selector_unquote(raw[i+op.len..]);
            if op == "!=" { return !selector_equal(actual,expected); }
            if actual.len == 0 { return false; }
            if op == "=" { return selector_equal(actual,expected); }
            if op == "~=" { return selector_contains(actual,expected); }
            let a,ok = selector_measure(actual);
            let b,valid = selector_measure(expected);
            if !ok || !valid { return false; }
            if op == ">=" { return a >= b; }
            if op == "<=" { return a <= b; }
            return if op == ">" { a > b } else { a < b };
        }
    }
    let actual = selector_value(tree,index,selector_unquote(raw));
    return actual.len > 0 && actual != "false";
}

recursive fn selector_expression(tree: const SelectorTree&, index: i64, raw: const u8[:], depth: i64) -> bool {
    if depth > 128 || raw.len == 0 { return false; }
    if raw[0] == '(' && selector_separator(raw,1,')') == raw.len-1 {
        return selector_expression(tree,index,trim(raw[1..raw.len-1]),depth+1);
    }
    let words: const u8[:][2] = ["or","and"];
    for word in words {
        var start = 0;
        var quote: u8 = 0;
        var parens = 0;
        for ch,i in raw {
            if quote != 0 {
                if ch == quote { quote = 0; }
                continue;
            }
            if ch == '"' || ch == '\'' { quote = ch; continue; }
            if ch == '(' { parens++; }
            if ch == ')' { parens--; }
            let end = i+word.len;
            if parens > 0 || i == 0 || end >= raw.len || !is_space(raw[i-1]) || !is_space(raw[end]) ||
               !sheet_equal(raw[i..end],word) { continue; }
            let yes = selector_expression(tree,index,trim(raw[start..i]),depth+1);
            if yes == (word == "or") { return yes; }
            start = end;
        }
        if start > 0 { return selector_expression(tree,index,trim(raw[start..]),depth+1); }
    }
    if raw.len >= 5 && sheet_equal(raw[..4],"not(") && selector_separator(raw,4,')') == raw.len-1 {
        return !selector_expression(tree,index,trim(raw[4..raw.len-1]),depth+1);
    }
    return selector_test(tree,index,raw);
}

fn selector_last(tree: const SelectorTree&, index: i64, key: const u8[:]) -> bool {
    let node = tree.nodes[index];
    if node.last >= 0 { return node.last > 0; }
    var i = node.after;
    while i < tree.nodes.len && tree.nodes[i].parent == node.parent {
        if selector_tag(tree,i,key) { return false; }
        i = tree.nodes[i].after;
    }
    return true;
}

fn selector_term(tree: const SelectorTree&, index: i64, src: const u8[:]) -> bool {
    var i = 0;
    while i < src.len && src[i] != '[' && src[i] != ':' { i++; }
    let kind = trim(src[..i]);
    if !selector_tag(tree,index,kind) { return false; }
    var position = 0;
    while i < src.len {
        if is_space(src[i]) { i++; continue; }
        if src[i] == '[' {
            let end = selector_separator(src,i+1,']');
            if end < 0 { return false; }
            let raw = trim(src[i+1..end]);
            if named_digits(raw) {
                let n,ok = parse_int(raw);
                if !ok { return false; }
                position = n;
            } else if raw == "last()" {
                if !selector_last(tree,index,kind) { return false; }
            } else if !selector_expression(tree,index,raw,0) { return false; }
            i = end+1;
            continue;
        }
        if src[i] != ':' { return false; }
        i++;
        let begin = i;
        while i < src.len && src[i] != '(' && src[i] != '[' && src[i] != ':' && !is_space(src[i]) { i++; }
        let name = src[begin..i];
        let text = selector_get(tree,index,"text");
        if i < src.len && src[i] == '(' {
            let end = selector_separator(src,i+1,')');
            if end < 0 { return false; }
            let arg = selector_unquote(src[i+1..end]);
            if sheet_equal(name,"has") {
                if selector_value(tree,index,arg).len == 0 { return false; }
            } else if !sheet_equal(name,"contains") || !selector_contains(text,arg) { return false; }
            i = end+1;
        } else if sheet_equal(name,"empty") {
            if trim(text).len > 0 { return false; }
        } else if sheet_equal(name,"text") {
            if trim(text).len == 0 { return false; }
        } else if sheet_equal(name,"no-alt") {
            if trim(selector_value(tree,index,"alt")).len > 0 { return false; }
        } else if !selector_contains(text,name) { return false; }
    }
    if position == 0 { return true; }
    let path = selector_get(tree,index,"path");
    let segment = path[rfind(path,"/")+1..];
    let at = rfind(segment,"[");
    if at < 0 || !ends_with(segment,"]") { return false; }
    let n,ok = parse_int(segment[at+1..segment.len-1]);
    return ok && position == n;
}
