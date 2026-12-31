import std;
import koffice_opc;
import koffice_formula;
import koffice_xlsx;
import koffice_raster;
import kgpui;
import koffice_surface;

fn test_xlsx_dates_formatting_validation_pivot_and_derived_dirty() {
    // 1900 / 1904 date serial round-trip (including 1900 phantom leap day serial 60)
    let s1 = xlsx::ymd_to_serial(2026, 12, 25, xlsx::DATE_1900);
    let y1, m1, d1 = xlsx::serial_to_ymd(s1, xlsx::DATE_1900);
    assert(y1 == 2026 && m1 == 12 && d1 == 25);
    let ly, lm, ld = xlsx::serial_to_ymd(60, xlsx::DATE_1900);
    assert(ly == 1900 && lm == 2 && ld == 29);
    let s4 = xlsx::ymd_to_serial(2026, 12, 25, xlsx::DATE_1904);
    let y4, m4, d4 = xlsx::serial_to_ymd(s4, xlsx::DATE_1904);
    assert(y4 == 2026 && m4 == 12 && d4 == 25);

    // Number formatting
    var fbuf: u8[>..] = [];
    xlsx::format_number(0.256, "0.0%", xlsx::DATE_1900, fbuf);
    assert(fbuf[..] == "25.6%");
    xlsx::format_number(42.5, "$#,##0.00", xlsx::DATE_1900, fbuf);
    assert(fbuf[..] == "$42.50");
    xlsx::format_number(s1, "YYYY-MM-DD", xlsx::DATE_1900, fbuf);
    assert(fbuf[..] == "2026-12-25");

    // Sheet name validation (Excel 31-char limit & forbidden characters)
    assert(xlsx::is_valid_sheet_name("Summary_2026"));
    assert(!xlsx::is_valid_sheet_name("Bad/Name"));
    assert(!xlsx::is_valid_sheet_name(""));
    assert(!xlsx::is_valid_sheet_name("ThisWorksheetNameIsWayTooLongForExcel31"));

    // Model + derived recalc dirty-state isolation + merges + pivot
    var model = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    xlsx::model_init(model, calc);
    assert(!model.dirty);
    assert(xlsx::user_set_text(model, calc, 0, 0, 0, "East"));
    assert(xlsx::user_set_number(model, calc, 0, 0, 1, 100.0));
    assert(xlsx::user_set_text(model, calc, 0, 1, 0, "West"));
    assert(xlsx::user_set_number(model, calc, 0, 1, 1, 250.0));
    assert(xlsx::user_set_text(model, calc, 0, 2, 0, "East"));
    assert(xlsx::user_set_number(model, calc, 0, 2, 1, 150.0));
    assert(xlsx::user_set_formula(model, calc, 0, 3, 1, "SUM(B1:B3)"));
    assert(model.dirty);

    // Simulate clean saved workbook, then derived recalculation must NOT mark dirty!
    model.dirty = false;
    assert(xlsx::on_derived_recalculate(model, calc) == 1);
    assert(!model.dirty);
    let idx = formula::find_cell(calc, 0, 3, 1);
    assert(idx >= 0 && calc.cells[idx].cached.num == 500.0);

    // Merge overlap rejection
    assert(xlsx::add_merge(model, 0, 5, 0, 6, 1));
    assert(!xlsx::add_merge(model, 0, 6, 1, 7, 2)); // overlaps (6,1)

    // Data validation & conditional formatting
    var dv = xlsx::DataValidation { kind: xlsx::DV_LIST, .. };
    dv.list_csv.append("East,West,North");
    assert(xlsx::check_validation(dv, "East", 0.0, false));
    assert(!xlsx::check_validation(dv, "South", 0.0, false));
    var cf = xlsx::CondFormatRule { kind: xlsx::CF_CELL_IS, threshold: 200.0, .. };
    assert(xlsx::eval_cond_format(cf, 250.0, true, ""));
    assert(!xlsx::eval_cond_format(cf, 150.0, true, ""));

    // Pivot aggregation (East = 100+150 = 250, West = 250)
    var pvt: xlsx::PivotRow[>..] = [];
    xlsx::compute_pivot(calc, 0, 0, 2, 0, 1, xlsx::PIVOT_SUM, pvt);
    assert(pvt.len == 2);
    assert(pvt[0].key[..] == "East" && pvt[0].value == 250.0 && pvt[0].count == 2);
    assert(pvt[1].key[..] == "West" && pvt[1].value == 250.0 && pvt[1].count == 1);
}

