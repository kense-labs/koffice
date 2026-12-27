// Syntax-only validation. Import must inspect every branch, including unselected
// IF arguments, without evaluating a formula or looking up any workbook data.
namespace formula;
import std;
import text.unicode;
import .eval;
import .types;
import .structured;
import .array_constants;

struct Syntax {
    pos: i64 = 0,
    offset: i64 = 0,
    character: i64 = 0,
    reason: u8[..128] = "",
}

struct Operand {
    depth: i64 = 1,
    reference: bool = false,
    axis: i64 = 0,
    requires_range: bool = false,
}

const CELL_AXIS: i64 = 1;
const COLUMN_AXIS: i64 = 2;
const ROW_AXIS: i64 = 3;

fn syntax_error(s: Syntax&, at: i64, reason: const u8[:]) -> bool {
    if s.reason.len == 0 { s.offset = at; s.reason.append(reason); }
    return false;
}

fn check_syntax(src: const u8[:], s: Syntax&) -> bool {
    if !unicode::valid_utf8(src) { return syntax_error(s,0,"Expected UTF-8."); }
    var count = 0;
    for ch,i in src {
        if ch < 128 || ch >= 192 { count++; }
        if ch < 32 || ch == 127 || (ch == 194 && src[i+1] < 160) {
            syntax_error(s,i,"Formula contains an unsupported control character.");
            break;
        }
    }
    if count == 0 || count > 8192 { syntax_error(s,src.len,"Formula must contain 1-8192 characters."); }
    var value = Operand { .. };
    if s.reason.len == 0 && expression(src,s,0,true,1,value) {
        if s.pos == src.len { return true; }
        syntax_error(s,s.pos,"Unexpected token after the expression.");
    }
    for ch in src[..s.offset] { if ch < 128 || ch >= 192 { s.character++; } }
    return false;
}

fn spaces(src: const u8[:], s: Syntax&) {
    while s.pos < src.len && src[s.pos] == ' ' { s.pos++; }
}

fn name_start(ch: u8) -> bool {
    return ascii::is_alpha(ch) || ch == '_' || ch == '?' || ch == '\\' || ch >= 128;
}

fn quoted_token(src: const u8[:], s: Syntax&, quote: u8) -> bool {
    s.pos++;
    while s.pos < src.len {
        let ch = src[s.pos];
        s.pos++;
        if ch != quote { continue; }
        if s.pos == src.len || src[s.pos] != quote { return true; }
        s.pos++;
    }
    return syntax_error(s,s.pos,if quote == '"' { "String literal is not closed." } else { "Worksheet name is not closed." });
}

fn digits(src: const u8[:], s: Syntax&) -> i64 {
    let start = s.pos;
    while s.pos < src.len && ascii::is_digit(src[s.pos]) { s.pos++; }
    return s.pos-start;
}

fn numeric_atom(src: const u8[:], s: Syntax&, value: Operand&) -> bool {
    let start = s.pos;
    var n = digits(src,s);
    if s.pos < src.len && src[s.pos] == '.' {
        s.pos++;
        n += digits(src,s);
    }
    if n == 0 { return syntax_error(s,start,"Expected a number."); }
    if s.pos < src.len && (src[s.pos] == 'e' || src[s.pos] == 'E') {
        let exp = s.pos;
        s.pos++;
        if s.pos < src.len && (src[s.pos] == '-' || src[s.pos] == '+') { s.pos++; }
        if digits(src,s) == 0 { return syntax_error(s,exp,"Numeric exponent has no digits."); }
    }
    let row,ok = parse_int(src[start..s.pos]);
    if ok && row > 0 && row <= MAX_ROWS { value.axis = ROW_AXIS; }
    return true;
}

fn identifier(src: const u8[:], s: Syntax&) {
    while s.pos < src.len {
        let ch = src[s.pos];
        if !name_start(ch) && !ascii::is_digit(ch) && ch != '.' && ch != '$' { break; }
        s.pos++;
    }
}

