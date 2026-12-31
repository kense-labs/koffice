import std;
import os;
import koffice_docx;
import koffice_opc;
import koffice_formula;
import koffice_markdown;
import koffice_pdf;
import koffice_pptx;
import koffice_surface;
import koffice_ui;
import koffice_raster;
import koffice_xlsx;
import kgpui;

fn test_worksheet_alignment_scroll_clip_and_local_history() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-alignment-",folder));
    defer os::remove_dir_all(folder[..]);
    let path = str(folder[..],"/空白 表.xlsx");
    var bytes: u8[>..] = [];
    assert(markup::create_blank_xlsx(bytes) && write_file_atomic(path[..],bytes[..]));
    var ws = koffice_workspace::DesktopWorkspace { width: 607, .. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdoc = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    var frame = raster::Canvas { dpr: 2, .. };
    assert(koffice_workspace::open_tab_from_disk(ws,path[..],doc,sheet,calc,deck,md,pdoc,cm) == 0);
    var click = kgpui_input::UiEvent { kind: kgpui_input::EVT_MOUSE_DOWN, x: 591, y: 67, .. };
    let start = koffice_surface::sheet_ribbon_layout(frame,ws.width,false,0);
    assert(koffice_surface::sheet_alignment_hit(start,koffice_surface::alignment_left(start),67) == 0);
    for i in 2 {
        assert(koffice_workspace::dispatch_ui_event(ws,click,doc,sheet,calc,deck,md,pdoc,cm));
    }
    let g = koffice_surface::sheet_ribbon_layout(frame,ws.width,false,ws.tabs[0].ribbon.scroll_left);
    let x = koffice_surface::alignment_left(g);
    assert(koffice_surface::sheet_alignment_hit(g,x,52) == 0);
    assert(koffice_surface::sheet_alignment_hit(g,x,53) == 1);
    assert(koffice_surface::sheet_alignment_hit(g,x+29,82) == 1);
    assert(koffice_surface::sheet_alignment_hit(g,x+29,83) == 0);
    assert(koffice_surface::sheet_alignment_hit(g,x+30,75) == 0);
    assert(koffice_surface::sheet_alignment_hit(g,x+31,75) == 0);
    assert(koffice_surface::sheet_alignment_hit(g,x+32,75) == 2);
    assert(koffice_surface::sheet_alignment_hit(g,x+191,75) == 0);
    assert(koffice_workspace::select_cell(ws,sheet,3,2) && koffice_workspace::select_range(ws,1,1));
    click.x = x+42;
    ws.session.port = 9999;
    assert(!koffice_workspace::dispatch_ui_event(ws,click,doc,sheet,calc,deck,md,pdoc,cm));
    assert(ws.tabs[0].undo_depth == 0 && !ws.tabs[0].dirty);
    ws.session.port = 0;
    assert(koffice_workspace::dispatch_ui_event(ws,click,doc,sheet,calc,deck,md,pdoc,cm));
    assert(ws.tabs[0].undo_depth == 1 && ws.tabs[0].dirty);
    assert(calc.cells.len == 0 && sheet.aligned_cells.len == 6);
    assert(xlsx::selection_aligned(sheet,1,1,3,2,2));
    assert(xlsx::grid_alignment(sheet,0,0,0).horizontal == 0);
    assert(koffice_workspace::exec_script_json(ws,"""[{"action":"shortcut","key":"z","mods":1}]""",
        doc,sheet,calc,deck,md,pdoc,cm));
    assert(!ws.tabs[0].dirty && sheet.aligned_cells.len == 0);
    assert(koffice_workspace::exec_script_json(ws,"""[{"action":"shortcut","key":"z","mods":3},{"action":"save"}]""",
        doc,sheet,calc,deck,md,pdoc,cm));
    assert(koffice_workspace::open_tab_from_disk(ws,path[..],doc,sheet,calc,deck,md,pdoc,cm) == 1);
    assert(xlsx::selection_aligned(sheet,1,1,3,2,2) && sheet.aligned_cells.len == 6 && calc.cells.len == 0);

    // A rejected operation must not even sever an existing redo branch.
    var book = opc::Book { .. };
    assert(opc::open(bytes[..],book));
    assert(opc::set_part(book,"xl/styles.xml","""<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><cellXfs count="3"><xf numFmtId="0"/><xf numFmtId="10"/><xf numFmtId="14"/></cellXfs></styleSheet>"""));
    assert(opc::set_part(book,"xl/worksheets/sheet1.xml","""<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><cols><col min="2" max="2" style="1"/></cols><sheetData><row r="2" s="2" customFormat="1"/></sheetData></worksheet>"""));
    let conflict = str(folder[..],"/冲突.xlsx");
    bytes.clear();
    assert(opc::save_book(book,bytes) && write_file_atomic(conflict[..],bytes[..]));
    assert(koffice_workspace::open_tab_from_disk(ws,conflict[..],doc,sheet,calc,deck,md,pdoc,cm) == 2);
    let setup = """[{"action":"set_cell","row":0,"col":0,"text":"first"},{"action":"set_cell","row":2,"col":0,"text":"second"},{"action":"shortcut","key":"z","mods":1},{"action":"select_range","row":1,"col":0,"rows":1,"cols":2}]""";
    assert(koffice_workspace::exec_script_json(ws,setup,doc,sheet,calc,deck,md,pdoc,cm));
    let before = ws.tabs[2];
    click.x = 591;
    for i in 2 { assert(koffice_workspace::dispatch_ui_event(ws,click,doc,sheet,calc,deck,md,pdoc,cm)); }
    click.x = x+42;
    assert(!koffice_workspace::dispatch_ui_event(ws,click,doc,sheet,calc,deck,md,pdoc,cm));
    assert(ws.last_error[..] == "unsupported_cell_alignment");
    let after = ws.tabs[2];
    assert(before.cursor == after.cursor && before.content_gen == after.content_gen && after.dirty);
    assert(after.redo_depth == 1 && after.undo_depth == 1 && calc.cells.len == 1);
    assert(after.active_row == 1 && after.active_col == 0 && after.range_row == 1 && after.range_col == 1);
    assert(koffice_workspace::exec_script_json(ws,"""[{"action":"shortcut","key":"z","mods":3}]""",
        doc,sheet,calc,deck,md,pdoc,cm));
    assert(calc.cells.len == 2 && ws.tabs[2].undo_depth == 2 && ws.tabs[2].redo_depth == 0);
}

fn test_grid_text_follows_both_alignment_axes_at_both_pixel_densities() {
    let bg = raster::hex(0xFFFFFF);
    let ink = raster::hex(0x202020);
    let col = koffice_surface::GridBand { index: 0, pos: 0, size: 120 };
    let row = koffice_surface::GridBand { index: 0, pos: 0, size: 54 };
    var text: u8[>..] = [];
    for d in 1..3 {
        var frame = raster::Canvas { dpr: d, .. };
        for h in 3 {
            for v in 3 {
                assert(raster::init(frame,120,54,bg));
                let align = xlsx::GridAlignment { horizontal: h+1, vertical: v+1 };
                koffice_surface::draw_grid_value(frame,row,col,formula::val_text("AB"),align,xlsx::GridCellStyle { .. },0,100,14,54,ink,false,text);
                let total = raster::count_non_bg_pixels(frame,0,0,120*d,54*d,bg);
                let in_area = raster::count_non_bg_pixels(frame,h*40*d,v*18*d,40*d,18*d,bg);
                assert(total > 0 && total == in_area);
            }
        }
    }
}