fn test_xlsx_ooxml_recalculate_import_sheets_rows_and_surface() {
    var raw: u8[>..] = [];
    assert(markup::create_blank_xlsx(raw));
    var book = opc::Book { .. };
    assert(opc::open(raw[..], book));

    // Import CSV data
    let csv = "Item,Qty,Price\nApple,4,2.5\nOrange,6,3.0\n";
    let imported, ok_imp = xlsx_ops::import_delimited(book, "/Sheet1", csv, false, 0, 0);
    assert(ok_imp && imported == 3);

    // Add formula D2 = B2*C2 and D3 = B3*C3 and D4 = SUM(D2:D3), then recalculate
    assert(xlsx_ops::set_cell_formula(book, "/Sheet1", "D2", "B2*C2"));
    assert(xlsx_ops::set_cell_formula(book, "/Sheet1", "D3", "B3*C3"));
    assert(xlsx_ops::set_cell_formula(book, "/Sheet1", "D4", "SUM(D2:D3)"));
    let eval_n, ok_rec = xlsx_ops::recalculate_book(book);
    assert(ok_rec && eval_n == 3);

    let ws_xml = opc::read(book, "xl/worksheets/sheet1.xml");
    assert(find(ws_xml, "<f>SUM(D2:D3)</f><v>28</v>") >= 0);

    // Insert 2 rows at row 2, then delete 2 rows -> round-trip back to D4
    assert(xlsx_ops::shift_rows(book, "/Sheet1", 2, 2));
    assert(find(opc::read(book, "xl/worksheets/sheet1.xml"), "<row r=\"4\">") >= 0);
    assert(xlsx_ops::shift_rows(book, "/Sheet1", 2, -2));

    // Rename & Copy sheet
    assert(xlsx_ops::rename_sheet(book, "/Sheet1", "Sales"));
    assert(xlsx_ops::copy_sheet(book, "/Sales", "SalesCopy"));
    assert(opc::index(book, "xl/worksheets/sheet2.xml") >= 0);

    // Save & reopen OPC archive cleanly
    var saved: u8[>..] = [];
    assert(opc::save_book(book, saved));
    var book2 = opc::Book { .. };
    assert(opc::open(saved[..], book2));
    assert(opc::detect_kind(book2) == opc::KIND_SPREADSHEET);

    // Controlled SpreadsheetSurface offscreen PNG render
    var model = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    xlsx::model_init(model, calc);
    var canvas = raster::Canvas { .. };
    let spec = koffice_surface::SpreadsheetSurfaceSpec { width: 1280, height: 800, theme_mode: kgpui_theme::THEME_LIGHT, .. };
    assert(koffice_surface::render_spreadsheet_surface(canvas, spec, model, calc));
    // The footer is a single 30-pixel strip. The last visible row reaches
    // the strip, whereas the trailing partial column is not interactive.
    let white = raster::hex(0xffffff);
    let green = raster::hex(0x107c41);
    assert(raster::count_non_bg_pixels(canvas, 42, 165, 97, 1, green) == 0);
    assert(raster::count_non_bg_pixels(canvas, 10, 746, 24, 18, white) > 0);
    assert(raster::count_non_bg_pixels(canvas, 1144, 145, 32, 18, white) > 0);

    // The formula bar shows the source formula, the canvas its evaluated value.
    assert(xlsx::user_set_formula(model, calc, 0, 1, 1, "123+456"));
    xlsx::on_derived_recalculate(model, calc);
    var selected = spec;
    selected.active_row = 1;
    selected.active_col = 1;
    selected.english = true;
    assert(koffice_surface::render_spreadsheet_surface(canvas, selected, model, calc));
    assert(raster::count_non_bg_pixels(canvas, 139, 190, 97, 1, green) == 0);
    assert(raster::count_non_bg_pixels(canvas, 142, 193, 50, 19, raster::hex(0xcee4d9)) > 0);
    assert(raster::count_non_bg_pixels(canvas, 165, 115, 36, 22, raster::hex(0xfafcfb)) > 0);
    assert(raster::count_non_bg_pixels(canvas, 44, 167, 93, 21, white) == 0);
    assert(koffice_surface::sheet_column_count(1280, calc, 0) == 12);
    assert(koffice_surface::sheet_column_count(420, calc, 0) == 4);
    assert(xlsx::user_set_text(model, calc, 0, 0, 12, "M1"));
    assert(koffice_surface::sheet_column_count(1280, calc, 0) == 13);
    selected.width = 420;
    selected.theme_mode = kgpui_theme::THEME_DARK;
    assert(koffice_surface::render_spreadsheet_surface(canvas, selected, model, calc));
    var png: u8[>..] = [];
    assert(raster::encode_png(canvas, png));
    assert(png.len > 100);
}

