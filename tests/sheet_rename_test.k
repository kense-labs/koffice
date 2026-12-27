import std;
import koffice_docx;
import koffice_opc;
import koffice_xlsx;

const RENAME_BOOK: const u8[:] = "xl/workbook.xml";
const RENAME_ONE: const u8[:] = "xl/worksheets/sheet1.xml";
const RENAME_TWO: const u8[:] = "xl/worksheets/sheet2.xml";

fn rename_fixture(book: opc::Book&) {
    var bytes: u8[>..] = [];
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    assert(xlsx_ops::add_sheet(book,"Other") == "");
    assert(xlsx_ops::add_named_range(book,"Revenue","'Sheet1'!$A$2"));
}

fn test_rename_sheet_updates_references_preserving_literal_external_and_view_state() {
    var book = opc::Book { .. };
    rename_fixture(book);
    let snap = str(opc::read(book,RENAME_BOOK));
    let at = find(snap[..],"<sheet name=\"Sheet1\"");
    assert(at > 0);
    let wb = str(snap[..at],"<sheet xmlns:f=\"urn:custom\" f:name=\"Sheet1\" name='Sheet1'",snap[at+20..]);
    assert(opc::set_part(book,RENAME_BOOK,wb[..]));
    let source = str("<x:worksheet xmlns:x=\"",markup::XL_NS,"\"><x:sheetViews><x:sheetView tabSelected=\"1\" ",
        "workbookViewId=\"0\"/></x:sheetViews><x:sheetData><x:row r=\"1\"><x:c r=\"A1\"><x:f>",
        "Sheet1!B2+LEN(\"Sheet1!C3\")+[1]Sheet1!B2</x:f><x:v>12</x:v></x:c></x:row></x:sheetData></x:worksheet>");
    let other = str("<worksheet xmlns=\"",markup::XL_NS,"\"><sheetData><row r=\"1\"><c r=\"A1\"><f>",
        "'Sheet1'!A1+Sheet10!B3</f></c></row></sheetData><hyperlinks>",
        "<hyperlink ref=\"B2\" location=\"'Sheet1'!A2\"/></hyperlinks></worksheet>");
    assert(opc::set_part(book,RENAME_ONE,source[..]));
    assert(opc::set_part(book,RENAME_TWO,other[..]));
    assert(xlsx_ops::rename_sheet_error(book,"/sHeEt1","Q Bob's") == "");
    let renamed = opc::read(book,RENAME_BOOK);
    assert(find(renamed,"f:name=\"Sheet1\"") > 0);
    assert(find(renamed,"'Q Bob''s'!$A$2") > 0);
    let first = opc::read(book,RENAME_ONE);
    assert(find(first,"'Q Bob''s'!B2+LEN(\"Sheet1!C3\")+[1]Sheet1!B2") > 0);
    assert(find(first,"tabSelected=\"1\"") > 0 && find(first,"<x:v>12</x:v>") > 0);
    let second = opc::read(book,RENAME_TWO);
    assert(find(second,"'Q Bob''s'!A1+Sheet10!B3") > 0 && find(second,"!A2\"") > 0);
    assert(find(second,"Sheet1'!A2") < 0);
}

fn test_rename_sheet_rejects_only_sheet_name_conflicts_and_invalid_names() {
    var book = opc::Book { .. };
    rename_fixture(book);
    let before = str(opc::read(book,RENAME_BOOK));
    assert(xlsx_ops::rename_sheet_error(book,"Sheet1","oThEr") == "use.office.spreadsheet_sheet_exists");
    assert(xlsx_ops::rename_sheet_error(book,"Sheet1","sheet1") == "use.office.spreadsheet_sheet_exists");
    assert(xlsx_ops::rename_sheet_error(book,"Sheet1","'Bad") == "use.office.spreadsheet_sheet_name_invalid");
    assert(xlsx_ops::rename_sheet_error(book,"/Missing","Next") == "use.office.node_not_found");
    assert(xlsx_ops::rename_sheet(book,"/Sheet1","Sheet1"));
    assert(opc::read(book,RENAME_BOOK) == before[..]);
    assert(xlsx_ops::rename_sheet(book,"/Sheet1","Revenue"));
    assert(xlsx_ops::rename_sheet(book,"Revenue","History"));
    assert(find(opc::read(book,RENAME_BOOK),"name=\"Revenue\">'History'!$A$2") > 0);
}

fn test_rename_refuses_ambiguous_3d_reference_atomically() {
    var book = opc::Book { .. };
    rename_fixture(book);
    let before = str(opc::read(book,RENAME_BOOK));
    let formula = str("<worksheet xmlns=\"",markup::XL_NS,"\"><sheetData><row><c><f>",
        "SUM(Sheet1:Other!A1)</f></c></row></sheetData></worksheet>");
    assert(opc::set_part(book,RENAME_TWO,formula[..]));
    assert(xlsx_ops::rename_sheet_error(book,"/Sheet1","New") == "use.office.spreadsheet_reference_rewrite_failed");
    assert(opc::read(book,RENAME_BOOK) == before[..] && opc::read(book,RENAME_TWO) == formula[..]);
}
