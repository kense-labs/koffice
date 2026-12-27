// Compute from the full typed source, then patch only formula cells on a
// private copy. In particular never persist a failed or clipped text value.
namespace xlsx_ops;
import std;
import json;
import koffice_xml;
import koffice_opc;
import koffice_docx;
import koffice_formula;
import .shared_strings;
import .sheet_io;
import .recalculate_cache;
import .recalculate_refs;
import .spill_edits;
import .sheet_reference;
import .delimited;

fn recalculate_book(book: opc::Book&, missing_only: bool = false) -> i64, bool {
    var ignored: u8[>..] = [];
    let count,error = calculate_book(book,missing_only,false,ignored);
    return count,error.len == 0;
}

// The host owns the original bytes. Only publish a complete derived workbook,
// never a partial update, a manual calculation or a no-op import.
fn derived_delivery_count(written: i64, accepted: bool) -> i64
    ensures nonnegative: result >= 0
    ensures suppressed: (result == 0) == (!accepted || written <= 0)
    ensures complete: result == 0 || result == written
{
    if !accepted || written <= 0 { return 0; }
    return written;
}

// Synchronous controlled import. The callback may copy the borrowed snapshot
// into its own model. No disk persistence or undo entry is implied by acceptance.
fn derive_on_open<F>(source: const u8[:]) -> i64,const u8[:] {
    var book = opc::Book { .. };
    if !opc::open(source,book) { return 0,CALC_FAILED; }
    let workbook = opc::read(book,"xl/workbook.xml");
    let _,unique = ooxml::workbook_child(workbook,"calcPr");
    if workbook.len == 0 || !unique || !xml_dom::validate(workbook) { return 0,CALC_FAILED; }
    if manual_calculation(workbook) {
        var sheets = ooxml::SheetList { .. };
        if !ooxml::list_sheets(book,sheets) || sheets.items.len == 0 { return 0,CALC_FAILED; }
        return 0,"";
    }
    let written,valid = recalculate_book(book,true);
    if !valid { return 0,CALC_FAILED; }
    if written == 0 { return 0,""; }
    var snapshot: u8[>..] = [];
    var check = opc::Book { .. };
    if !opc::save_book(book,snapshot) || !opc::open(snapshot[..],check) { return 0,CALC_FAILED; }
    let bytes: const u8[:] = snapshot[..];
    let accepted = F(bytes);
    let count = derived_delivery_count(written,accepted);
    if count == 0 { return 0,"use.office.derived_change_rejected"; }
    return count,"";
}

fn calculate_report(book: opc::Book&, report: u8[>..]&) -> const u8[:] {
    report.clear();
    let _,error = calculate_book(book,false,true,report);
    return error;
}

const CALC_FAILED: const u8[:] = "use.office.recalculate_failed";

fn manual_calculation(src: const u8[:]) -> bool {
    let flags,valid = ooxml::workbook_child(src,"calcPr");
    return !valid || (flags.end > 0 && xlsx_io::attr(src[flags.start..flags.end],"calcMode")[..] == "manual");
}

struct FormulaSource {
    index: i64,
    offset: i64,
    length: i64,
}

// Binding appends temporary expressions. Restore the formula bar's source
// spans even when only a subset of the workbook's references can be resolved.
fn derived_calculation(book: const opc::Book&, sheets: const ooxml::SheetList&, wb: formula::Workbook&) -> i64 {
    let end = wb.formulas.len;
    if end == 0 || (!contains(wb.formulas[..],'[') && !ooxml::has_defined_names(opc::read(book,"xl/workbook.xml"))) {
        return formula::recalculate_all(wb);
    }
    var sources: FormulaSource[>..] = [];
    for cell,i in wb.cells {
        if cell.has_formula {
            sources.push(FormulaSource { index:i, offset:cell.formula_off, length:cell.formula_len });
        }
    }
    let _ = bind_references(book,sheets,wb,true);
    var plan = formula::Calculation { .. };
    let planned = wb.formulas.len > end && formula::calculate(wb,plan,end).len == 0;
    let count = if planned { plan.order.len } else { formula::recalculate_all(wb) };
    for source in sources {
        wb.cells[source.index].formula_off = source.offset;
        wb.cells[source.index].formula_len = source.length;
    }
    wb.formulas.resize(end,0);
    return count;
}

