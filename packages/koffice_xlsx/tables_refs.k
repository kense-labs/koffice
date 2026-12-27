// Structured references can be local to a cell's table or qualified by an
// explicit table name. Quoted strings and other workbooks are never targets.
namespace xlsx_ops;
import std;
import koffice_docx;
import koffice_formula;
import .delimited;

const TABLE_REFERENCED: const u8[:] = "use.office.spreadsheet_table_referenced";
const TABLE_REWRITE: const u8[:] = "use.office.spreadsheet_table_formula_rewrite_unsupported";
const TABLE_LOCAL: i64 = 1;
const TABLE_OUTSIDE: i64 = 0;
const TABLE_UNCERTAIN: i64 = -1;

root struct TableRefPlan {
    geometry: bool = false,
    remove: bool = false,
    matched: bool = false,
    name: u8[>..] = [],
    display: u8[>..] = [],
    keys: u8[>..] = [],
    offsets: i64[>..] = [],
    changed: i64[>..] = [],
}

fn prepare_table_refs(old: const ooxml::Table&, table: const ooxml::Table&, plan: TableRefPlan&) -> bool {
    ooxml::table_column_key(old.name[..],plan.name);
    ooxml::table_column_key(old.display_name[..],plan.display);
    if plan.remove { return true; }
    plan.geometry = !ooxml::same_rect(old.rect,table.rect) || old.header_row != table.header_row || old.totals_row != table.totals_row;
    plan.offsets.push(0);
    for i in old.columns.len {
        let column = ooxml::table_column(old,i);
        if i >= table.columns.len || column != ooxml::table_column(table,i) {
            ooxml::table_column_key(column,plan.keys);
            plan.changed.push(i);
        }
        plan.offsets.push(plan.keys.len);
    }
    sort(plan.changed[..]) { a,b =>
        compare(plan.keys[plan.offsets[a]..plan.offsets[a+1]],plan.keys[plan.offsets[b]..plan.offsets[b+1]]) < 0
    }
    return plan.geometry || plan.changed.len > 0 || old.display_name[..] != table.display_name[..] ||
           (!ooxml::sheet_equal(old.name[..],old.display_name[..]) && old.name[..] != table.name[..]);
}

fn table_column_ref(raw: const u8[:], plain: bool, uncertain: bool, table: const ooxml::Table&,
                    plan: const TableRefPlan&, out: u8[>..]&) -> const u8[:] {
    if ooxml::sheet_equal(raw,"#All") || ooxml::sheet_equal(raw,"#Headers") || ooxml::sheet_equal(raw,"#Data") ||
       ooxml::sheet_equal(raw,"#Totals") || ooxml::sheet_equal(raw,"#This Row") {
        out.append(raw);
        return "";
    }
    let current = plain && starts_with(raw,"@");
    var pos = if current { 1 } else { 0 };
    if pos == raw.len { return TABLE_REWRITE; }
    var name: u8[>..] = [];
    while pos < raw.len {
        if raw[pos] == '\'' { pos++; }
        if pos >= raw.len { return TABLE_REWRITE; }
        name.push(raw[pos]);
        pos++;
    }
    var key: u8[>..] = [];
    if ooxml::table_column_key(name[..],key) {
        var lo = 0;
        var hi = plan.changed.len;
        while lo < hi {
            let mid = (lo+hi)/2;
            let i = plan.changed[mid];
            let result = compare(key[..],plan.keys[plan.offsets[i]..plan.offsets[i+1]]);
            if result < 0 { hi = mid; continue; }
            if result > 0 { lo = mid+1; continue; }
            if uncertain || i >= table.columns.len { return TABLE_REWRITE; }
            let replacement = ooxml::table_column(table,i);
            if replacement == name[..] { break; }
            if current { out.push('@'); }
            for ch,j in replacement {
                if plain && (ch == '[' || ch == ']' || ch == ',' || ch == ':') { return TABLE_REWRITE; }
                let special = j == 0 && ((ch == '#' && !current) || (ch == '@' && plain && !current));
                if special || ch == '\'' || ch == '[' || ch == ']' { out.push('\''); }
                out.push(ch);
            }
            return "";
        }
    }
    out.append(raw);
    return "";
}

