// Compare JSON in the Yjs value domain. Object order is immaterial,
// array order and the sign of zero survive a round trip through lib0.
namespace collab;
import std;
import json;
import binary;
import .replica;

recursive fn json_equal(a: json::Node?, b: json::Node?) -> bool {
    guard a else { return !b; }
    guard b else { return false; }
    match a.val {
        Null => { match b.val { Null => { return true; }, _ => { return false; }, } },
        Bool flag => { let value,ok = json::as_bool(b); return ok && flag.v == value; },
        Str s => { let value,ok = json::as_string(b); return ok && s.s == value; },
        Obj obj => {
            match b.val { Obj other => { if obj.count != other.count { return false; } }, _ => { return false; }, }
            json::each(a) { field =>
                if !json_equal(field,json::member(b,field.key)) { return false; }
            }
            return true;
        },
        Arr arr => {
            match b.val { Arr other => { if arr.count != other.count { return false; } }, _ => { return false; }, }
            var x = a.first;
            var y = b.first;
            while x && y {
                if !json_equal(x,y) { return false; }
                x .= x.next;
                y .= y.next;
            }
            return true;
        },
        _ => {
            let left,ok = json::as_f64(a);
            let right,valid = json::as_f64(b);
            return ok && valid && binary::bits_of_f64(left) == binary::bits_of_f64(right);
        },
    }
}

// Creation claims use the browser's UTF-16 key order and JSON number layout.
fn canonical_key_less(left: const u8[:], right: const u8[:]) -> bool {
    for i in min(left.len,right.len) {
        let a = left[i];
        let b = right[i];
        if a == b { continue; }
        // Supplementary scalars begin with a UTF-16 high surrogate, before
        // U+E000..FFFF, but their UTF-8 lead byte sorts after that range.
        if a >= 0xf0 && (b == 0xee || b == 0xef) { return true; }
        if b >= 0xf0 && (a == 0xee || a == 0xef) { return false; }
        return a < b;
    }
    return left.len < right.len;
}

fn canonical_number(value: f64, out: u8[>..]&) -> bool {
    if value-value != 0.0 { return false; }
    if value == 0.0 { out.push('0'); return true; }
    var digits: u8[17] = [0;17];
    var point = 0;
    let n = float_text::shortest_digits(abs(value),digits[..],point);
    if value < 0.0 { out.push('-'); }
    if point > 21 || point <= -6 {
        out.push(digits[0]);
        if n > 1 { out.push('.'); out.append(digits[1..n]); }
        out.push('e');
        if point > 0 { out.push('+'); }
        format(out,point-1);
    } else if point <= 0 {
        out.append("0.");
        for _ in -point { out.push('0'); }
        out.append(digits[..n]);
    } else if point >= n {
        out.append(digits[..n]);
        for _ in point-n { out.push('0'); }
    } else {
        out.append(digits[..point]);
        out.push('.');
        out.append(digits[point..n]);
    }
    return true;
}

fn canonical_next(node: json::Node&, previous: json::Node?) -> json::Node? {
    var cursor = node.first;
    var best = node.first;
    var found = false;
    while cursor {
        if (!previous || canonical_key_less(previous.key,cursor.key)) && (!found || (best && canonical_key_less(cursor.key,best.key))) {
            best .= cursor;
            found = true;
        }
        cursor .= cursor.next;
    }
    return if found { best } else { null };
}

// Only serde Option fields collapse a missing value and an explicit null.
// Arbitrary cell properties and required nextCell:null are part of the edit.
fn optional_mutation_field(action: const u8[:], key: const u8[:], depth: i64) -> bool {
    if depth == 2 {
        return (action == "spreadsheet-batch-cells" && key == "expectedCell") ||
               (action == "document-suggestion-decide" && key == "expectedActorId");
    }
    if depth != 0 { return false; }
    if action == "spreadsheet-set-cell" { return key == "expectedCell"; }
    if action == "document-replace-text" || action == "presentation-replace-text" ||
       action == "markdown-replace-text" {
        if key == "occurrence" || key == "indexUtf16" { return true; }
        if action == "document-replace-text" { return key == "paragraphId" || key == "textId"; }
        return action == "presentation-replace-text" &&
            (key == "containerKind" || key == "containerId" || key == "elementId");
    }
    if action == "document-comment-delete" { return key == "replyId"; }
    if action == "document-suggestion-create" { return key == "insertionId" || key == "deletionId"; }
    if action == "presentation-create-element" { return key == "afterElementId"; }
    if action == "presentation-move-element" { return key == "expectedAfterElementId" || key == "afterElementId"; }
    if action == "presentation-move-slide" { return key == "expectedAfterSlideId" || key == "afterSlideId"; }
    if action == "presentation-set-background" { return key == "expectedBackground" || key == "nextBackground"; }
    if action == "pdf-set-form-value" || action == "pdf-update-annotation" { return key == "search" || key == "indexUtf16"; }
    if action == "pdf-propose-redaction" { return key == "reason" || key == "text"; }
    return false;
}

