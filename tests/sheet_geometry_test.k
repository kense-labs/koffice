import std;
import os;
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
import koffice_sdk;

fn geometry_workbook(data: u8[>..]&) {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    let src = str("<x:worksheet xmlns:x=\"",markup::XL_NS,"\" xmlns:z=\"urn:extra\">",
        "<x:cols><x:col min=\"1\" max=\"1\" width=\"20\" customWidth=\"1\"/><x:col min=\"2\" max=\"2\" hidden=\"true\"/>",
        "<z:col min=\"3\" max=\"3\" hidden=\"1\"/></x:cols><x:sheetData>",
        "<x:row r=\"1\" ht=\"40\" customHeight=\"1\"><x:c r=\"B1\"><x:v>1234</x:v></x:c></x:row>",
        "<x:row r=\"2\" hidden=\"1\"><x:c r=\"A2\"><x:v>5678</x:v></x:c></x:row>",
        "<x:row r=\"3\"><x:c r=\"C3\"><x:v>7</x:v></x:c></x:row>",
        "</x:sheetData><x:extLst><z:extension/></x:extLst></x:worksheet>");
    assert(opc::set_part(book,"xl/worksheets/sheet1.xml",src[..]));
    assert(opc::save_book(book,data));
}

fn test_sheet_geometry_sdk_hits_visible_cell_after_hidden_rows_and_columns() {
    var bytes: u8[>..] = [];
    geometry_workbook(bytes);
    var rt = office::OfficeRuntime { .. };
    assert(office::initialize(rt) > 0);
    let id = office::open_bytes(rt,"xlsx",bytes[..]);
    let view = office::create_viewer(rt,id);
    assert(view > 0 && office::mount(rt,view,960,560) == 0);
    var out: u8[>..] = [];
    assert(office::editor_pointer(rt,view,id,0,163,206,0) == 0);
    assert(office::editor_selection(rt,view,out) == 0 && find(out[..],"\"address\":\"C3\"") > 0);
    assert(find(out[..],"\"x\":163,\"y\":206") > 0);
    assert(office::editor_pointer(rt,view,id,0,162,205,0) == 0);
    assert(office::editor_selection(rt,view,out) == 0 && find(out[..],"\"address\":\"A1\"") > 0);
    assert(find(out[..],"\"cellWidth\":121,\"cellHeight\":41") > 0);
    assert(office::configure(rt,view,false,false,true) == 0);
    assert(office::editor_pointer(rt,view,id,0,163,131,0) == 0);
    assert(office::editor_selection(rt,view,out) == 0 && find(out[..],"\"x\":163,\"y\":131") > 0);
    let blank = office::create_document(rt,"xlsx");
    assert(office::set_session(rt,view,blank) == 0);
    assert(office::editor_pointer(rt,view,blank,0,163,131,0) == 0);
    assert(office::editor_selection(rt,view,out) == 0 && find(out[..],"\"address\":\"B2\"") > 0);
}

