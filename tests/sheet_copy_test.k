import std;
import koffice_docx;
import koffice_opc;
import koffice_xlsx;

const SOURCE_SHEET: const u8[:] = "xl/worksheets/sheet1.xml";
const SOURCE_REL: const u8[:] = "xl/worksheets/_rels/sheet1.xml.rels";
const SECOND_SHEET: const u8[:] = "xl/worksheets/sheet2.xml";

fn blank_copy_fixture(book: opc::Book&) {
    var bytes: u8[>..] = [];
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
}

fn test_copy_sheet_rewrites_only_qualified_references() {
    var refs = xlsx_ops::SheetReferences { .. };
    refs.old.append("Sheet1");
    refs.name.append("Q Bob's");
    let raw = "SUM(Sheet1!A1,'Sheet1'!$C$2,Sheet10!A1,'[1]Sheet1'!A1,[2]Sheet1!A1,\"Sheet1!A1\",[Sheet1!A1])";
    var edited: u8[>..] = [];
    assert(xlsx_ops::copy_formula(raw,refs,edited));
    assert(edited[..] == "SUM('Q Bob''s'!A1,'Q Bob''s'!$C$2,Sheet10!A1,'[1]Sheet1'!A1,[2]Sheet1!A1,\"Sheet1!A1\",[Sheet1!A1])");
    var rejected: u8[>..] = [];
    assert(!xlsx_ops::copy_formula("SUM(Sheet1:Other!A1)",refs,rejected));
    assert(!xlsx_ops::copy_formula("SUM('Sheet1:Other'!A1)",refs,rejected));
}

fn test_copy_table_ids_and_structured_references_are_private() {
    var book = opc::Book { .. };
    blank_copy_fixture(book);
    var edit = xlsx_ops::TableEdit { .. };
    var table = ooxml::Table { .. };
    var filter = ooxml::AutoFilter { .. };
    assert(xlsx_ops::open_table(book,"/Sheet1",true,edit,table,filter) == "");
    table.name.append("Sales");
    table.refs.append("A1:B4");
    ooxml::append_table_column(table,"Label");
    ooxml::append_table_column(table,"Qty");
    assert(ooxml::append_filter_json("{\"column\":0,\"criteria\":{\"type\":\"values\",\"values\":[\"East\",\"West\"]}}",filter) == "");
    assert(xlsx_ops::save_table(book,edit,table,filter,false) == "");
    let before = str(opc::read(book,SOURCE_SHEET));
    let at = find(before[..],"</sheetData>");
    assert(at > 0);
    let original = str(before[..at],"<row r=\"2\"><c r=\"D2\"><f>SUM(Sales[Qty])+Sheet1!B2+",
        "LEN(\"Sales[Qty]\")+SUM(Sales2[Qty])</f></c></row>",before[at..]);
    assert(opc::set_part(book,SOURCE_SHEET,original[..]));
    let base = str(opc::read(book,"xl/tables/table1.xml"));
    assert(xlsx_ops::copy_sheet(book,"/Sheet1","Data"));
    assert(xlsx_ops::copy_sheet(book,"/Sheet1","More",1));
    assert(opc::read(book,SOURCE_SHEET) == original[..]);
    assert(opc::read(book,"xl/tables/table1.xml") == base[..]);
    let copy = opc::read(book,SECOND_SHEET);
    assert(find(copy,"SUM(Sales_Copy[Qty])") > 0);
    assert(find(copy,"LEN(\"Sales[Qty]\")+SUM(Sales2[Qty])") > 0);
    assert(find(opc::read(book,"xl/worksheets/sheet3.xml"),"SUM(Sales_Copy4[Qty])") > 0);
    var clone = ooxml::Table { .. };
    var criteria = ooxml::AutoFilter { .. };
    assert(ooxml::sheet_table(book,SECOND_SHEET,1,clone,criteria));
    assert(clone.id == 2 && clone.name[..] == "Sales_Copy" && criteria.values.len == 2);
    assert(ooxml::filter_value(criteria,1) == "West");
}

fn test_copy_refusal_is_atomic_for_unknown_or_missing_relationships() {
    var book = opc::Book { .. };
    blank_copy_fixture(book);
    let original = str(opc::read(book,"xl/workbook.xml"));
    for i in 3 {
        let kind = if i == 0 { "pivotTable" } else if i == 1 { "oleObject" } else { "drawing" };
        let rels = opc::relations(str("<Relationship Id=\"rId6\" Type=\"",opc::R,"/",kind,"\" Target=\"../missing.xml\"/>")[..]);
        assert(opc::set_part(book,SOURCE_REL,rels[..]));
        let n = book.parts.len;
        let issue = xlsx_ops::copy_sheet_error(book,"/Sheet1","Clone",1);
        assert(issue == (if i == 0 { "use.office.spreadsheet_copy_pivot_unsupported" }
                         else if i == 1 { xlsx_ops::COPY_REL } else { xlsx_ops::COPY_INVALID }));
        assert(book.parts.len == n && opc::index(book,SECOND_SHEET) < 0);
        assert(opc::read(book,SOURCE_REL) == rels[..] && opc::read(book,"xl/workbook.xml") == original[..]);
    }
}

