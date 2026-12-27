// SpreadsheetML ListObject identity, style and column schema.
namespace ooxml;
import std;
import text.unicode;
import koffice_grapheme;
import .cell_range;
import .named_identity;
import .named_chars;
import .filters;

struct TableColumn {
    start: i64,
    id_start: i64,
    end: i64,
}

root struct Table {
    id: i64 = 0,
    name: u8[>..] = [],
    display_name: u8[>..] = [],
    refs: u8[>..] = [],
    rect: CellRect = CellRect { .. },
    style: u8[>..] = str("TableStyleMedium2"),
    header_row: bool = true,
    totals_row: bool = false,
    show_first_column: bool = false,
    show_last_column: bool = false,
    show_row_stripes: bool = true,
    show_column_stripes: bool = false,
    mutable: bool = true,
    unknown: bool = false,
    columns: TableColumn[>..] = [],
    pool: u8[>..] = [],
}

fn append_table_column(table: Table&, name: const u8[:], id: const u8[:] = "") {
    let offset = table.pool.len;
    table.pool.append(name);
    table.pool.append(id);
    table.columns.push(TableColumn { start: offset, id_start: offset+name.len, end: table.pool.len });
}

fn table_column(table: const Table&, index: i64) -> const u8[:] {
    let col = table.columns[index];
    return table.pool[col.start..col.id_start];
}

fn table_filter_rect(table: const Table&) -> CellRect {
    var rect = table.rect;
    if table.totals_row { rect.bottom--; }
    return rect;
}

fn table_index(segment: const u8[:]) -> i64 {
    if segment.len < 8 || !sheet_equal(segment[..6],"table[") || !ends_with(segment,"]") { return 0; }
    let n,ok = parse_int(segment[6..segment.len-1]);
    return if ok && n > 0 && sheet_equal(segment,str("table[",n,"]")[..]) { n } else { 0 };
}

fn table_style_family(style: const u8[:]) -> const u8[:] {
    if style.len == 0 { return "none"; }
    let prefixes: const u8[:][3] = ["TableStyleLight","TableStyleMedium","TableStyleDark"];
    let families: const u8[:][3] = ["light","medium","dark"];
    let limits: i64[3] = [21,28,11];
    for prefix,i in prefixes {
        if !starts_with(style,prefix) { continue; }
        let number = style[prefix.len..];
        let n,ok = parse_int(number);
        if ok && n >= 1 && n <= limits[i] && named_digits(number) { return families[i]; }
    }
    return "";
}

fn table_column_key(name: const u8[:], pool: u8[>..]&) -> bool {
    if name.len == 0 || !valid_named_text(name,false) { return false; }
    var first = true;
    var space = false;
    each_utf8(name) { cp =>
        space = (grapheme::traits(cp) & 128) != 0;
        if first && space { return false; }
        first = false;
        if cp == 0x130 { pool.append("i̇"); }
        else {
            let delta = named_lookup(named_chars::LOWER[..],cp);
            if !unicode::encode_rune((cp+delta) as! u32,pool) { return false; }
        }
    }
    return !space;
}

fn validate_table(table: Table&, filter: const AutoFilter&) -> const u8[:] {
    if table.display_name.len == 0 { table.display_name.append(table.name[..]); }
    if !valid_defined_name(table.name[..],true) || !valid_defined_name(table.display_name[..],true) {
        return "use.office.spreadsheet_table_name_invalid";
    }
    let family = table_style_family(table.style[..]);
    if family.len == 0 { return "use.office.spreadsheet_table_style_invalid"; }
    if family == "none" && (table.show_first_column || table.show_last_column || table.show_row_stripes || table.show_column_stripes) {
        return "use.office.spreadsheet_table_style_flags_invalid";
    }
    if !parse_rect(table.refs[..],table.rect) { return "use.office.spreadsheet_table_range_invalid"; }
    table.refs.clear();
    table.refs.append(rect_ref(table.rect)[..]);
    if table.columns.len != table.rect.right-table.rect.left+1 { return "use.office.spreadsheet_table_column_count_invalid"; }
    if !table.header_row && filter.columns.len > 0 { return "use.office.spreadsheet_table_filter_header_required"; }
    let start = table.rect.top + (if table.header_row { 1 } else { 0 });
    if start > table_filter_rect(table).bottom { return "use.office.spreadsheet_table_data_rows_invalid"; }
    var keys: u8[>..] = [];
    var offsets: i64[>..] = [0];
    var order: i64[>..] = [];
    for i in table.columns.len {
        if !table_column_key(table_column(table,i),keys) { return "use.office.spreadsheet_table_column_name_invalid"; }
        offsets.push(keys.len);
        order.push(i);
    }
    sort(order[..]) { a,b => compare(keys[offsets[a]..offsets[a+1]],keys[offsets[b]..offsets[b+1]]) < 0 }
    for a,i in order {
        if i == 0 { continue; }
        let b = order[i-1];
        if keys[offsets[a]..offsets[a+1]] == keys[offsets[b]..offsets[b+1]] {
            return "use.office.spreadsheet_table_column_duplicate";
        }
    }
    return "";
}