fn test_sheet_geometry_zoom_selection_and_reopen_preserve_source() {
    var source: u8[>..] = [];
    geometry_workbook(source);
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-grid-", folder));
    let path = str(folder[..], "/尺寸 表.xlsx");
    assert(write_file_atomic(path[..],source[..]));
    var ws = koffice_workspace::DesktopWorkspace { width:1280,height:800,.. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdoc = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    assert(koffice_workspace::open_tab_from_disk(ws,path[..],doc,sheet,calc,deck,md,pdoc,cm) == 0);
    var canvas = raster::Canvas { .. };
    let green = raster::hex(0x107c41);
    let white = raster::hex(0xffffff);
    for step in 3 {
        if step == 1 {
            for i in 5 { assert(koffice_workspace::command(ws,doc,sheet,calc,deck,md,pdoc,cm,ui_shortcuts::CMD_ZOOM_IN)); }
            assert(ws.tabs[0].zoom_pct == 150);
        }
        var rows: koffice_surface::GridBand[>..] = [];
        var cols: koffice_surface::GridBand[>..] = [];
        let lo = koffice_surface::office_layout(ws.width,ws.height,ws.tabs[ws.active_tab].ribbon.collapsed,kgpui_theme::SURFACE_SPREADSHEET);
        koffice_surface::grid_layout_at(lo,sheet,calc,ws.tabs[ws.active_tab].zoom_pct,ws.tabs[ws.active_tab].sheet_origin,rows,cols);
        var x = 0;
        var y = 0;
        var w = 0;
        for band in cols { if band.index == 2 { x = band.pos+band.size/2; w = band.size; } }
        for band in rows { if band.index == 2 { y = band.pos+band.size/2; } }
        assert(x > 0 && y > 0 && w > 0);
        let click = kgpui_input::UiEvent { kind:kgpui_input::EVT_MOUSE_DOWN,x:x,y:y,.. };
        assert(koffice_workspace::dispatch_ui_event(ws,click,doc,sheet,calc,deck,md,pdoc,cm));
        assert(sheet.active_row == 2 && sheet.active_col == 2);
        assert(koffice_workspace::render_active_frame(ws,canvas,doc,sheet,calc,deck,md,pdoc,cm));
        // Hidden row and column bands remain part of the model while the
        // dynamic geometry selects the visible C3 cell.
        assert(sheet.row_dimensions.len > 0 && sheet.column_dimensions.len > 0);
        assert(!ws.tabs[ws.active_tab].dirty);
        if step == 1 {
            var disk: u8[>..] = [];
            assert(read_file(path[..],disk) && disk[..] == source[..]);
            let actions = """[{"action":"set_cell","row":2,"col":2,"number":"9"},{"action":"save"}]""";
            assert(koffice_workspace::exec_script_json(ws,actions,doc,sheet,calc,deck,md,pdoc,cm));
            disk.clear();
            var book = opc::Book { .. };
            assert(read_file(path[..],disk) && opc::open(disk[..],book));
            let saved = opc::read(book,"xl/worksheets/sheet1.xml");
            assert(find(saved,"width=\"20\"") >= 0 && find(saved,"ht=\"40\"") >= 0);
            assert(find(saved,"hidden=\"true\"") >= 0 && find(saved,"hidden=\"1\"") >= 0);
            assert(find(saved,"<z:extension/>") >= 0);
            assert(koffice_workspace::open_tab_from_disk(ws,path[..],doc,sheet,calc,deck,md,pdoc,cm) == 1);
            assert(formula::eval_coord(calc,0,0,1,0).num == 1234.0 && formula::eval_coord(calc,0,1,0,0).num == 5678.0);
            assert(formula::eval_coord(calc,0,2,2,0).num == 9.0);
        }
    }
    assert(os::remove_dir_all(folder[..]));
}

fn test_sheet_geometry_sparse_hidden_interval_and_clipped_last_column() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    let src = str("<worksheet xmlns=\"",markup::XL_NS,"\"><cols>",
        "<col min=\"1\" max=\"1\" width=\"8.43\"/><col min=\"2\" max=\"16383\" hidden=\"1\"/>",
        "<col min=\"16384\" max=\"16384\" width=\"100\"/></cols><sheetData>",
        "<row r=\"1\" hidden=\"1\"/><row r=\"2\"><c r=\"XFD2\"><v>42</v></c></row>",
        "</sheetData></worksheet>");
    assert(opc::set_part(book,"xl/worksheets/sheet1.xml",src[..]));
    var model = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    assert(koffice_workspace::read_xlsx(book,model,calc));
    assert(model.column_dimensions.len == 3 && model.row_dimensions.len == 1);
    let layout = koffice_surface::office_layout(640,480,false,kgpui_theme::SURFACE_SPREADSHEET);
    var rows: koffice_surface::GridBand[>..] = [];
    var cols: koffice_surface::GridBand[>..] = [];
    koffice_surface::grid_layout(layout,model,calc,100,rows,cols);
    // SheetJS infers 14-pixel digits for 8.43, yielding 118 plus a grid line.
    assert(cols.len == 2 && cols[0].size == 119 && cols[1].index == 16383);
    let row,col = koffice_surface::grid_hit(layout,639,165,rows[..],cols[..]);
    assert(row == 1 && col == 16383);
    let outside,other = koffice_surface::grid_hit(layout,640,165,rows[..],cols[..]);
    assert(outside == -1 && other == -1);
    koffice_surface::grid_layout(layout,model,calc,25,rows,cols);
    assert(cols[0].size == 30 && rows[0].size == 6);
    koffice_surface::grid_layout(layout,model,calc,400,rows,cols);
    assert(cols[0].size == 476 && rows[0].size == 100);
}
