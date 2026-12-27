import std;
import koffice_docx;
import koffice_opc;
import koffice_xlsx;

const WORKBOOK: const u8[:] = "xl/workbook.xml";
const GRID: const u8[:] = "xl/worksheets/sheet1.xml";
const OTHER: const u8[:] = "xl/worksheets/sheet2.xml";

fn arrange_fixture(book: opc::Book&) {
    var bytes: u8[>..] = [];
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    let src = str("<x:worksheet xmlns:x=\"",markup::XL_NS,"\"><x:sheetData>",
        "<x:row r=\"1\" ht=\"32\"><x:c r=\"A1\"><x:v>41</x:v></x:c><x:c r=\"C1\" s=\"0\"/></x:row>",
        "<x:row r=\"2\"><x:c r=\"B2\"><x:v>42</x:v></x:c></x:row>",
        "<x:row r=\"3\"><x:c r=\"A3\"><x:v>43</x:v></x:c></x:row></x:sheetData></x:worksheet>");
    assert(opc::set_part(book,GRID,src[..]));
}

fn test_xlsx_reorder_rows_rewrite_addresses_and_keep_row_properties() {
    var book = opc::Book { .. };
    arrange_fixture(book);
    var a: u8[>..] = [];
    var b: u8[>..] = [];
    var changed = false;
    let pos = ooxml_rich::BlockPosition { .. };
    assert(xlsx_arrange::edit(book,"swap","/Sheet1/row[1]","",pos,"/Sheet1/row[3]",a,b,changed) == "");
    assert(changed && a[..] == "/Sheet1/row[3]" && b[..] == "/Sheet1/row[1]");
    let src = opc::read(book,GRID);
    assert(find(src,"<x:row r=\"3\" ht=\"32\"><x:c r=\"A3\"><x:v>41") >= 0);
    assert(find(src,"<x:c r=\"C3\" s=\"0\"/>") >= 0);
    assert(xlsx_arrange::edit(book,"copy","/Sheet1/row[1]","/Sheet1",pos,"",a,b,changed) == "");
    assert(changed && a[..] == "/Sheet1/row[2]" && find(opc::read(book,GRID),"r=\"C4\"") > 0);
    let after = ooxml_rich::BlockPosition { anchor:"/Sheet1/row[3]", after:true, .. };
    assert(xlsx_arrange::edit(book,"move","/Sheet1/row[1]","",after,"",a,b,changed) == "");
    assert(changed && a[..] == "/Sheet1/row[3]" && find(opc::read(book,GRID),"r=\"B2\"") > 0);
}

fn test_xlsx_remove_reversed_rectangle_preserves_unselected_cells_and_rejects_empty_target() {
    var book = opc::Book { .. };
    arrange_fixture(book);
    var a: u8[>..] = [];
    var b: u8[>..] = [];
    var changed = false;
    let pos = ooxml_rich::BlockPosition { .. };
    assert(xlsx_arrange::edit(book,"remove","/Sheet1/B2:A1","",pos,"",a,b,changed) == "");
    let saved = str(opc::read(book,GRID));
    assert(changed && find(saved[..],"r=\"A1\"") < 0 && find(saved[..],"r=\"B2\"") < 0);
    assert(find(saved[..],"r=\"C1\"") > 0 && find(saved[..],"r=\"A3\"") > 0);
    assert(xlsx_arrange::edit(book,"remove","/Sheet1/A1","",pos,"",a,b,changed) == "use.office.node_not_found");
    assert(!changed && opc::read(book,GRID) == saved[..]);
    assert(xlsx_arrange::edit(book,"remove","/Sheet1","",pos,"",a,b,changed) == "use.office.spreadsheet_last_sheet");
}

fn test_xlsx_remove_tab_keeps_remaining_scope_and_rewrites_only_real_references() {
    var book = opc::Book { .. };
    arrange_fixture(book);
    assert(xlsx_ops::add_sheet(book,"Other") == "");
    let wb = opc::read(book,WORKBOOK);
    let at = find(wb,"</sheets>")+9;
    let names = str(wb[..at],"<definedNames><definedName name=\"Local\" localSheetId=\"0\">Sheet1!A1</definedName>",
        "<definedName name=\"Keep\" localSheetId=\"1\">Other!B5</definedName>",
        "<definedName name=\"Global\">Sheet1!B1</definedName></definedNames>",wb[at..]);
    assert(opc::set_part(book,WORKBOOK,names[..]));
    let sheet = str("<worksheet xmlns=\"",markup::XL_NS,"\"><sheetData><row r=\"1\"><c r=\"B1\">",
        "<f>'Sheet1'!A1+LEN(\"Sheet1!A1\")+[1]Sheet1!B2</f><v>99</v></c></row></sheetData></worksheet>");
    assert(opc::set_part(book,OTHER,sheet[..]));
    var a: u8[>..] = [];
    var b: u8[>..] = [];
    var changed = false;
    let pos = ooxml_rich::BlockPosition { .. };
    assert(xlsx_arrange::edit(book,"remove","/Sheet1","",pos,"",a,b,changed) == "");
    var bytes: u8[>..] = [];
    var reopened = opc::Book { .. };
    assert(changed && opc::save_book(book,bytes) && opc::open(bytes[..],reopened));
    assert(opc::index(reopened,GRID) < 0);
    let other = opc::read(reopened,OTHER);
    assert(find(other,"#REF!A1+LEN(\"Sheet1!A1\")+[1]Sheet1!B2") > 0 && find(other,"<v>") < 0);
    let saved = opc::read(reopened,WORKBOOK);
    assert(find(saved,"Local") < 0 && find(saved,"localSheetId=\"0\">Other!B5") > 0 && find(saved,"#REF!B1") > 0);
}

fn test_xlsx_swap_distant_tabs_and_reject_ambiguous_reference_without_partial_removal() {
    var book = opc::Book { .. };
    arrange_fixture(book);
    assert(xlsx_ops::add_sheet(book,"Other") == "" && xlsx_ops::add_sheet(book,"Last") == "");
    var a: u8[>..] = [];
    var b: u8[>..] = [];
    var changed = false;
    let pos = ooxml_rich::BlockPosition { .. };
    assert(xlsx_arrange::edit(book,"swap","/Last","",pos,"/sheet1",a,b,changed) == "");
    var sheets = ooxml::SheetList { .. };
    assert(changed && ooxml::list_sheets(book,sheets) && ooxml::sheet_name(sheets,0) == "Last");
    assert(ooxml::sheet_name(sheets,1) == "Other" && ooxml::sheet_name(sheets,2) == "Sheet1");
    let other = str("<worksheet xmlns=\"",markup::XL_NS,"\"><sheetData><row r=\"1\"><c r=\"B1\">",
        "<f>SUM(Last:Sheet1!B1)</f></c></row></sheetData></worksheet>");
    assert(opc::set_part(book,OTHER,other[..]));
    let prev = str(opc::read(book,WORKBOOK));
    assert(xlsx_arrange::edit(book,"remove","/Sheet1","",pos,"",a,b,changed) == "use.office.spreadsheet_reference_rewrite_failed");
    assert(!changed && opc::read(book,WORKBOOK) == prev[..] && opc::index(book,GRID) >= 0);
}
