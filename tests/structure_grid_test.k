import std;
import koffice_xlsx;
import koffice_docx;
import koffice_opc;

const GRID_SHEET: const u8[:] = "xl/worksheets/sheet1.xml";

fn grid_fixture(book: opc::Book&) {
    var bytes: u8[>..] = [];
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    let sheet = str("<x:worksheet xmlns:x=\"",markup::XL_NS,"\"><x:dimension ref=\"A1:D5\"/>",
        "<x:cols><x:col min=\"2\" max=\"4\" width=\"12\" customWidth=\"1\"/></x:cols><x:sheetData>",
        "<x:row r=\"1\"><x:c r=\"A1\"><x:f>SUM($B$2:B4)+B2</x:f><x:v>2</x:v></x:c></x:row>",
        "<x:row r='2' ht='17' customHeight='1' spans=\"2:4\"><x:c r=\"B2\" s=\"0\"/><x:c r=\"D2\"><x:v>1</x:v></x:c></x:row>",
        "<x:row r=\"3\"/><x:row r=\"5\"><x:c r=\"C5\"><x:v>3</x:v></x:c></x:row></x:sheetData>",
        "<x:mergeCells count=\"1\"><x:mergeCell ref=\"B4:C4\"/></x:mergeCells>",
        "<x:conditionalFormatting sqref=\"A2:A5\"><x:cfRule priority=\"1\" type=\"expression\">",
        "<x:formula>B3&gt;2</x:formula></x:cfRule></x:conditionalFormatting>",
        "<x:dataValidations count=\"1\"><x:dataValidation type=\"custom\" sqref=\"B2:B5 D4\">",
        "<x:formula1>C4</x:formula1></x:dataValidation></x:dataValidations>",
        "<x:extLst><v:row xmlns:v=\"urn:opaque\" r=\"2\"><v:c r=\"B2\"/></v:row></x:extLst></x:worksheet>");
    assert(opc::set_part(book,GRID_SHEET,sheet[..]));
}

fn test_prefixed_rows_preserve_metadata_and_shift_formula_rules() {
    var book = opc::Book { .. };
    grid_fixture(book);
    var path: u8[>..] = [];
    assert(xlsx_ops::shift_structure(book,"/Sheet1",true,2,2,true,path) == "");
    assert(path[..] == "/Sheet1/row[2:3]");
    let src = opc::read(book,GRID_SHEET);
    assert(find(src,"<x:dimension ref=\"A1:D7\"/>") > 0);
    assert(find(src,"<x:c r=\"B4\" s=\"0\"/>") > 0);
    assert(find(src,"ht='17' customHeight='1'") > 0);
    assert(find(src,"<x:row r=\"5\"/>") > 0);
    assert(find(src,"<x:f>SUM($B$4:B6)+B4</x:f></x:c>") > 0);
    assert(find(src,"<x:mergeCell ref=\"B6:C6\"/>") > 0);
    assert(find(src,"sqref=\"B4:B7 D6\"") > 0 && find(src,"<x:formula1>C6</x:formula1>") > 0);
    assert(find(src,"<x:formula>B5") > 0);
    assert(find(src,"<v:c r=\"B2\"/>") > 0);
}

fn test_structural_column_deletion_drops_self_closed_cells_and_shrinks_bounds() {
    var book = opc::Book { .. };
    grid_fixture(book);
    assert(xlsx_ops::shift_columns(book,"Sheet1",1,-2));
    let src = opc::read(book,GRID_SHEET);
    assert(find(src,"<x:dimension ref=\"A1:B2\"/>") > 0);
    assert(find(src,"<x:c r=\"B2\"><x:v>1</x:v></x:c>") > 0);
    assert(find(src,"<x:col min=\"2\" max=\"2\" width=\"12\"") > 0);
    assert(find(src,"<x:f>SUM(#REF!)+#REF!</x:f>") > 0);
    assert(find(src,"<x:mergeCells count=\"0\">") > 0);
    assert(find(src,"<x:mergeCell ref=") < 0 && find(src,"spans=") < 0 && find(src," s=\"0\"") < 0);
    assert(find(src,"sqref=\"B4\"") > 0);
}