fn calculate_book(book: opc::Book&, missing_only: bool, native: bool, report: u8[>..]&) -> i64,const u8[:] {
    if missing_only && manual_calculation(opc::read(book,"xl/workbook.xml")) { return 0,""; }
    var sheets = ooxml::SheetList { .. };
    if !ooxml::list_sheets(book,sheets) || sheets.items.len == 0 { return 0,CALC_FAILED; }
    var calc = formula::Workbook { .. };
    var sst = SharedStringTable { .. };
    let _ = sst_parse(book,sst);
    for i in sheets.items.len {
        let sheet = ooxml::sheet_name(sheets,i);
        if formula::find_sheet(calc,sheet) >= 0 || formula::add_sheet(calc,sheet) != i { return 0,CALC_FAILED; }
        let src = opc::read(book,ooxml::sheet_part(sheets,i));
        if native && !valid_cache_grid(src) { return 0,"use.office.spreadsheet_formula_storage_invalid"; }
        if src.len == 0 || !xlsx_io::read_cells(src,calc,i,sst,missing_only,missing_only) { return 0,CALC_FAILED; }
        if native {
            let issue = read_array_owners(src,calc,i);
            if issue.len > 0 { return 0,issue; }
        }
    }
    var plan = formula::Calculation { .. };
    var evaluated = 0;
    if native {
        let binding = bind_references(book,sheets,calc);
        if binding.len > 0 { return 0,binding; }
        let error = formula::calculate(calc,plan);
        if error.len > 0 { return 0,error; }
        evaluated = plan.order.len;
    } else if missing_only { evaluated = derived_calculation(book,sheets,calc); }
    else { evaluated = formula::recalculate_all(calc); }
    if calc.invalid_text { return 0,CALC_FAILED; }
    var staged = opc::Book { .. };
    opc::clone_book(book,staged);
    var written = 0;
    for i in sheets.items.len {
        let path = ooxml::sheet_part(sheets,i);
        let src = opc::read(book,path);
        var cells: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(src,"c",4,cells) { return 0,CALC_FAILED; }
        var out: u8[>..] = [];
        var cursor = 0;
        var shrank = false;
        for sp in cells {
            let old = src[sp.start..sp.end];
            let addr = xlsx_io::attr(old,"r");
            let row,col,valid = formula::parse_a1(addr[..]);
            if !valid { return 0,CALC_FAILED; }
            let index = formula::find_cell(calc,i,row,col);
            if index < 0 { continue; }
            if native && calc.cells[index].is_spill_child && stale_child(calc,plan,index) {
                out.append(src[cursor..sp.start]);
                if !clear_spill_cell(old,false,out) { return 0,STORAGE_INVALID; }
                cursor = sp.end;
                shrank = true;
            }
            if !calc.cells[index].has_formula { continue; }
            if missing_only {
                // Only materialize missing numeric caches. Preserve existing caches and
                // unsupported expressions; avoid shared and array formula rewrites.
                var values: xml_dom::Span[>..] = [];
                if calc.cells[index].cached.kind != formula::VAL_NUMBER { continue; }
                if !xml_dom::find_spans_at_depth(old,"v",2,values) { return 0,CALC_FAILED; }
                if values.len > 0 {
                    let kind = xlsx_io::attr(old,"t");
                    if values.len != 1 || (kind.len > 0 && kind[..] != "n") { continue; }
                    let value = old[values[0].start..values[0].end];
                    let prefix = xlsx_io::prefix(value);
                    if value != str("<",prefix,"v/>")[..] && value != str("<",prefix,"v></",prefix,"v>")[..] { continue; }
                }
                if !xml_dom::find_spans_at_depth(old,"f",2,values) || values.len != 1 { return 0,CALC_FAILED; }
                let expr = old[values[0].start..values[0].end];
                if xlsx_io::attr(expr,"t").len > 0 { continue; }
            }
            out.append(src[cursor..sp.start]);
            if native {
                if !write_formula_cache(old,calc.cells[index],plan.shapes[index],out) { return 0,CALC_FAILED; }
            } else if !xlsx_io::make_cell(old,"",calc,index,true,out) { return 0,CALC_FAILED; }
            cursor = sp.end;
            written++;
        }
        if cursor > 0 {
            out.append(src[cursor..]);
            if native && !write_spill_cells(out,calc,plan,i,shrank) { return 0,CALC_FAILED; }
            if !xml_dom::validate(out[..]) || !opc::set_part(staged,path,out[..]) { return 0,CALC_FAILED; }
        }
    }
    if !missing_only && written != evaluated { return 0,CALC_FAILED; }
    if native {
        var workbook: u8[>..] = [];
        if !set_calculation_flags(opc::read(staged,"xl/workbook.xml"),workbook,true) ||
           !xml_dom::validate(workbook[..]) || !opc::set_part(staged,"xl/workbook.xml",workbook[..]) ||
           !discard_sheet_chain(staged) { return 0,CALC_FAILED; }
        if !emit_calculation(calc,sheets,plan,report) { report.clear(); return 0,CALC_FAILED; }
    }
    opc::clone_book(staged,book);
    return written,"";
}