fn test_copy_refuses_3d_name_without_shifting_original_scope() {
    var book = opc::Book { .. };
    blank_copy_fixture(book);
    assert(xlsx_ops::add_sheet(book,"Other") == "");
    let key = "xl/workbook.xml";
    let wb = str(opc::read(book,key));
    let at = find(wb[..],"</sheets>")+9;
    let scoped = str(wb[..at],"<definedNames><definedName name=\"Cost\" localSheetId=\"0\">",
        "SUM(Sheet1:Other!A2)</definedName></definedNames>",wb[at..]);
    assert(opc::set_part(book,key,scoped[..]));
    let n = book.buffer.len;
    assert(xlsx_ops::copy_sheet_error(book,"/Sheet1","Clone",1) == xlsx_ops::COPY_FORMULA);
    assert(book.buffer.len == n && opc::read(book,key) == scoped[..]);
}

fn test_copy_rejects_dangling_ids_even_without_relationship_part() {
    var book = opc::Book { .. };
    blank_copy_fixture(book);
    let src = str("<worksheet xmlns=\"",markup::XL_NS,"\"><sheetData/><drawing xmlns:i=\"",
        opc::R,"\" i:id=\"rId8\"/></worksheet>");
    assert(opc::set_part(book,SOURCE_SHEET,src[..]));
    let n = book.parts.len;
    assert(xlsx_ops::copy_sheet_error(book,"/Sheet1","New",1) == xlsx_ops::COPY_INVALID);
    assert(book.parts.len == n && opc::read(book,SOURCE_SHEET) == src[..]);
    let rels = opc::relations(str("<Relationship Id=\"rId8\" Type=\"",opc::R,
        "/hyperlink\" TargetMode=\"External\" Target=\"https://example.org\"/>")[..]);
    assert(opc::set_part(book,SOURCE_REL,rels[..]));
    assert(xlsx_ops::copy_sheet_error(book,"/Sheet1","New",1) == xlsx_ops::COPY_INVALID);
    assert(book.parts.len == n+1 && opc::index(book,SECOND_SHEET) < 0);
}

fn test_copy_preserves_foreign_attributes_and_shared_embedded_media() {
    var book = opc::Book { .. };
    blank_copy_fixture(book);
    let source = str("<worksheet xmlns=\"",markup::XL_NS,"\" xmlns:i=\"",opc::R,
        "\"><sheetData/><drawing i:id=\"Drawing\"/><extLst><ext xmlns:i=\"urn:vendor\" i:id=\"private\"/></extLst></worksheet>");
    let links = opc::relations(str("<Relationship Id=\"Drawing\" Type=\"",opc::R,
        "/drawing\" Target=\"/xl/drawings/drawing1.xml\"/>")[..]);
    let drawing = str("<x:wsDr xmlns:x=\"http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing\" xmlns:i=\"",
        opc::R,"\" xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\"><a:blip i:embed=\"First\"/>",
        "<a:blip i:embed=\"Second\"/></x:wsDr>");
    let media = opc::relations(str("<Relationship Id=\"First\" Type=\"",opc::R,
        "/image\" Target=\"../media/image1.png\"/><Relationship Id=\"Second\" Type=\"",opc::R,
        "/image\" Target=\"/xl/media/image1.png\"/>")[..]);
    assert(opc::set_part(book,SOURCE_SHEET,source[..]) && opc::set_part(book,SOURCE_REL,links[..]));
    assert(opc::set_part(book,"xl/drawings/drawing1.xml",drawing[..]));
    assert(opc::set_part(book,"xl/drawings/_rels/drawing1.xml.rels",media[..]));
    assert(opc::set_part(book,"xl/media/image1.png","opaque bytes"));
    assert(xlsx_ops::copy_sheet(book,"/Sheet1","Copy"));
    assert(opc::read(book,SECOND_SHEET) == source[..]);
    assert(opc::read(book,"xl/media/image2.png") == "opaque bytes");
    assert(opc::index(book,"xl/media/image3.png") < 0);
    let cloned = opc::read(book,"xl/drawings/_rels/drawing2.xml.rels");
    assert(find(cloned,"../media/image1.png") < 0);
    assert(find(cloned,"../media/image2.png") > 0);
    assert(opc::read(book,"xl/drawings/_rels/drawing1.xml.rels") == media[..]);
}

fn test_sheet_copy_preserves_explicit_internal_hyperlink_destination() {
    var book = opc::Book { .. };
    blank_copy_fixture(book);
    let sheet = str("<worksheet xmlns=\"",markup::XL_NS,"\"><sheetData/><hyperlinks>",
        "<hyperlink ref=\"B2\" location=\"Sheet1!A2\"/></hyperlinks></worksheet>");
    assert(opc::set_part(book,SOURCE_SHEET,sheet[..]));
    assert(xlsx_ops::copy_sheet(book,"/Sheet1","New"));
    assert(find(opc::read(book,SECOND_SHEET),"location=\"Sheet1!A2\"") > 0);
    assert(xlsx_ops::rename_sheet(book,"/Sheet1","Changed"));
    assert(find(opc::read(book,SECOND_SHEET),"Changed") > 0);
}