fn test_xlsx_import_rejects_ambiguous_relationships_and_shared_formulas() {
    var raw: u8[>..] = [];
    assert(markup::create_blank_xlsx(raw));
    var book = opc::Book { .. };
    assert(opc::open(raw[..],book));
    let wb = str("<workbook xmlns=\"",markup::XL_NS,"\" xmlns:r=\"urn:unrelated\"><sheets xmlns:x=\"",opc::R,
                 "\"><sheet name=\"Data\" r:id=\"decoy\" x:id=\"rId1\"/></sheets></workbook>");
    assert(opc::set_part(book,"xl/workbook.xml",wb[..]));
    let rows,ok = xlsx_ops::import_delimited(book,"/Data","a,b\n1,2",false,0,0);
    assert(ok && rows == 2);
    let part = "xl/worksheets/sheet1.xml";
    let sheet = str("<worksheet xmlns=\"",markup::XL_NS,"\"><sheetData><row r=\"1\"><c r=\"B1\">",
                    "<f t=\"shared\" si=\"0\" ref=\"B1:B2\">A1</f></c></row></sheetData></worksheet>");
    assert(opc::set_part(book,part,sheet[..]));
    let before = book.buffer.len;
    let count,applied = xlsx_ops::import_delimited(book,"/Data","1,2",false,0,0);
    assert(!applied && count == 0 && book.buffer.len == before && opc::read(book,part) == sheet[..]);
    let ambiguous = str("<workbook xmlns=\"",markup::XL_NS,"\" xmlns:r=\"",opc::R,"\"><sheets xmlns:x=\"",opc::R,
                        "\"><sheet name=\"Data\" r:id=\"rId1\" x:id=\"rId1\"/></sheets></workbook>");
    assert(opc::set_part(book,"xl/workbook.xml",ambiguous[..]));
    let _,accepted = xlsx_ops::import_delimited(book,"/Data","3",false,0,0);
    assert(!accepted && opc::read(book,part) == sheet[..]);
}

fn test_pivot_category_names_do_not_collide_after_64_bytes() {
    var model = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    xlsx::model_init(model,calc);
    let prefix = "一个很长的销售区域名称用于测试按分类汇总不会截断字符";
    let a = str(prefix,"甲");
    let b = str(prefix,"乙");
    for i in 3 {
        assert(xlsx::user_set_text(model,calc,0,i,0,if i == 1 { b[..] } else { a[..] }));
        assert(xlsx::user_set_number(model,calc,0,i,1,(i+1) as f64));
    }
    var rows: xlsx::PivotRow[>..] = [];
    xlsx::compute_pivot(calc,0,0,2,0,1,xlsx::PIVOT_SUM,rows);
    assert(rows.len == 2 && rows[0].key[..] == a[..] && rows[1].key[..] == b[..]);
    assert(rows[0].value == 4.0 && rows[1].value == 2.0);
}
