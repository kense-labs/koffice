import std;
import koffice_formula;
import koffice_xlsx;
import koffice_opc;

fn range_formula(calc: const formula::Workbook&, sheet: i64, row: i64, col: i64) -> const u8[:] {
    let index = formula::find_cell(calc,sheet,row,col);
    assert(index >= 0 && calc.cells[index].has_formula);
    let cell = calc.cells[index];
    return calc.formulas[cell.formula_off..cell.formula_off + cell.formula_len];
}

fn test_range_tsv_types_empty_fields_and_saved_ooxml() {
    var calc = formula::Workbook { .. };
    formula::add_sheet(calc,"First");
    formula::add_sheet(calc,"Second");
    assert(formula::set_cell_value(calc,0,0,0,formula::val_num(91.0)));
    assert(formula::set_cell_formula(calc,1,0,3,"9*9"));
    let text = "标题\t12.5\t=B1*2\t\r\n\"一\t二\"\t'007\t\"引号\"\"文本\"\t-1e2\r\n\"跨\r\n行\"\t\t=SUM(B1:C1)\t'=A1\r\n";
    let rows, cols = xlsx_range::dimensions(text);
    assert(rows == 3 && cols == 4);
    assert(xlsx_range::apply(calc,1,0,0,rows,cols,xlsx_range::PASTE,text));
    assert(formula::recalculate_all(calc) == 2);
    assert(formula::eval_coord(calc,0,0,0,0).num == 91.0);
    assert(formula::eval_coord(calc,1,0,2,0).num == 25.0);
    assert(formula::eval_coord(calc,1,0,3,0).kind == formula::VAL_BLANK);
    assert(formula::eval_coord(calc,1,1,0,0).text[..] == "一\t二");
    assert(formula::eval_coord(calc,1,1,1,0).text[..] == "007");
    assert(formula::eval_coord(calc,1,1,2,0).text[..] == "引号\"文本");
    assert(formula::eval_coord(calc,1,1,3,0).num == -100.0);
    assert(formula::eval_coord(calc,1,2,0,0).text[..] == "跨\n行");
    assert(formula::eval_coord(calc,1,2,2,0).num == 37.5);
    assert(formula::eval_coord(calc,1,2,3,0).text[..] == "=A1");

    var raw: u8[>..] = [];
    assert(markup::create_blank_xlsx(raw));
    var book = opc::Book { .. };
    assert(opc::open(raw[..],book));
    let key = "xl/worksheets/sheet1.xml";
    let src = str("<worksheet xmlns=\"",markup::XL_NS,"\"><sheetData><row r=\"1\">",
        "<c r=\"D1\" s=\"0\"><f>9*9</f><v>81</v></c></row></sheetData></worksheet>");
    assert(opc::set_part(book,key,src[..]));
    var out: u8[>..] = [];
    for r in rows {
        for c in cols {
            let idx = formula::find_cell(calc,1,r,c);
            out.clear();
            assert(idx >= 0 && xlsx_io::patch_cell(opc::read(book,key),calc,idx,false,out));
            assert(opc::set_part(book,key,out[..]));
        }
    }
    var saved: u8[>..] = [];
    assert(opc::save_book(book,saved));
    var reopened = opc::Book { .. };
    assert(opc::open(saved[..],reopened));
    let xml = opc::read(reopened,key);
    assert(find(xml,"<c r=\"D1\" s=\"0\"></c>") >= 0 && find(xml,"9*9") < 0);
    var restored = formula::Workbook { .. };
    formula::add_sheet(restored,"Result");
    var sst = xlsx_ops::SharedStringTable { .. };
    assert(xlsx_io::read_cells(xml,restored,0,sst));
    assert(formula::recalculate_all(restored) == 2);
    assert(formula::eval_coord(restored,0,0,3,0).kind == formula::VAL_BLANK);
    assert(formula::eval_coord(restored,0,2,2,0).num == 37.5);
    assert(formula::eval_coord(restored,0,1,2,0).text[..] == "引号\"文本");
}