fn test_shift_scope_includes_local_names_and_qualified_references_only() {
    var book = opc::Book { .. };
    grid_fixture(book);
    assert(xlsx_ops::add_sheet(book,"Other") == "");
    let key = "xl/worksheets/sheet2.xml";
    let other = str("<worksheet xmlns=\"",markup::XL_NS,"\"><sheetData><row><c><f>Sheet1!B2+B2</f>",
        "<v>42</v></c></row></sheetData></worksheet>");
    assert(opc::set_part(book,key,other[..]));
    let path = "xl/workbook.xml";
    let old = str(opc::read(book,path));
    let at = find(old[..],"</sheets>")+9;
    let named = str(old[..at],"<definedNames><definedName name=\"Revenue\" localSheetId=\"0\">B2</definedName>",
        "<definedName name=\"Global\">Sheet1!B2+B2</definedName></definedNames>",old[at..]);
    assert(opc::set_part(book,path,named[..]));
    assert(xlsx_ops::shift_rows(book,"/Sheet1",2,3));
    assert(find(opc::read(book,key),"<f>Sheet1!B5+B2</f></c>") > 0);
    assert(find(opc::read(book,path),">B5</definedName>") > 0);
    assert(find(opc::read(book,path),">Sheet1!B5+B2</definedName>") > 0);
    assert(xlsx_ops::shift_rows(book,"/Other",1,1));
    assert(find(opc::read(book,key),"<row r=\"2\"><c r=\"A2\"><f>Sheet1!B5+B3</f>") > 0);
}

fn test_structure_overflow_and_invalid_counts_do_not_partially_mutate() {
    var book = opc::Book { .. };
    grid_fixture(book);
    let before = str(opc::read(book,GRID_SHEET));
    var path: u8[>..] = [];
    assert(xlsx_ops::shift_structure(book,"/Sheet1",true,1,10001,true,path) == xlsx_ops::STRUCTURE_INVALID);
    assert(xlsx_ops::shift_structure(book,"/Sheet1",false,16384,2,true,path) == xlsx_ops::STRUCTURE_INVALID);
    assert(xlsx_ops::shift_structure(book,"/Sheet1",true,1,0,false,path) == xlsx_ops::STRUCTURE_INVALID);
    assert(path.len == 0 && opc::read(book,GRID_SHEET) == before[..]);
    let high = str("<worksheet xmlns=\"",markup::XL_NS,"\"><sheetData><row r=\"1048576\"/></sheetData></worksheet>");
    assert(opc::set_part(book,GRID_SHEET,high[..]));
    assert(xlsx_ops::shift_structure(book,"/Sheet1",true,2,1,true,path) == xlsx_ops::STRUCTURE_OVERFLOW);
    assert(path.len == 0 && opc::read(book,GRID_SHEET) == high[..]);
}

fn test_internal_link_targets_shift_without_changing_external_fragments_or_text() {
    var book = opc::Book { .. };
    grid_fixture(book);
    let src = str("<worksheet xmlns=\"",markup::XL_NS,"\" xmlns:q=\"",opc::R,"\"><sheetData/><hyperlinks>",
        "<hyperlink ref=\"B2\" location=\"'Sheet1'!A$2\"/><hyperlink ref=\"C2\" location=\"A2\"/>",
        "<hyperlink ref=\"D2\" location=\"Sheet1!A2\" q:id=\"rId8\"/>",
        "<hyperlink ref=\"E2\" location=\"Sheet1!A2 notes\"/></hyperlinks></worksheet>");
    assert(opc::set_part(book,GRID_SHEET,src[..]));
    assert(xlsx_ops::shift_rows(book,"Sheet1",2,2));
    let sheet = opc::read(book,GRID_SHEET);
    assert(find(sheet,"ref=\"B4\"") > 0 && find(sheet,"!A$4\"") > 0);
    assert(find(sheet,"ref=\"C4\" location=\"A4\"") > 0);
    assert(find(sheet,"ref=\"D4\" location=\"Sheet1!A2\"") > 0);
    assert(find(sheet,"ref=\"E4\" location=\"Sheet1!A2 notes\"") > 0);
}

fn test_x14_validation_target_refused_without_changing_sheet() {
    var book = opc::Book { .. };
    grid_fixture(book);
    let src = str("<worksheet xmlns=\"",markup::XL_NS,"\"><sheetData/><extLst><ext uri=\"test\">",
        "<p:dataValidations xmlns:p=\"http://schemas.microsoft.com/office/spreadsheetml/2009/9/main\">",
        "<p:dataValidation type=\"custom\"><m:sqref xmlns:m=\"http://schemas.microsoft.com/office/excel/2006/main\">",
        "A2</m:sqref></p:dataValidation></p:dataValidations></ext></extLst></worksheet>");
    assert(opc::set_part(book,GRID_SHEET,src[..]));
    var path: u8[>..] = [];
    assert(xlsx_ops::shift_structure(book,"/Sheet1",true,2,1,true,path) == "use.office.spreadsheet_structure_unsupported");
    assert(opc::read(book,GRID_SHEET) == src[..]);
}
