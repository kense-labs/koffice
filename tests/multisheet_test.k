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

fn test_multisheet_relationship_preservation_history_and_tab_click() {
    // Relationship IDs, paths and sheet numbers deliberately disagree with order.
    let wb = str("<workbook xmlns=\"", markup::XL_NS, "\" xmlns:r=\"", opc::R, "\"><sheets>",
        "<sheet name=\"Base\" sheetId=\"9\" r:id=\"rId7\"/><sheet name=\"中文 &amp; Data\" sheetId=\"4\" r:id=\"rId1\"/>",
        "<sheet name=\"Archive\" sheetId=\"8\" r:id=\"rId2\"/></sheets></workbook>");
    let rels = str(opc::relation(1, "worksheet", "worksheets/custom.xml")[..],
        opc::relation(2, "worksheet", "worksheets/preserved.xml")[..],
        opc::relation(7, "worksheet", "worksheets/sheet9.xml")[..]);
    let base = str("<worksheet xmlns=\"", markup::XL_NS, "\"><sheetData><row r=\"1\"><c r=\"A1\"><v>2</v></c></row></sheetData></worksheet>");
    let custom = str("<x:worksheet xmlns:x=\"", markup::XL_NS, "\"><x:sheetData><x:row ht=\"22\" r=\"1\"><x:c s=\"0\" r=\"A1\"><x:v>7</x:v></x:c>",
        "<x:c r=\"D1\"><x:f ca=\"1\">Base!A1*2</x:f><x:v>4</x:v></x:c></x:row><x:row r=\"3\"/></x:sheetData><x:mergeCells count=\"1\"><x:mergeCell ref=\"A4:B4\"/></x:mergeCells></x:worksheet>");
    let archive = str("<worksheet xmlns=\"", markup::XL_NS, "\"><sheetData><row r=\"1\"><c r=\"A1\"><f>3+4</f><v>7</v></c></row></sheetData></worksheet>");
    var pack = zip::Writer { .. };
    assert(opc::add(pack, "xl/workbook.xml", wb[..]));
    assert(opc::add(pack, "xl/_rels/workbook.xml.rels", opc::relations(rels[..])));
    assert(opc::add(pack, "xl/worksheets/sheet9.xml", base[..]));
    assert(opc::add(pack, "xl/worksheets/custom.xml", custom[..]));
    assert(opc::add(pack, "xl/worksheets/preserved.xml", archive[..]));
    var types = opc::override("xl/workbook.xml", "spreadsheetml.sheet.main");
    types.append(opc::override("xl/worksheets/sheet9.xml", "spreadsheetml.worksheet")[..]);
    types.append(opc::override("xl/worksheets/custom.xml", "spreadsheetml.worksheet")[..]);
    types.append(opc::override("xl/worksheets/preserved.xml", "spreadsheetml.worksheet")[..]);
    var bytes: u8[>..] = [];
    assert(opc::finalize(pack, "xl/workbook.xml", types, bytes));
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-multisheet-", folder));
    let path = str(folder[..], "/multiple.xlsx");
    assert(write_file_atomic(path[..], bytes[..]));
    var ws = koffice_workspace::DesktopWorkspace { .. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdoc = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    assert(koffice_workspace::open_tab_from_disk(ws, path[..], doc, sheet, calc, deck, md, pdoc, cm) == 0);
    assert(sheet.sheet_count == 3 && calc.sheet_count == 3 && sheet.active_sheet == 0);
    assert(formula::eval_coord(calc, 0, 0, 0, 0).num == 2.0);
    assert(formula::eval_coord(calc, 1, 0, 0, 0).num == 7.0);
    var click = kgpui_input::UiEvent { kind: kgpui_input::EVT_MOUSE_DOWN, x: 236, y: 784, .. };
    assert(koffice_workspace::dispatch_ui_event(ws, click, doc, sheet, calc, deck, md, pdoc, cm));
    assert(sheet.active_sheet == 1 && !ws.tabs[0].dirty);
    var key = kgpui_input::UiEvent { kind: kgpui_input::EVT_TEXT_INPUT, .. };
    key.text.append("8");
    assert(koffice_workspace::dispatch_ui_event(ws, key, doc, sheet, calc, deck, md, pdoc, cm));
    let changes = """[{"action":"set_cell","sheetName":"中文 & Data","row":0,"col":1,"formula":"Base!A1+A1"},{"action":"set_cell","row":2,"col":1,"text":"A&B"},{"action":"set_cell","sheetIndex":0,"row":0,"col":0,"number":"11"},{"action":"switch_sheet","name":"中文 & Data"}]""";
    assert(koffice_workspace::exec_script_json(ws, changes, doc, sheet, calc, deck, md, pdoc, cm));
    assert(sheet.active_sheet == 1 && sheet.active_row == 2 && sheet.active_col == 1);
    assert(formula::eval_coord(calc, 1, 0, 1, 0).num == 19.0);
    let bad = """[{"action":"set_cell","sheetIndex":99,"number":"999"}]""";
    assert(!koffice_workspace::exec_script_json(ws, bad, doc, sheet, calc, deck, md, pdoc, cm));
    assert(sheet.active_sheet == 1 && ws.tabs[0].undo_depth == 4);
    let redo = """[{"action":"shortcut","key":"z","mods":1},{"action":"shortcut","key":"z","mods":3},{"action":"save"}]""";
    assert(koffice_workspace::exec_script_json(ws, redo, doc, sheet, calc, deck, md, pdoc, cm));
    var disk: u8[>..] = [];
    assert(read_file(path[..], disk));
    var book = opc::Book { .. };
    assert(opc::open(disk[..], book));
    assert(opc::read(book, "xl/workbook.xml") == wb[..]);
    assert(opc::read(book, "xl/worksheets/preserved.xml") == archive[..]);
    let saved = opc::read(book, "xl/worksheets/custom.xml");
    assert(find(saved, "ht=\"22\"") >= 0 && find(saved, "s=\"0\"") >= 0 && find(saved, "<x:mergeCell ref=\"A4:B4\"/>") >= 0);
    assert(find(saved, "<x:v>19</x:v>") >= 0 && find(saved, "A&amp;B") >= 0);
    assert(find(saved, "<x:f ca=\"1\">Base!A1*2</x:f><x:v>22</x:v>") >= 0);
    assert(find(saved, "r=\"B1\"") < find(saved, "r=\"D1\""));
    assert(koffice_workspace::open_tab_from_disk(ws, path[..], doc, sheet, calc, deck, md, pdoc, cm) == 1);
    assert(formula::eval_coord(calc, 0, 0, 0, 0).num == 11.0);
    assert(formula::eval_coord(calc, 1, 0, 0, 0).num == 8.0);
    assert(formula::eval_coord(calc, 1, 0, 1, 0).num == 19.0);
    assert(koffice_workspace::switch_tab(ws, 0, doc, sheet, calc, deck, md, pdoc, cm));
    assert(sheet.active_sheet == 1 && sheet.active_row == 2 && sheet.active_col == 1);
    var canvas = raster::Canvas { .. };
    assert(koffice_surface::render_spreadsheet_surface(canvas, koffice_surface::SpreadsheetSurfaceSpec { .. }, sheet, calc));
    assert(raster::count_non_bg_pixels(canvas, 225, 798, 74, 2, raster::hex(0x107c41)) == 0);
    assert(os::remove_dir_all(folder[..]));
}