fn test_range_fill_relative_absolute_sheet_and_quoted_references() {
    var calc = formula::Workbook { .. };
    formula::add_sheet(calc,"Base");
    assert(xlsx_range::apply(calc,0,0,0,2,2,0,"1\t2\n3\t4\n"));
    assert(xlsx_range::apply(calc,0,2,3,2,2,1,"=A1+$B1+A$1+$B$1"));
    assert(range_formula(calc,0,2,3) == "A1+$B1+A$1+$B$1");
    assert(range_formula(calc,0,2,4) == "B1+$B1+B$1+$B$1");
    assert(range_formula(calc,0,3,3) == "A2+$B2+A$1+$B$1");
    assert(range_formula(calc,0,3,4) == "B2+$B2+B$1+$B$1");
    assert(formula::recalculate_all(calc) == 4);
    assert(formula::eval_coord(calc,0,2,3,0).num == 6.0);
    assert(formula::eval_coord(calc,0,3,4,0).num == 12.0);

    let source = "=SUM(A1:$B3)+Q1!A1+'Q1''s'!B$2+LOG10(A2)+1E3+Table1[A1]+\"A1\"";
    assert(xlsx_range::apply(calc,0,6,1,2,2,1,source));
    assert(range_formula(calc,0,7,2) == "SUM(B2:$B4)+Q1!B2+'Q1''s'!C$2+LOG10(B3)+1E3+Table1[A1]+\"A1\"");
    assert(xlsx_range::apply(calc,0,6,1,2,2,1,"填充"));
    assert(formula::eval_coord(calc,0,7,2,0).text[..] == "填充");
    assert(xlsx_range::apply(calc,0,6,1,2,2,1,""));
    assert(formula::eval_coord(calc,0,7,2,0).kind == formula::VAL_BLANK);
}

fn test_range_validation_preserves_original_model() {
    var calc = formula::Workbook { .. };
    formula::add_sheet(calc,"Data");
    assert(formula::set_cell_formula(calc,0,0,0,"3*5"));
    let size = calc.formulas.len;
    let hash_size = calc.hash_vals.len;
    let a, b = xlsx_range::dimensions("\t\r\n");
    assert(a == 1 && b == 2);
    let c, d = xlsx_range::dimensions("abc\t1\nragged");
    assert(c == 0 && d == 0);
    assert(!xlsx_range::apply(calc,0,0,0,1,2,0,"=1+1\t="));
    assert(!xlsx_range::apply(calc,0,0,0,1,2,0,"1\t\"unclosed"));
    assert(!xlsx_range::apply(calc,0,0,0,1,2,0,"1\t2\t3"));
    assert(!xlsx_range::apply(calc,0,0,0,1,2,1,"=XFD1"));
    assert(!xlsx_range::apply(calc,0,0,0,2,1,1,"=A1048576"));
    assert(!xlsx_range::apply(calc,0,0,0,1,1,3,"1"));
    assert(!xlsx_range::apply(calc,0,0,0,1,1025,1,"1"));
    assert(!xlsx_range::apply(calc,1,0,0,1,1,0,"1"));
    assert(!xlsx_range::apply(calc,0,formula::MAX_ROWS-1,0,2,1,1,"2"));
    assert(!xlsx_range::apply(calc,0,0,formula::MAX_COLS-1,1,2,1,"2"));
    var huge: u8[>..] = [];
    huge.resize(257,'x');
    let oversized = str("3\t",huge[..]);
    assert(!xlsx_range::apply(calc,0,0,0,1,2,0,oversized[..]));
    huge.resize(16385,'x');
    assert(!xlsx_range::apply(calc,0,0,0,1,1,0,huge[..]));
    assert(calc.cells.len == 1 && calc.formulas.len == size && calc.hash_vals.len == hash_size);
    assert(range_formula(calc,0,0,0) == "3*5" && formula::eval_coord(calc,0,0,0,0).num == 15.0);
    assert(formula::find_cell(calc,0,0,1) < 0);
    assert(xlsx_range::apply(calc,0,0,0,32,32,1,"4"));
    assert(calc.cells.len == 1024 && formula::eval_coord(calc,0,31,31,0).num == 4.0);
}
