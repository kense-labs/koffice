import std;
import kgpui;
import koffice_docx;
import koffice_opc;
import koffice_formula;
import koffice_xlsx;
import koffice_surface;

fn test_sparse_navigation_to_last_cell_keeps_frozen_bands_and_uses_zoomed_hit_testing() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    let src = str("<worksheet xmlns=\"",markup::XL_NS,"\"><sheetViews><sheetView workbookViewId=\"0\">",
        "<pane xSplit=\"1\" ySplit=\"1\" topLeftCell=\"B2\" activePane=\"bottomRight\" state=\"frozen\"/>",
        "</sheetView></sheetViews><cols><col min=\"1\" max=\"1\" width=\"20\"/>",
        "<col min=\"2\" max=\"16383\" hidden=\"1\"/></cols><sheetData><row r=\"1\" ht=\"40\"/>",
        "<row r=\"2\" hidden=\"1\"/><row r=\"1048576\"><c r=\"XFD1048576\"><v>42</v></c></row>",
        "</sheetData></worksheet>");
    assert(opc::set_part(book,"xl/worksheets/sheet1.xml",src[..]));
    var model = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    assert(koffice_workspace::read_xlsx(book,model,calc));
    assert(model.grid_panes.len == 1 && model.grid_panes[0].cols == 1 && model.grid_panes[0].rows == 1);
    let lo = koffice_surface::office_layout(960,640,false,kgpui_theme::SURFACE_SPREADSHEET);
    var rows: koffice_surface::GridBand[>..] = [];
    var cols: koffice_surface::GridBand[>..] = [];
    for zoom in [25,100,150,400] {
        var view = koffice_surface::SheetOrigin { .. };
        let y,x = koffice_surface::sheet_axes(lo,model,zoom,view);
        let prev,_ = koffice_surface::visible_band(x,model.column_dimensions[..],16382,-1);
        let next,_ = koffice_surface::visible_band(x,model.column_dimensions[..],1,1);
        assert(prev == 0 && next == 16383);
        view.row = koffice_surface::reveal_band(y,model.row_dimensions[..],1048575);
        view.col = koffice_surface::reveal_band(x,model.column_dimensions[..],16383);
        koffice_surface::grid_layout_at(lo,model,calc,zoom,view,rows,cols);
        assert(cols.len == 2 && cols[0].index == 0 && cols[1].index == 16383);
        assert(rows.len > 1 && rows[0].index == 0 && rows[1].index >= 1048400);
        let last = rows[rows.len-1];
        assert(last.index == 1048575 && last.pos+last.size <= lo.status_bar.y);
        let row,col = koffice_surface::grid_hit(lo,cols[1].pos,last.pos,rows[..],cols[..]);
        assert(row == last.index && col == 16383);
        let a,b = koffice_surface::grid_hit(lo,cols[1].pos-1,rows[1].pos-1,rows[..],cols[..]);
        assert(a == 0 && b == 0);
    }
    assert(!model.dirty && opc::read(book,"xl/worksheets/sheet1.xml") == src[..]);
}

fn test_navigation_hidden_coordinates_fail_when_no_visible_intersection_exists() {
    let axis = koffice_surface::GridAxis { sheet:0, limit:formula::MAX_ROWS, pitch:25, zoom:100,
        frozen:0, first:0, start:165, end:436 };
    let hidden = [xlsx::SheetDimension { sheet:0, first:0, after:formula::MAX_ROWS, pitch:0 }];
    assert(koffice_surface::initial_grid_index(axis,hidden[..]) == -1);
    assert(koffice_surface::navigation_index(axis,hidden[..],0,1) == -1);
    assert(koffice_surface::navigation_index(axis,hidden[..],500000,0) == -1);
    assert(koffice_surface::navigation_index(axis,hidden[..],1048575,-1) == -1);
    assert(koffice_surface::scroll_bands(axis,hidden[..],-4096) == 0);
    let partial = [xlsx::SheetDimension { sheet:0, first:1, after:formula::MAX_ROWS, pitch:0 }];
    assert(koffice_surface::navigation_index(axis,partial[..],1048575,1) == 0);
    assert(koffice_surface::navigation_index(axis,partial[..],0,-1) == 0);
}
