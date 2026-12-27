// Snapshot identities once per calculation. Sheet indices, table rectangles
// and defined-name scopes are all in the order of the input workbook.
namespace xlsx_ops;
import std;
import koffice_docx;
import koffice_formula;
import koffice_opc;
import koffice_policy;

const BAD_TABLES: const u8[:] = "use.office.spreadsheet_formula_table_catalog_invalid";
const UNKNOWN_STRUCTURED: const u8[:] = "use.office.spreadsheet_formula_structured_reference_unsupported";
const UNKNOWN_NAMED: const u8[:] = "use.office.spreadsheet_formula_named_reference_unsupported";

struct ReferenceTable {
    sheet: i64,
    area: ooxml::CellRect,
    header: bool,
    totals: bool,
}

struct LookupKey {
    begin: i64,
    end: i64,
    id: i64,
}

root struct ReferenceCatalog {
    tables: ReferenceTable[>..] = [],
    keys: LookupKey[>..] = [],
    bytes: u8[>..] = [],
    visits: i64 = 0,
}

fn remember(refs: ReferenceCatalog&, key: const u8[:], id: i64) {
    let start = refs.bytes.len;
    refs.bytes.append(key);
    refs.keys.push(LookupKey { begin: start, end: refs.bytes.len, id: id });
}

fn lookup_reference(refs: const ReferenceCatalog&, key: const u8[:]) -> i64 {
    var lo = 0;
    var hi = refs.keys.len;
    while lo < hi {
        let mid = (lo+hi)/2;
        let k = refs.keys[mid];
        let order = compare(key,refs.bytes[k.begin..k.end]);
        if order == 0 { return k.id; }
        if order < 0 { hi = mid; } else { lo = mid+1; }
    }
    return -1;
}

fn load_references(book: const opc::Book&, sheets: const ooxml::SheetList&, names: ooxml::NamedRanges&,
                   tables: bool, refs: ReferenceCatalog&) -> const u8[:] {
    let err = ooxml::read_named_ranges(book,sheets,names);
    if err.len > 0 { return err; }
    for i in names.items.len { remember(refs,str("n",ooxml::named_key(names,i)),i); }
    for sheet in sheets.items.len {
        remember(refs,str("s",formula::lower_ascii(ooxml::sheet_name(sheets,sheet))[..]),sheet);
        if !tables { continue; }
        var parts = ooxml::TableParts { .. };
        if !ooxml::read_table_parts(book,ooxml::sheet_part(sheets,sheet),parts) { return BAD_TABLES; }
        for i in parts.items.len {
            var table = ooxml::Table { .. };
            var filter = ooxml::AutoFilter { .. };
            if !ooxml::read_table(opc::read(book,ooxml::table_part(parts,i)),table,filter) ||
               table.rect.right-table.rect.left+1 != table.columns.len { return BAD_TABLES; }
            let id = refs.tables.len;
            refs.tables.push(ReferenceTable { sheet: sheet, area: table.rect, header: table.header_row, totals: table.totals_row });
            var alias = str("t");
            var display = str("t");
            if !ooxml::table_column_key(table.name[..],alias) || !ooxml::table_column_key(table.display_name[..],display) {
                return BAD_TABLES;
            }
            remember(refs,alias[..],id);
            if alias[..] != display[..] { remember(refs,display[..],id); }
            for j in table.columns.len {
                let label = formula::lower_ascii(ooxml::table_column(table,j));
                remember(refs,str("c",id,":",label[..]),table.rect.left+j);
            }
        }
    }
    sort(refs.keys[..]) { a,b => compare(refs.bytes[a.begin..a.end],refs.bytes[b.begin..b.end]) < 0 }
    for i in refs.keys.len {
        if i == 0 { continue; }
        let a = refs.keys[i-1];
        let b = refs.keys[i];
        if refs.bytes[a.begin..a.end] == refs.bytes[b.begin..b.end] { return BAD_TABLES; }
    }
    return "";
}

fn reference_owner(refs: ReferenceCatalog&, name: const u8[:], cell: const formula::CellEntry&) -> i64 {
    if name.len > 0 {
        var key = str("t");
        if !ooxml::table_column_key(name,key) { return -1; }
        return lookup_reference(refs,key[..]);
    }
    var owner = -1;
    refs.visits += refs.tables.len;
    if !policy::dag_edge_budget_ok(refs.visits) { return -2; }
    for table,i in refs.tables {
        if table.sheet == cell.sheet && ooxml::contains_cell(table.area,cell.row,cell.col) {
            if owner >= 0 { return -1; }
            owner = i;
        }
    }
    return owner;
}

fn bound_area(sheets: const ooxml::SheetList&, current: i64, sheet: i64, area: ooxml::CellRect, out: u8[>..]&) {
    if sheet != current {
        out.push('\'');
        for ch in ooxml::sheet_name(sheets,sheet) {
            if ch == '\'' { out.push(ch); }
            out.push(ch);
        }
        out.append("'!");
    }
    out.append(ooxml::rect_ref(area)[..]);
}

fn resolve_table_area(refs: ReferenceCatalog&, sheets: const ooxml::SheetList&, cell: const formula::CellEntry&,
                      qualifier: i64, name: const u8[:], body: const u8[:], out: u8[>..]&) -> const u8[:] {
    let id = reference_owner(refs,name,cell);
    if id == -2 { return formula::CALC_LIMIT; }
    if id < 0 { return UNKNOWN_STRUCTURED; }
    let table = refs.tables[id];
    if qualifier != -1 && qualifier != table.sheet { return UNKNOWN_STRUCTURED; }
    var sel = formula::Structured { .. };
    if !formula::structured_selector(body,sel) || (sel.current && table.sheet != cell.sheet) { return UNKNOWN_STRUCTURED; }
    var area = table.area;
    let first,last,ok = formula::structured_rows(sel,area.top,area.bottom,table.header,table.totals,cell.row);
    if !ok { return UNKNOWN_STRUCTURED; }
    area.top = first;
    area.bottom = last;
    if sel.first.len > 0 {
        area.left = lookup_reference(refs,str("c",id,":",formula::lower_ascii(sel.first[..])[..]));
        area.right = area.left;
        if sel.last.len > 0 { area.right = lookup_reference(refs,str("c",id,":",formula::lower_ascii(sel.last[..])[..])); }
        if area.left < 0 || area.right < area.left { return UNKNOWN_STRUCTURED; }
    }
    bound_area(sheets,cell.sheet,table.sheet,area,out);
    return "";
}