fn reference_atom(src: const u8[:], s: Syntax&, start: i64, qualified: bool, value: Operand&) -> bool {
    let word = src[start..s.pos];
    if word.len == 0 { return syntax_error(s,start,"Worksheet qualifier must be followed by a reference or name."); }
    let lower = lower_ascii(word);
    if !qualified && (lower[..] == "true" || lower[..] == "false") { return true; }
    let first = if word[0] == '$' { 1 } else { 0 };
    var i = first;
    while i < word.len && ascii::is_alpha(word[i]) { i++; }
    let letters = i-first;
    let column = str(word[..i],"1");
    let _,_,valid_col = parse_a1(column[..]);
    if i < word.len && word[i] == '$' { i++; }
    let row_start = i;
    while i < word.len && ascii::is_digit(word[i]) { i++; }
    value.reference = true;
    if i == word.len && letters <= 3 && i > row_start {
        let row,ok = parse_int(word[row_start..]);
        if letters > 0 && !valid_col { return syntax_error(s,start+first,"Cell reference column is outside A:XFD."); }
        if !ok || row < 1 || row > MAX_ROWS { return syntax_error(s,start+row_start,"Cell reference row is outside 1:1048576."); }
        if letters == 0 { value.axis = ROW_AXIS; value.requires_range = true; }
        else { value.axis = CELL_AXIS; }
    } else if letters+first == word.len && valid_col {
        value.axis = COLUMN_AXIS;
        value.requires_range = first == 1;
    } else if contains(word,'$') || !name_start(word[0]) {
        return syntax_error(s,start,"Invalid cell reference.");
    }
    return true;
}

recursive fn arguments(src: const u8[:], s: Syntax&, level: i64, value: Operand&) -> bool {
    s.pos++;
    spaces(src,s);
    value.reference = true;
    if s.pos < src.len && src[s.pos] == ')' { s.pos++; return true; }
    var count = 0;
    loop {
        count++;
        if count > 255 { return syntax_error(s,s.pos,"A function accepts at most 255 arguments."); }
        spaces(src,s);
        if s.pos >= src.len { return syntax_error(s,s.pos,"Expected an argument or closing parenthesis."); }
        if src[s.pos] != ',' && src[s.pos] != ')' {
            var arg = Operand { .. };
            if !expression(src,s,0,false,level+1,arg) { return false; }
            value.depth = max(value.depth,arg.depth+1);
        }
        if s.pos >= src.len { return syntax_error(s,s.pos,"Expected a closing parenthesis."); }
        if src[s.pos] == ')' { s.pos++; return true; }
        if src[s.pos] != ',' { return syntax_error(s,s.pos,"Expected a comma or closing parenthesis."); }
        s.pos++;
    }
}

fn error_token(src: const u8[:], s: Syntax&) -> bool {
    let start = s.pos;
    let errors: const u8[:][8] = ["#N/A","#REF!","#DIV/0!","#VALUE!","#NAME?","#NUM!","#NULL!","#SPILL!"];
    for error in errors {
        if starts_with(src[start..],error) { s.pos += error.len; return true; }
    }
    return syntax_error(s,start,"Invalid error literal.");
}