fn table_brackets(src: const u8[:], cursor: formula::Syntax&, apply: bool, uncertain: bool,
                  table: const ooxml::Table&, plan: const TableRefPlan&, out: u8[>..]&) -> const u8[:] {
    var depth = 0;
    var leaf = -1;
    var last = cursor.pos;
    while cursor.pos < src.len {
        let ch = src[cursor.pos];
        cursor.pos++;
        if ch == '\'' { cursor.pos++; continue; }
        if ch == '[' {
            depth++;
            leaf = cursor.pos;
        } else if ch == ']' {
            if leaf >= 0 && apply && plan.changed.len > 0 {
                out.append(src[last..leaf]);
                last = cursor.pos-1;
                let issue = table_column_ref(src[leaf..last],depth == 1,uncertain,table,plan,out);
                if issue.len > 0 { return issue; }
            }
            leaf = -1;
            depth--;
            if depth == 0 {
                if cursor.pos < src.len && src[cursor.pos] == '[' { continue; }
                out.append(src[last..cursor.pos]);
                return "";
            }
        }
    }
    return FORMULA_INVALID;
}

// Consume an optional worksheet qualifier. A bracketed workbook prefix followed
// by a sheet and '!' is external rather than a local column reference.
fn table_qualifier(src: const u8[:], cursor: formula::Syntax&, qualifier: u8[>..]&) -> bool {
    let start = cursor.pos;
    if src[start] == '\'' {
        if !formula::quoted_token(src,cursor,'\'') || cursor.pos == src.len || src[cursor.pos] != '!' { return false; }
        var i = start+1;
        while i < cursor.pos-1 {
            if src[i] == '\'' { i++; }
            qualifier.push(src[i]);
            i++;
        }
        cursor.pos++;
        return true;
    }
    if src[start] == '[' {
        let end = find(src[start+1..],"]");
        if end < 0 { return false; }
        cursor.pos = start+end+2;
    }
    formula::identifier(src,cursor);
    if cursor.pos < src.len && src[cursor.pos] == ':' {
        cursor.pos++;
        formula::identifier(src,cursor);
    }
    if cursor.pos < src.len && src[cursor.pos] == '!' {
        qualifier.append(src[start..cursor.pos]);
        cursor.pos++;
    } else { cursor.pos = start; }
    return true;
}

fn table_formula(src: const u8[:], sheet: const u8[:], context: i64, table: const ooxml::Table&,
                 plan: TableRefPlan&, out: u8[>..]&) -> const u8[:] {
    var cursor = formula::Syntax { .. };
    var last = 0;
    while cursor.pos < src.len {
        let ch = src[cursor.pos];
        if ch == '"' {
            if !formula::quoted_token(src,cursor,ch) { return FORMULA_INVALID; }
            continue;
        }
        if !formula::name_start(ch) && ch != '\'' && ch != '[' && ch != '$' { cursor.pos++; continue; }
        var qualifier: u8[>..] = [];
        if !table_qualifier(src,cursor,qualifier) { return FORMULA_INVALID; }
        let start = cursor.pos;
        formula::identifier(src,cursor);
        if cursor.pos == src.len || src[cursor.pos] != '[' { continue; }
        let name = src[start..cursor.pos];
        out.append(src[last..start]);
        var apply = false;
        var uncertain = false;
        if name.len == 0 {
            apply = context != TABLE_OUTSIDE;
            uncertain = context == TABLE_UNCERTAIN;
            if apply && plan.geometry { return TABLE_REWRITE; }
        } else {
            var key: u8[>..] = [];
            if !contains(qualifier[..],'[') && ooxml::table_column_key(name,key) &&
               (key[..] == plan.name[..] || key[..] == plan.display[..]) {
                if contains(qualifier[..],':') { return TABLE_REWRITE; }
                apply = qualifier.len == 0 || ooxml::sheet_equal(qualifier[..],sheet);
            }
            if !apply { out.append(name); }
            else if key[..] == plan.display[..] { out.append(table.display_name[..]); }
            else { out.append(table.name[..]); }
        }
        if apply && !uncertain { plan.matched = true; }
        let issue = table_brackets(src,cursor,apply,uncertain,table,plan,out);
        if issue.len > 0 { return issue; }
        if apply && plan.remove { return TABLE_REFERENCED; }
        last = cursor.pos;
    }
    out.append(src[last..]);
    return "";
}