fn emit_coordinate(cell: const formula::CellEntry&, sheets: const ooxml::SheetList&, out: u8[>..]&) {
    out.append("{\"sheet\":");
    json::format_string(out,ooxml::sheet_name(sheets,cell.sheet));
    format(out,",\"column\":",cell.col+1,",\"row\":",cell.row+1,"}");
}

fn emit_scalar(value: const formula::Value&, out: u8[>..]&) -> bool {
    if value.kind == formula::VAL_NUMBER {
        out.append("{\"type\":\"number\",\"value\":\"");
        formula::native_number(value.num,out);
        out.append("\"}");
    } else if value.kind == formula::VAL_TEXT {
        out.append("{\"type\":\"text\",\"value\":");
        json::format_string(out,value.text[..]);
        out.push('}');
    } else if value.kind == formula::VAL_BOOL {
        format(out,"{\"type\":\"boolean\",\"value\":",if value.flag { "true" } else { "false" },"}");
    } else if value.kind == formula::VAL_BLANK { out.append("{\"type\":\"blank\"}"); }
    else {
        let code = value.text[..];
        let error = if code == "#DIV/0!" { "division-by-zero" } else if code == "#N/A" { "not-available" }
            else if code == "#NUM!" { "number" } else if code == "#NAME?" { "name" }
            else if code == "#REF!" { "reference" } else if code == "#VALUE!" { "value" }
            else if code == "#SPILL!" { "spill" } else if code == "#CALC!" { "calculation" }
            else if code == "#NULL!" { "null" } else { "" };
        if error.len == 0 { return false; }
        format(out,"{\"type\":\"error\",\"error\":\"",error,"\"}");
    }
    return true;
}

fn emit_calculation(calc: const formula::Workbook&, sheets: const ooxml::SheetList&, plan: const formula::Calculation&, out: u8[>..]&) -> bool {
    format(out,"{\"formulaCount\":",plan.order.len,",\"spillCellCount\":",plan.spill.len,",\"calculationOrder\":[");
    for index,i in plan.order {
        if i > 0 { out.push(','); }
        emit_coordinate(calc.cells[index],sheets,out);
    }
    out.append("],\"cells\":[");
    for index,i in plan.order {
        if i > 0 { out.push(','); }
        out.append("{\"cell\":");
        emit_coordinate(calc.cells[index],sheets,out);
        out.append(",\"value\":");
        let shape = plan.shapes[index];
        if shape.rows == 0 {
            if !emit_scalar(calc.cells[index].cached,out) { return false; }
        } else {
            let cell = calc.cells[index];
            out.append("{\"type\":\"array\",\"rows\":[");
            for r in shape.rows {
                if r > 0 { out.push(','); }
                out.push('[');
                for c in shape.cols {
                    if c > 0 { out.push(','); }
                    let child = formula::find_cell(calc,cell.sheet,cell.row+r,cell.col+c);
                    if child < 0 || !emit_scalar(calc.cells[child].cached,out) { return false; }
                }
                out.push(']');
            }
            out.append("]},\"spillRange\":");
            json::format_string(out,spill_reference(cell,shape)[..]);
        }
        out.push('}');
    }
    out.append("]}");
    return true;
}