recursive fn atom(src: const u8[:], s: Syntax&, union_ok: bool, level: i64, value: Operand&) -> bool {
    spaces(src,s);
    let start = s.pos;
    if start == src.len { return syntax_error(s,start,"Expected an expression but found end of formula."); }
    let ch = src[start];
    if ch == '"' { return quoted_token(src,s,ch); }
    if ch == '[' { return table_token(src,s,value); }
    if ascii::is_digit(ch) || ch == '.' { return numeric_atom(src,s,value); }
    if ch == '(' {
        s.pos++;
        if !expression(src,s,0,true,level+1,value) { return false; }
        if s.pos >= src.len || src[s.pos] != ')' { return syntax_error(s,s.pos,"Expected a closing parenthesis."); }
        s.pos++;
        value.depth++;
        value.axis = 0;
        return true;
    }
    if ch == '+' || ch == '-' || ch == '@' {
        s.pos++;
        if !expression(src,s,70,union_ok,level+1,value) { return false; }
        if ch == '@' && !value.reference { return syntax_error(s,start,"Implicit intersection requires a reference expression."); }
        value.reference = ch == '@';
        value.axis = 0;
        value.depth++;
        return true;
    }
    if ch == '#' { return error_token(src,s); }
    if ch == '{' {
        var values = ConstantArray { .. };
        if !constant_array(src,s,values) { return false; }
        value.depth = values.depth;
        return true;
    }
    if ch == '\'' {
        if !quoted_token(src,s,ch) { return false; }
        if s.pos == start+2 || s.pos == src.len || src[s.pos] != '!' { return syntax_error(s,s.pos,"Expected a worksheet qualifier."); }
    } else if name_start(ch) || ch == '$' { identifier(src,s); }
    else { return syntax_error(s,start,"Expected an expression."); }
    if s.pos < src.len && src[s.pos] == '!' {
        s.pos++;
        let ref_start = s.pos;
        identifier(src,s);
        if s.pos < src.len && src[s.pos] == '[' { return table_token(src,s,value); }
        return reference_atom(src,s,ref_start,true,value);
    }
    if s.pos < src.len && src[s.pos] == '(' && name_start(ch) && !contains(src[start..s.pos],'$') {
        return arguments(src,s,level,value);
    }
    if s.pos < src.len && src[s.pos] == '[' && name_start(ch) { return table_token(src,s,value); }
    return reference_atom(src,s,start,false,value);
}

fn precedence(ch: u8, union_ok: bool) -> i64 {
    if ch == ':' { return 100; }
    if ch == ',' && union_ok { return 80; }
    if ch == '%' || ch == '#' { return 60; }
    if ch == '^' { return 50; }
    if ch == '*' || ch == '/' { return 40; }
    if ch == '+' || ch == '-' { return 30; }
    if ch == '&' { return 20; }
    if ch == '=' || ch == '<' || ch == '>' { return 10; }
    return -1;
}

recursive fn expression(src: const u8[:], s: Syntax&, minimum: i64, union_ok: bool, level: i64, left: Operand&) -> bool {
    let start = s.pos;
    if level > 128 { return syntax_error(s,start,"Formula nesting exceeds 128."); }
    if !atom(src,s,union_ok,level,left) { return false; }
    loop {
        if left.depth > 128 { return syntax_error(s,start,"Formula AST depth exceeds 128."); }
        let before = s.pos;
        spaces(src,s);
        let at = s.pos;
        if at == src.len { break; }
        let op = src[at];
        let intersection = at > before && left.reference && (name_start(op) || op == '$' || op == '\'');
        let rank = if intersection { 90 } else { precedence(op,union_ok) };
        if rank < minimum {
            if intersection { s.pos = before; }
            break;
        }
        if left.requires_range && op != ':' { return syntax_error(s,start,"Whole rows and columns require a range."); }
        if !intersection { s.pos++; }
        if op == '%' || op == '#' {
            if op == '#' && !left.reference { return syntax_error(s,at,"The spill operator requires a reference expression."); }
            left.reference = op == '#';
            left.depth++;
            left.axis = 0;
            continue;
        }
        if s.pos < src.len && ((op == '<' && (src[s.pos] == '=' || src[s.pos] == '>')) ||
                               (op == '>' && src[s.pos] == '=')) { s.pos++; }
        var right = Operand { .. };
        if !expression(src,s,if op == '^' { rank } else { rank+1 },union_ok,level+1,right) { return false; }
        if op == ':' {
            if (!left.reference && left.axis == 0) || (!right.reference && right.axis == 0) {
                return syntax_error(s,at,"Range operator requires reference endpoints.");
            }
            if left.axis != 0 && right.axis != 0 && left.axis != right.axis {
                return syntax_error(s,at,"Range endpoints must both be cells, columns, or rows.");
            }
        } else if (intersection || op == ',') && (!left.reference || !right.reference) {
            return syntax_error(s,at,"Reference operators require reference expressions on both sides.");
        }
        left = Operand { depth: max(left.depth,right.depth)+1, reference: rank >= 80, .. };
    }
    if left.requires_range && minimum != 101 { return syntax_error(s,start,"Whole rows and columns require a range."); }
    return true;
}
