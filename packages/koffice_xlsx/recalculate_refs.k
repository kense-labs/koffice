// Bind workbook names and table selectors only in the temporary evaluator.
// Cache writes still splice the original OOXML expression byte-for-byte.
namespace xlsx_ops;
import std;
import koffice_docx;
import koffice_formula;
import koffice_opc;
import .recalculate_catalog;
import .tables_refs;
import .sheet_reference;
import .delimited;

fn reference_sheet(refs: const ReferenceCatalog&, qualifier: const u8[:]) -> i64 {
    if qualifier.len == 0 { return -1; }
    let sheet = lookup_reference(refs,str("s",formula::lower_ascii(qualifier)[..]));
    return if sheet < 0 { -2 } else { sheet };
}

fn named_binding(refs: ReferenceCatalog&, sheets: const ooxml::SheetList&, names: const ooxml::NamedRanges&,
                 cell: const formula::CellEntry&, index: i64, out: u8[>..]&) -> const u8[:] {
    let entry = names.items[index];
    let raw = trim(names.pool[entry.ref_start..entry.comment_start]);
    let src = if starts_with(raw,"=") { trim(raw[1..]) } else { raw };
    if src.len == 0 || entry.volatile { return UNKNOWN_NAMED; }
    var cursor = formula::Syntax { .. };
    var qualifier: u8[>..] = [];
    if !table_qualifier(src,cursor,qualifier) { return UNKNOWN_NAMED; }
    let owner = reference_sheet(refs,qualifier[..]);
    let start = cursor.pos;
    formula::identifier(src,cursor);
    if cursor.pos < src.len && src[cursor.pos] == '[' {
        let open = cursor.pos;
        if !skip_table_selector(src,cursor) || cursor.pos != src.len { return UNKNOWN_NAMED; }
        return resolve_table_area(refs,sheets,cell,owner,src[start..open],src[open+1..src.len-1],out);
    }
    let sheet = if owner == -1 { entry.local } else { owner };
    if sheet < 0 { return UNKNOWN_NAMED; }
    let colon = find(src[start..],":");
    let first = if colon < 0 { src[start..] } else { src[start..start+colon] };
    let last = if colon < 0 { first } else { src[start+colon+1..] };
    let a,b,ok = formula::parse_a1(first);
    let r,c,valid = formula::parse_a1(last);
    if !ok || !valid { return UNKNOWN_NAMED; }
    bound_area(sheets,cell.sheet,sheet,ooxml::CellRect { top: a, left: b, bottom: r, right: c },out);
    return "";
}

fn bind_expression(refs: ReferenceCatalog&, sheets: const ooxml::SheetList&, names: const ooxml::NamedRanges&,
                   cell: const formula::CellEntry&, src: const u8[:], out: u8[>..]&) -> const u8[:] {
    var cursor = formula::Syntax { .. };
    var copied = 0;
    while cursor.pos < src.len {
        let start = cursor.pos;
        let ch = src[start];
        if ch == '"' {
            if !formula::quoted_token(src,cursor,ch) { return FORMULA_INVALID; }
            continue;
        }
        if ch == '{' {
            var literals = formula::ConstantArray { .. };
            if !formula::constant_array(src,cursor,literals) { return FORMULA_INVALID; }
            continue;
        }
        if ascii::is_digit(ch) || ch == '.' {
            var operand = formula::Operand { .. };
            if !formula::numeric_atom(src,cursor,operand) { return FORMULA_INVALID; }
            continue;
        }
        if !formula::name_start(ch) && ch != '\'' && ch != '[' && ch != '$' { cursor.pos++; continue; }
        var qualifier: u8[>..] = [];
        if !table_qualifier(src,cursor,qualifier) { return FORMULA_INVALID; }
        let word = cursor.pos;
        formula::identifier(src,cursor);
        let name = src[word..cursor.pos];
        if cursor.pos < src.len && src[cursor.pos] == '[' {
            let open = cursor.pos;
            if !skip_table_selector(src,cursor) || cursor.pos > src.len { return FORMULA_INVALID; }
            out.append(src[copied..start]);
            let sheet = reference_sheet(refs,qualifier[..]);
            let issue = resolve_table_area(refs,sheets,cell,sheet,name,src[open+1..cursor.pos-1],out);
            if issue.len > 0 { return issue; }
            copied = cursor.pos;
        } else if names.items.len > 0 && name.len > 0 && !contains(name,'$') &&
                  (cursor.pos == src.len || (src[cursor.pos] != '(' && src[cursor.pos] != ':')) &&
                  (start == 0 || src[start-1] != ':') {
            let lower = formula::lower_ascii(name);
            let scope = if qualifier.len > 0 { reference_sheet(refs,qualifier[..]) } else { cell.sheet };
            if scope < 0 { continue; }
            var id = lookup_reference(refs,str("n",scope,":",lower[..]));
            if id < 0 { id = lookup_reference(refs,str("n-1:",lower[..])); }
            if id < 0 { continue; }
            out.append(src[copied..start]);
            let issue = named_binding(refs,sheets,names,cell,id,out);
            if issue.len > 0 { return issue; }
            copied = cursor.pos;
        }
        if cursor.pos <= start { return FORMULA_INVALID; }
        if out.len > 8192 { return formula::CALC_LIMIT; }
    }
    if copied > 0 { out.append(src[copied..]); }
    return "";
}

fn bind_references(book: const opc::Book&, sheets: const ooxml::SheetList&, wb: formula::Workbook&, automatic: bool = false) -> const u8[:] {
    if wb.formulas.len == 0 { return ""; }
    let tables = contains(wb.formulas[..],'[');
    let workbook = opc::read(book,"xl/workbook.xml");
    if !tables && !ooxml::has_defined_names(workbook) { return ""; }
    var refs = ReferenceCatalog { .. };
    var names = ooxml::NamedRanges { .. };
    let issue = load_references(book,sheets,names,tables || contains(workbook,'['),refs);
    if issue.len > 0 { return issue; }
    var bound: u8[>..] = [];
    for i in wb.cells.len {
        let cell = wb.cells[i];
        if !cell.has_formula { continue; }
        let src = wb.formulas[cell.formula_off..cell.formula_off+cell.formula_len];
        if names.items.len == 0 && !contains(src,'[') { continue; }
        var syntax = formula::Syntax { .. };
        if !formula::check_syntax(src,syntax) {
            if automatic { continue; }
            return FORMULA_INVALID;
        }
        bound.clear();
        let err = bind_expression(refs,sheets,names,cell,src,bound);
        if err.len > 0 {
            if automatic { continue; }
            return err;
        }
        if bound.len > 0 {
            if bound.len > 8192 || wb.formulas.len+bound.len > opc::MAX_INFLATED { return formula::CALC_LIMIT; }
            wb.cells[i].formula_off = wb.formulas.len;
            wb.cells[i].formula_len = bound.len;
            wb.formulas.append(bound[..]);
        }
    }
    return "";
}
