// Strict syntax for expressions introduced by the reporting API. The workbook
// evaluator also reads legacy files and can recover from incomplete tokens.
// Never publish the unevaluated suffix of a proposed formula to a spreadsheet.
namespace report_input;
import std;
import koffice_formula;

fn number(text: const u8[:]) -> bool {
    if text.len == 0 || text.len > 256 || trim(text) != text { return false; }
    let value, ok = formula::parse_f64_strict(text);
    if !ok { return false; }
    if value == 0.0 {
        for ch in text {
            if ch == 'e' || ch == 'E' { break; }
            if ch >= '1' && ch <= '9' { return false; }
        }
    }
    return true;
}

fn skip(s: const u8[:], i: i64&) {
    while i < s.len && s[i] == ' ' { i++; }
}

fn name_end(s: const u8[:], i: i64&) {
    while i < s.len && (ascii::is_alnum(s[i]) || s[i] == '_' || s[i] == '$') { i++; }
}

fn aggregate(name: const u8[:]) -> bool {
    return name == "SUM" || name == "MIN" || name == "MAX" || name == "AVERAGE" ||
        name == "COUNT" || name == "COUNTA" || name == "PRODUCT";
}

fn allowed(name: const u8[:], args: i64) -> bool {
    if aggregate(name) { return args > 0; }
    if name == "IF" { return args == 2 || args == 3; }
    if name == "ROUND" || name == "ROUNDUP" || name == "ROUNDDOWN" || name == "MOD" ||
        name == "POWER" || name == "IFERROR" { return args == 2; }
    return args == 1 && (name == "ABS" || name == "INT" || name == "SQRT" || name == "LEN");
}

// Return the number of expanded values consumed by one function argument.
// Bounds mirror eval_function's argument and range buffers.
recursive fn expression_part(s: const u8[:], i: i64&, depth: i64, range_ok: bool) -> i64 {
    if depth > 32 { return 0; }
    var comparison = false;
    var first = true;
    loop {
        skip(s,i);
        let start = i;
        while i < s.len && (s[i] == '+' || s[i] == '-') { i++; skip(s,i); }
        if i >= s.len { return 0; }
        let at = i;
        if s[i] == '(' {
            i++;
            if expression_part(s,i,depth+1,false) != 1 || i >= s.len || s[i] != ')' { return 0; }
            i++;
        } else if s[i] == '"' {
            i++;
            loop {
                if i >= s.len { return 0; }
                i++;
                if s[i-1] != '"' { continue; }
                if i >= s.len || s[i] != '"' { break; }
                i++;
            }
        } else if (s[i] >= '0' && s[i] <= '9') || s[i] == '.' {
            while i < s.len && ((s[i] >= '0' && s[i] <= '9') || s[i] == '.') { i++; }
            if !number(s[at..i]) { return 0; }
        } else {
            if s[i] == '\'' {
                i++;
                while i < s.len && s[i] != '\'' {
                    if contains("[]!,()\"",s[i]) { return 0; }
                    i++;
                }
                if i == at+1 || i+1 >= s.len || s[i+1] != '!' { return 0; }
                i++;
            } else { name_end(s,i); }
            if at == i { return 0; }
            var name: u8[..256] = "";
            for ch in s[at..i] {
                name.push(if ch >= 'a' && ch <= 'z' { ch - 32 } else { ch });
            }
            if i < s.len && s[i] == '(' {
                i++;
                var count = 0;
                var values = 0;
                loop {
                    let width = expression_part(s,i,depth+1,aggregate(name[..]));
                    count++;
                    values += width;
                    if width == 0 || values > 256 || count > 32 || i >= s.len { return 0; }
                    let stop = s[i];
                    i++;
                    if stop == ')' { break; }
                    if stop != ',' { return 0; }
                }
                if !allowed(name[..],count) { return 0; }
            } else if (i < s.len && s[i] == '!') || (name[..] != "TRUE" && name[..] != "FALSE") {
                var cell = at;
                if i < s.len && s[i] == '!' { i++; cell = i; name_end(s,i); }
                let r0,c0,ok = formula::parse_a1(s[cell..i]);
                if !ok { return 0; }
                if i < s.len && s[i] == ':' {
                    if !range_ok || !first || at != start { return 0; }
                    i++;
                    let next = i;
                    name_end(s,i);
                    let r1,c1,valid = formula::parse_a1(s[next..i]);
                    if !valid { return 0; }
                    skip(s,i);
                    if i >= s.len || (s[i] != ',' && s[i] != ')') { return 0; }
                    return (max(r0,r1)-min(r0,r1)+1) * (max(c0,c1)-min(c0,c1)+1);
                }
            }
        }
        first = false;
        skip(s,i);
        if i < s.len && s[i] == '%' { i++; skip(s,i); }
        if i >= s.len || s[i] == ')' || s[i] == ',' { return 1; }
        let op = s[i];
        i++;
        if contains("+-*/^&",op) { continue; }
        if comparison || !contains("=<>",op) { return 0; }
        comparison = true;
        if i < s.len && ((op != '=' && s[i] == '=') || (op == '<' && s[i] == '>')) { i++; }
    }
}

fn expression(text: const u8[:]) -> bool {
    if text.len <= 1 || text.len > 256 || text[0] != '=' { return false; }
    for ch in text { if ch < 32 || ch == 127 { return false; } }
    var i = 1;
    return expression_part(text,i,0,false) == 1 && i == text.len;
}