recursive fn canonical_value(node: json::Node?, out: u8[>..]&, depth: i64, work: i64&, nonempty: bool,
                             action: const u8[:] = "") -> bool {
    guard node else { return false; }
    if depth > 64 || out.len > MAX_MESSAGE { return false; }
    match node.val {
        Null => { out.append("null"); },
        Bool b => { format(out,b.v); },
        Str s => { json::format_string(out,s.s); },
        Int x => {
            if action.len == 0 && (x.v > 9007199254740991 || x.v < -9007199254740991) { return false; }
            format(out,x.v);
        },
        Num x => {
            if action.len == 0 { return canonical_number(x.v,out); }
            // The internal receipt key must distinguish integer and floating
            // JSON values and retain the sign of zero.
            format(out,"f",binary::bits_of_f64(x.v));
        },
        Arr => {
            out.push('[');
            var cursor = node.first;
            while cursor {
                if !canonical_value(cursor,out,depth+1,work,nonempty,action) { return false; }
                cursor .= cursor.next;
                if cursor { out.push(','); }
            }
            out.push(']');
        },
        Obj obj => {
            // Serde reorders declared request fields, while arbitrary JSON
            // payloads in cell and object bodies preserve their field order.
            let sorted = action.len == 0 || depth == 0 || (depth == 2 &&
                (action == "spreadsheet-batch-cells" || action == "document-suggestion-decide" ||
                 action == "pdf-propose-redaction" || action == "presentation-set-group"));
            work -= if sorted { obj.count*obj.count } else { obj.count };
            if work < 0 { return false; }
            out.push('{');
            var item = if sorted { canonical_next(node,null) } else { node.first };
            var emitted = false;
            for _ in obj.count {
                guard item else { return false; }
                if action.len > 0 && optional_mutation_field(action,item.key,depth) {
                    match item.val {
                        Null => { item .= canonical_next(node,item); continue; },
                        _ => {},
                    }
                }
                if emitted { out.push(','); }
                emitted = true;
                if action.len == 0 && ((nonempty && item.key.len == 0) ||
                   item.key == "__proto__" || item.key == "constructor" || item.key == "prototype") { return false; }
                json::format_key(out,item.key);
                if !canonical_value(item,out,depth+1,work,nonempty,action) { return false; }
                if sorted { item .= canonical_next(node,item); }
                else { item .= item.next; }
            }
            out.push('}');
        },
    }
    return true;
}

fn json_canonical(node: json::Node?, out: u8[>..]&, nonempty: bool = false) -> bool {
    var work = MAX_MESSAGE;
    return canonical_value(node,out,0,work,nonempty);
}

// Browser review records require calendar-valid UTC with millisecond precision.
fn review_timestamp(text: const u8[:]) -> bool {
    let mask = "####-##-##T##:##:##.###Z";
    if text.len != mask.len { return false; }
    for c,i in mask {
        if c == '#' {
            if text[i] < '0' || text[i] > '9' { return false; }
        } else if text[i] != c { return false; }
    }
    let year,_ = parse_int(text[..4]);
    let month,_ = parse_int(text[5..7]);
    let day,_ = parse_int(text[8..10]);
    let hour,_ = parse_int(text[11..13]);
    let minute,_ = parse_int(text[14..16]);
    let second,_ = parse_int(text[17..19]);
    if hour > 23 || minute > 59 || second > 59 || month < 1 || month > 12 { return false; }
    let leap = year%400 == 0 || (year%4 == 0 && year%100 != 0);
    let last = if month == 2 { if leap { 29 } else { 28 } }
               else if month == 4 || month == 6 || month == 9 || month == 11 { 30 } else { 31 };
    return day >= 1 && day <= last;
}
