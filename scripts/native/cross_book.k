import std;
import os;
import koffice_collab;
import koffice_docx;
import koffice_formula;
import koffice_markdown;
import koffice_opc;
import koffice_pdf;
import koffice_pptx;
import koffice_surface;
import koffice_ui;
import koffice_xlsx;

fn test_workspace_cross_workbook_range() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-workspace-range-", folder));
    defer os::remove_dir_all(folder[..]);
    let path = str(folder[..], "/销售.xlsx");
    var raw: u8[>..] = [];
    assert(markup::create_blank_xlsx(raw) && write_file_atomic(path[..], raw[..]));
    var ws = koffice_workspace::DesktopWorkspace { .. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdf_doc = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    assert(koffice_workspace::open_tab_from_disk(ws, path[..], doc, sheet, calc, deck, md, pdf_doc, cm) == 0);

    let dest = str(folder[..], "/汇总.xlsx");
    assert(write_file_atomic(dest[..], raw[..]));
    let seed = """[{"action":"paste_range","row":1,"col":1,"text":"1\t2\n3\t4"},{"action":"save"}]""";
    assert(koffice_workspace::exec_script_json(ws,seed,doc,sheet,calc,deck,md,pdf_doc,cm));
    var before: u8[>..] = [];
    assert(read_file(path[..], before));
    // Exercise the same encoder and range commit as the system clipboard.
    // Keep this test's TSV in process so it cannot change another app's clipboard.
    var buf: u8[>..] = [];
    assert(koffice_workspace::copy_grid(calc, ws.tabs[0], buf));
    assert(koffice_workspace::open_tab_from_disk(ws,dest[..],doc,sheet,calc,deck,md,pdf_doc,cm) == 1);
    let rows, cols = xlsx_range::dimensions(buf[..]);
    assert(rows == 2 && cols == 2);
    assert(koffice_workspace::write_range(ws,doc,sheet,calc,deck,md,pdf_doc,room::PASTE,2,2,rows,cols,buf[..]));
    let fill = """[{"action":"fill_range","row":2,"col":4,"rows":2,"cols":2,"text":"=C3+$C$3"}]""";
    assert(koffice_workspace::exec_script_json(ws,fill,doc,sheet,calc,deck,md,pdf_doc,cm));
    assert(ws.tabs[1].undo_depth == 2 && !ws.tabs[0].dirty);
    let history = """[{"action":"shortcut","key":"z","mods":1},{"action":"shortcut","key":"z","mods":1}]""";
    assert(koffice_workspace::exec_script_json(ws,history,doc,sheet,calc,deck,md,pdf_doc,cm));
    assert(!ws.tabs[1].dirty && calc.cells.len == 0);
    let restore = """[{"action":"shortcut","key":"z","mods":3},{"action":"shortcut","key":"z","mods":3},{"action":"save"}]""";
    assert(koffice_workspace::exec_script_json(ws,restore,doc,sheet,calc,deck,md,pdf_doc,cm));
    assert(koffice_workspace::open_tab_from_disk(ws,dest[..],doc,sheet,calc,deck,md,pdf_doc,cm) == 2);
    assert(calc.cells.len == 8);
    for i in 4 {
        let row = 2+i/2;
        let col = 2+i%2;
        assert(formula::eval_coord(calc,0,row,col,0).num == ((i+1) as f64));
        assert(formula::eval_coord(calc,0,row,col+2,0).num == ((i+2) as f64));
    }
    var after: u8[>..] = [];
    assert(read_file(path[..],after) && before[..] == after[..]);
}
