// Validate the shared DOCX, XLSX and PPTX selector syntax before matching. A well-formed
// selector for an unknown node kind is allowed to return an empty result.
namespace ooxml;
import std;
import .named_identity;

fn valid_sheet_selector(selector: const u8[:]) -> bool {
    var cursor = 0;
    if trim(selector).len == 0 { return false; }
    while cursor < selector.len {
        let end = selector_separator(selector,cursor,',');
        if end < 0 { return false; }
        let branch = trim(selector[cursor..end]);
        cursor = end+1;
        if branch.len == 0 || !selector_chain(branch) { return false; }
    }
    return true;
}

fn selector_chain(branch: const u8[:]) -> bool {
    let bang = find(branch,"!");
    var start = 0;
    if bang > 0 && trim(branch[bang+1..]).len > 0 { start = bang+1; }
    else if starts_with(branch,"/") {
        let slash = find(branch[1..],"/")+1;
        if slash > 1 && slash+1 < branch.len { start = slash+1; }
    }
    while start < branch.len {
        let end = selector_separator(branch,start,'>');
        if end < 0 || !selector_kind(trim(branch[start..end])) { return false; }
        start = end+1;
    }
    return true;
}

// The same scanner handles top-level commas, direct-child chains and
// closing delimiters. Quoted or escaped separators belong to the value.
fn selector_separator(src: const u8[:], from: i64, separator: u8) -> i64 {
    var quote: u8 = 0;
    var brackets = 0;
    var parens = 0;
    var i = from;
    while i < src.len {
        let ch = src[i];
        if ch == '\\' { i += 2; continue; }
        if quote != 0 {
            if ch == quote { quote = 0; }
        } else if ch == '"' || ch == '\'' { quote = ch; }
        else if ch == separator && brackets == 0 && parens == 0 { return i; }
        else if ch == '[' { brackets++; }
        else if ch == ']' { brackets--; }
        else if ch == '(' { parens++; }
        else if ch == ')' { parens--; }
        if brackets < 0 || parens < 0 { return -1; }
        i++;
    }
    if brackets != 0 || parens != 0 || quote != 0 || separator == ']' || separator == ')' { return -1; }
    return src.len;
}

fn selector_kind(src: const u8[:]) -> bool {
    var i = 0;
    while i < src.len {
        let ch = src[i];
        if !(ascii::is_digit(ch) || (ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') || ch == '_' || ch == '-') { break; }
        i++;
    }
    if i == 0 { return false; }
    while i < src.len {
        if is_space(src[i]) { i++; continue; }
        if src[i] == '[' {
            let end = selector_separator(src,i+1,']');
            if end < 0 { return false; }
            let filter = trim(src[i+1..end]);
            if named_digits(filter) {
                let n,ok = parse_int(filter);
                if !ok || n <= 0 { return false; }
            } else if !selector_predicate(filter,0) { return false; }
            i = end+1;
        } else if src[i] == ':' {
            i++;
            let start = i;
            var open = -1;
            if i+4 <= src.len && sheet_equal(src[i..i+4],"has(") { open = i+3; }
            if i+9 <= src.len && sheet_equal(src[i..i+9],"contains(") { open = i+8; }
            if open >= 0 {
                let end = selector_separator(src,open+1,')');
                if end < 0 || !selector_argument(src[open+1..end]) { return false; }
                i = end+1;
            } else {
                while i < src.len && !is_space(src[i]) && src[i] != '[' && src[i] != ':' { i++; }
                if i == start { return false; }
            }
        } else { return false; }
    }
    return true;
}

fn selector_argument(raw: const u8[:]) -> bool {
    let value = trim(raw);
    return value.len > 0 && value != "\"\"" && value != "''";
}

recursive fn selector_predicate(src: const u8[:], depth: i64) -> bool {
    if depth > 128 || !selector_argument(src) { return false; }
    let negated = src.len >= 5 && sheet_equal(src[..4],"not(");
    let open = if negated { 3 } else { 0 };
    if src[open] == '(' && selector_separator(src,open+1,')') == src.len-1 {
        return selector_predicate(trim(src[open+1..src.len-1]),depth+1);
    }
    var quote: u8 = 0;
    var parens = 0;
    var start = 0;
    var i = 0;
    var op = -1;
    var width = 1;
    while i < src.len {
        let ch = src[i];
        if quote != 0 {
            if ch == quote { quote = 0; }
        } else if ch == '"' || ch == '\'' { quote = ch; }
        else if ch == '(' { parens++; }
        else if ch == ')' { parens--; }
        else if parens == 0 {
            if i == 0 || is_space(src[i-1]) {
                let n = if i+3 <= src.len && sheet_equal(src[i..i+3],"and") { 3 }
                        else if i+2 <= src.len && sheet_equal(src[i..i+2],"or") { 2 } else { 0 };
                if n > 0 && (i+n == src.len || is_space(src[i+n])) {
                    if !selector_predicate(trim(src[start..i]),depth+1) { return false; }
                    start = i+n;
                    i = start;
                    continue;
                }
            }
            if op < 0 {
                let pair = (ch == '<' || ch == '>' || ch == '~' || ch == '!') && i+1 < src.len && src[i+1] == '=';
                if pair || ch == '=' || ch == '<' || ch == '>' {
                    op = i;
                    width = if pair { 2 } else { 1 };
                }
            }
        }
        i++;
    }
    if start > 0 { return selector_predicate(trim(src[start..]),depth+1); }
    return op < 0 || (selector_argument(src[..op]) && selector_argument(src[op+width..]));
}
