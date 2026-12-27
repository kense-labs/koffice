import std;
import os;
import archive.zip;
import koffice_opc;
import koffice_raster;
import kgpui;
import koffice_ui;
import koffice_docx;
import koffice_formula;
import koffice_xlsx;
import koffice_pptx;
import koffice_markdown;
import koffice_pdf;
import koffice_surface;

fn derived_fixture(path: const u8[:], manual: bool) {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes));
    assert(opc::open(bytes[..],book));
    let workbook = str("<workbook xmlns=\"",markup::XL_NS,"\" xmlns:r=\"",opc::R,"\"><sheets>",
        "<sheet name=\"Sheet1\" sheetId=\"1\" r:id=\"rId1\"/></sheets>",
        if manual { "<calcPr calcMode=\"manual\"/>" } else {
            "<definedNames><definedName name=\"PlanInputs\">'Sheet1'!$C$4:$E$4</definedName></definedNames>"
        },"</workbook>");
    let src = str("<worksheet xmlns=\"",markup::XL_NS,"\"><sheetData><row r=\"4\">",
        "<c r=\"C4\"><v>1</v></c><c r=\"D4\"><v>1</v></c><c r=\"E4\"><v>0</v></c>",
        if manual { "<c r=\"F4\"><f>SUM(C4:E4)/3</f><v>17</v></c>" }
        else { "<c r=\"F4\"><f>SUM(PlanInputs)/3</f><v/></c>" },
        "<c r=\"G4\"><f>F4*3</f><v>51</v></c></row></sheetData></worksheet>");
    assert(opc::set_part(book,"xl/workbook.xml",workbook[..]));
    assert(opc::set_part(book,"xl/worksheets/sheet1.xml",src[..]));
    bytes.clear();
    assert(opc::save_book(book,bytes) && write_file_atomic(path,bytes[..]));
}

fn test_live_named_recalculation_history_across_manual_workbook() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-derived-", folder));
    let a = str(folder[..],"/Plan.xlsx");
    let b = str(folder[..],"/Manual.xlsx");
    derived_fixture(a[..],false);
    derived_fixture(b[..],true);
    var ws = koffice_workspace::DesktopWorkspace { .. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdoc = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    assert(koffice_workspace::open_tab_from_disk(ws,a[..],doc,sheet,calc,deck,md,pdoc,cm) == 0);
    assert(sheet.has_defined_names && !sheet.dirty && formula::eval_coord(calc,0,3,6,0).num == 2.0);
    let size = calc.formulas.len;
    let edit = """[{"action":"set_cell","row":3,"col":2,"number":"2"}]""";
    assert(koffice_workspace::exec_script_json(ws,edit,doc,sheet,calc,deck,md,pdoc,cm));
    assert(formula::eval_coord(calc,0,3,6,0).num == 3.0);
    let cell = calc.cells[formula::find_cell(calc,0,3,5)];
    assert(calc.formulas.len == size && calc.formulas[cell.formula_off..cell.formula_off+cell.formula_len] == "SUM(PlanInputs)/3");
    assert(koffice_workspace::open_tab_from_disk(ws,b[..],doc,sheet,calc,deck,md,pdoc,cm) == 1);
    assert(!sheet.has_defined_names && !sheet.dirty && formula::eval_coord(calc,0,3,5,0).num == 17.0);
    assert(koffice_workspace::exec_script_json(ws,edit,doc,sheet,calc,deck,md,pdoc,cm));
    assert(formula::eval_coord(calc,0,3,6,0).num == 51.0);
    assert(koffice_workspace::switch_tab(ws,0,doc,sheet,calc,deck,md,pdoc,cm));
    assert(sheet.has_defined_names && sheet.dirty && formula::eval_coord(calc,0,3,6,0).num == 3.0);
    let undo = """[{"action":"shortcut","key":"z","mods":1}]""";
    let redo = """[{"action":"shortcut","key":"z","mods":3}]""";
    assert(koffice_workspace::exec_script_json(ws,undo,doc,sheet,calc,deck,md,pdoc,cm));
    assert(!sheet.dirty && formula::eval_coord(calc,0,3,6,0).num == 2.0);
    assert(koffice_workspace::exec_script_json(ws,redo,doc,sheet,calc,deck,md,pdoc,cm));
    assert(sheet.dirty && formula::eval_coord(calc,0,3,6,0).num == 3.0);
    assert(os::remove_dir_all(folder[..]));
}
