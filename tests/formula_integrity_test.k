import std;
import koffice_formula;
import koffice_docx;
import koffice_opc;
import koffice_session;
import koffice_xlsx;

fn test_formula_utf8_results_and_nested_dependencies_are_complete() {
    var wb = formula::Workbook { .. };
    assert(formula::add_sheet(wb,"Data") == 0);
    assert(formula::add_sheet(wb,"Total") == 1);
    var word: u8[>..] = [];
    for i in 40 { word.append("合同"); }
    assert(formula::set_cell_value(wb,0,0,0,formula::val_text(word[..])));
    assert(formula::set_cell_formula(wb,0,0,1,"=A1&A1"));
    assert(formula::set_cell_formula(wb,1,0,0,"=CONCAT(Data!B1,Data!B1,\"尾😀\")"));
    assert(formula::set_cell_formula(wb,1,0,1,"=LEN(A1)"));
    assert(formula::set_cell_formula(wb,1,0,2,"=RIGHT(A1,3)"));
    assert(formula::set_cell_formula(wb,1,0,3,"=MID(A1,320,2)"));
    assert(formula::set_cell_formula(wb,1,0,4,"=REPT(\"好\",300)"));
    assert(formula::set_cell_formula(wb,1,0,5,"=LEFT(CONCAT(A1,A1),320)"));
    assert(formula::recalculate_all(wb) == 7 && !wb.invalid_text && wb.arguments.len == 0);
    let repeated = str(word[..],word[..],word[..],word[..]);
    assert(formula::eval_coord(wb,1,0,0,0).text[..] == str(repeated[..],"尾😀")[..]);
    assert(formula::eval_coord(wb,1,0,1,0).num == 323);
    assert(formula::eval_coord(wb,1,0,2,0).text[..] == "尾😀");
    assert(formula::eval_coord(wb,1,0,3,0).text[..] == "同尾");
    assert(formula::eval_coord(wb,1,0,4,0).text.len == 900);
    assert(formula::eval_coord(wb,1,0,5,0).text[..] == repeated[..]);
}

fn test_formula_cache_persists_escaped_text_with_no_prefix_loss() {
    var zip: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(zip) && opc::open(zip[..],book));
    let path = "xl/worksheets/sheet1.xml";
    let src = str("<worksheet xmlns=\"",markup::XL_NS,"\"><sheetData><row r=\"1\">",
        "<c r=\"A1\" t=\"inlineStr\"><is><t>x</t></is></c>",
        "<c r=\"B1\" s=\"2\"><f>A1&amp;A1</f><v>xx</v></c>",
        "<c r=\"C1\"><f>LEN(B1)</f><v>2</v></c></row></sheetData></worksheet>");
    assert(opc::set_part(book,path,src[..]));
    var word: u8[>..] = [];
    for i in 50 { word.append("中<&"); }
    var result: u8[>..] = [];
    assert(session_sheets::edit(book,0,0,0,word[..],result));
    var checks = opc::Book { .. };
    assert(opc::open(result[..],checks));
    let xml = opc::read(checks,path);
    assert(find(xml,"s=\"2\" t=\"str\"><f>A1&amp;A1</f>") >= 0);
    assert(find(xml,"<f>LEN(B1)</f><v>300</v>") >= 0);
    var sheets = ooxml::SheetList { .. };
    var wb = formula::Workbook { .. };
    assert(session_sheets::load(checks,sheets,wb));
    assert(wb.cells[1].cached.text[..] == str(word[..],word[..])[..] && xlsx_io::cache_matches(xml,wb,1));
    let broken = str(xml[..find(xml,"<v>中")],"<v>中</v></c></row></sheetData></worksheet>");
    assert(!xlsx_io::cache_matches(broken[..],wb,1));
}

fn test_formula_overflow_rejects_the_whole_edit_and_keeps_the_last_export() {
    var zip: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(zip) && opc::open(zip[..],book));
    var out: u8[>..] = [];
    assert(session_sheets::edit(book,0,0,0,"2.5",out,"set_number"));
    assert(!session_sheets::edit(book,0,0,0,"2.50",out,"set_number"));
    assert(session_sheets::edit(book,0,0,1,"=REPT(\"字\",A1)",out,"set_formula"));
    assert(session_sheets::edit(book,0,0,2,"=B1&B1",out,"set_formula"));
    let before = str(out[..]);
    assert(!session_sheets::edit(book,0,0,0,"500",out,"set_number"));
    assert(!session_sheets::edit(book,0,0,2,"=C1+1",out,"set_formula"));
    assert(!session_sheets::edit(book,0,0,2,"=SUM(A1",out,"set_formula"));
    assert(!session_sheets::edit(book,0,0,2,"=1garbage",out,"set_formula"));
    assert(!session_sheets::edit(book,0,0,2,"=1/0",out,"set_formula"));
    assert(!session_sheets::edit(book,0,0,2,"=IFERROR(REPT(\"字\",5000),0)",out,"set_formula"));
    var after: u8[>..] = [];
    assert(opc::save_book(book,after) && after[..] == before[..] && out[..] == before[..]);
}
