// Worksheet updates preserve untouched parts and patch dependent formula
// caches in their own sheets only when recalculation changes the value.
namespace session_sheets;
import std;
import koffice_xml;
import koffice_opc;
import koffice_docx;
import koffice_formula;
import koffice_xlsx;

fn load(book: const opc::Book&, sheets: ooxml::SheetList&, calc: formula::Workbook&) -> bool {
    if !ooxml::list_sheets(book, sheets) || sheets.items.len < 1 || sheets.items.len > opc::MAX_PARTS { return false; }
    var shared = xlsx_ops::SharedStringTable { .. };
    let _ = xlsx_ops::sst_parse(book, shared);
    var data: xml_dom::Span[>..] = [];
    for i in sheets.items.len {
        let name = ooxml::sheet_name(sheets, i);
        let part = ooxml::sheet_part(sheets, i);
        if name.len == 0 || contains(name, '\n') || formula::find_sheet(calc, name) >= 0 { return false; }
        for j in i { if ooxml::sheet_part(sheets, j) == part { return false; } }
        formula::add_sheet(calc, name);
        let src = opc::read(book, part);
        var tag: u8[>..] = [];
        var ns: u8[>..] = [];
        if !xml_dom::root_info(src, tag, ns) || tag[..] != "worksheet" || ns[..] != markup::XL_NS ||
            !xml_dom::find_spans_at_depth(src, "sheetData", 2, data) || data.len != 1 ||
            !xlsx_io::read_cells(src, calc, i, shared, true) { return false; }
    }
    formula::recalculate_all(calc);
    return !calc.invalid_text;
}

fn same_value(a: formula::Value, b: formula::Value) -> bool {
    return a.kind == b.kind && a.num == b.num && a.flag == b.flag && a.text[..] == b.text[..];
}

// Only the temporary package is patched. Publish neither document nor
// output until both the cached XML and the reloaded workbook agree.
fn edit(book: opc::Book&, sheet: i64, row: i64, col: i64, text: const u8[:],
        out: u8[>..]&, action: const u8[:] = "set_cell") -> bool {
    var sheets = ooxml::SheetList { .. };
    var calc = formula::Workbook { .. };
    if sheet < 0 || text.len == 0 || text.len > 256 ||
       !load(book,sheets,calc) || sheet >= calc.sheet_count { return false; }
    let old = formula::find_cell(calc,sheet,row,col);
    if old >= 0 && calc.cells[old].is_spill_child { return false; }
    var formulas: i64[>..] = [];
    var previous: formula::Value[>..] = [];
    for c,i in calc.cells {
        if c.has_formula && i != old { formulas.push(i); previous.push(c.cached); }
    }
    if action == "set_formula" {
        if text[0] != '=' || text.len < 2 { return false; }
        if old >= 0 && calc.cells[old].has_formula {
            let c = calc.cells[old];
            if calc.formulas[c.formula_off..c.formula_off+c.formula_len] == text[1..] { return false; }
        }
        if !formula::set_cell_formula(calc,sheet,row,col,text) { return false; }
    } else {
        var value = formula::val_blank();
        if action == "set_cell" { value = formula::val_text(text); }
        else if action == "set_number" {
            let n,ok = formula::parse_f64_strict(text);
            if !ok { return false; }
            value = formula::val_num(n);
        } else { return false; }
        if old >= 0 && !calc.cells[old].has_formula && same_value(calc.cells[old].cached,value) { return false; }
        if !formula::set_cell_value(calc,sheet,row,col,value) { return false; }
    }
    let target = formula::find_cell(calc,sheet,row,col);
    if target < 0 { return false; }
    formula::recalculate_all(calc);
    if calc.invalid_text || calc.cells[target].cached.kind == formula::VAL_ERROR { return false; }
    var changed: i64[>..] = [];
    changed.push(target);
    for i,n in formulas {
        let now = calc.cells[i].cached;
        if same_value(previous[n],now) { continue; }
        if now.kind == formula::VAL_ERROR { return false; }
        changed.push(i);
    }
    var staged = opc::Book { .. };
    opc::clone_book(book,staged);
    var patched: u8[>..] = [];
    for i in changed {
        let path = ooxml::sheet_part(sheets,calc.cells[i].sheet);
        patched.clear();
        if !xlsx_io::patch_cell(opc::read(staged,path),calc,i,i != target,patched) ||
           !xml_dom::validate(patched[..]) || !opc::set_part(staged,path,patched[..]) { return false; }
    }
    var bytes: u8[>..] = [];
    var checked = opc::Book { .. };
    var loaded = formula::Workbook { .. };
    if !opc::save_book(staged,bytes) || !opc::open(bytes[..],checked) || !load(checked,sheets,loaded) { return false; }
    for i in changed {
        let c = calc.cells[i];
        let idx = formula::find_cell(loaded,c.sheet,c.row,c.col);
        if idx < 0 || loaded.cells[idx].has_formula != c.has_formula ||
           !same_value(loaded.cells[idx].cached,c.cached) { return false; }
        if c.has_formula && !xlsx_io::cache_matches(opc::read(checked,ooxml::sheet_part(sheets,c.sheet)),calc,i) {
            return false;
        }
    }
    opc::clone_book(checked,book);
    out.clear();
    out.append(bytes[..]);
    return true;
}
