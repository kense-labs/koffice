import std;
import koffice_docx;
import koffice_opc;
import koffice_xlsx;

fn test_move_and_copy_follow_workbook_namespace_for_local_names_and_views() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    assert(xlsx_ops::copy_sheet(book,"/Sheet1","Other",2));
    let path = "xl/workbook.xml";
    let wb = str(opc::read(book,path));
    let start = find(wb[..],"<sheets>");
    let end = find(wb[..],"</sheets>")+9;
    assert(start > 0 && end > start);
    let src = str(wb[..start],"<bookViews><x:workbookView xmlns:x=\"",markup::XL_NS,
        "\" activeTab=\"0\" firstSheet=\"1\"/></bookViews>",wb[start..end],
        "<y:definedNames xmlns:y=\"",markup::XL_NS,"\"><y:definedName name=\"Total\" localSheetId=\"0\">",
        "Sheet1!$A$1</y:definedName></y:definedNames>",wb[end..]);
    assert(opc::set_part(book,path,src[..]));
    var copy = opc::Book { .. };
    opc::clone_book(book,copy);
    assert(xlsx_ops::copy_sheet_error(copy,"/Sheet1","Cloned",1) == "");
    let cloned = opc::read(copy,path);
    assert(find(cloned,"<y:definedName name=\"Total\" localSheetId=\"1\">Sheet1!$A$1</y:definedName>") > 0);
    assert(find(cloned,"<y:definedName name=\"Total\" localSheetId=\"0\">") > 0);
    assert(find(cloned,"!$A$1</y:definedName></y:definedNames>") > 0);
    assert(opc::read(book,path) == src[..]);
    assert(xlsx_ops::move_sheet(book,"/Sheet1",2));
    let moved = str(opc::read(book,path));
    assert(find(moved[..],"activeTab=\"1\" firstSheet=\"0\"") > 0);
    assert(find(moved[..],"name=\"Total\" localSheetId=\"1\"") > 0);
    assert(xlsx_ops::copy_sheet(book,"/Other","Inserted",1));
    let inserted = opc::read(book,path);
    assert(find(inserted,"activeTab=\"2\" firstSheet=\"1\"") > 0);
    assert(find(inserted,"name=\"Total\" localSheetId=\"2\"") > 0);
}

fn test_foreign_tab_scopes_survive_prefix_and_default_rebinding() {
    let foreign = "<x:definedName xmlns:x=\"urn:vendor\" localSheetId=\"0\"/>";
    let view = "<bookViews xmlns=\"urn:vendor\"><x:workbookView activeTab=\"0\"/></bookViews>";
    let cleared = "<definedName xmlns=\"\" localSheetId=\"0\"/>";
    let src = str("<x:workbook xmlns:x=\"http://purl.oclc.org/ooxml/spreadsheetml/main\" ",
        "xmlns=\"http://purl.oclc.org/ooxml/spreadsheetml/main\">",view,"<x:definedNames>",foreign,cleared,
        "<definedName localSheetId=\"0\"/></x:definedNames></x:workbook>");
    var moved: u8[>..] = [];
    assert(xlsx_ops::shift_tab_indices(src[..],0,1,moved,true));
    assert(find(moved[..],foreign) > 0 && find(moved[..],view) > 0 && find(moved[..],cleared) > 0);
    assert(find(moved[..],"<definedName localSheetId=\"1\"/>") > 0);
}

fn test_copy_appends_package_entries_outside_comments() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    let types = "[Content_Types].xml";
    let rels = "xl/_rels/workbook.xml.rels";
    let original = str(opc::read(book,types));
    let at = find(original[..],"</Types>");
    assert(at > 0);
    let edited = str(original[..at],"<!-- </Types> -->",original[at..]);
    assert(opc::set_part(book,types,edited[..]));
    assert(xlsx_ops::copy_sheet(book,"/Sheet1","Second"));
    assert(find(opc::read(book,types),"<!-- </Types> --><Override PartName=\"/xl/worksheets/sheet2.xml\"") > 0);
    let old = str(opc::read(book,rels));
    let end = find(old[..],"</Relationships>");
    assert(end > 0);
    let with_comment = str(old[..end],"<!-- </Relationships> -->",old[end..]);
    assert(opc::set_part(book,rels,with_comment[..]));
    assert(xlsx_ops::copy_sheet(book,"/Second","Third"));
    assert(find(opc::read(book,rels),"<!-- </Relationships> --><Relationship Id=\"rIdSheet3\"") > 0);
}

fn test_move_and_copy_remap_implicit_workbook_view_indices() {
    let xml = "<workbook><bookViews><workbookView/><workbookView firstSheet=\"2\"/><workbookView activeTab=\"1\"></workbookView></bookViews></workbook>";
    var moved: u8[>..] = [];
    assert(xlsx_ops::shift_tab_indices(xml,0,2,moved,true));
    assert(find(moved[..],"<workbookView activeTab=\"2\" firstSheet=\"2\"/>") > 0);
    assert(find(moved[..],"<workbookView activeTab=\"2\" firstSheet=\"1\"/>") > 0);
    assert(find(moved[..],"<workbookView firstSheet=\"2\" activeTab=\"0\">") > 0);
    var copied: u8[>..] = [];
    assert(xlsx_ops::shift_tab_indices(xml,2,0,copied));
    assert(find(copied[..],"<workbookView activeTab=\"1\" firstSheet=\"1\"/>") > 0);
    var unchanged: u8[>..] = [];
    assert(xlsx_ops::shift_tab_indices(xml,2,3,unchanged));
    assert(unchanged[..] == xml);
}

fn test_copy_preserves_hidden_sheet_state_and_visible_tab() {
    for i in 2 {
        let state = if i == 0 { "hidden" } else { "veryHidden" };
        var bytes: u8[>..] = [];
        var book = opc::Book { .. };
        assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
        assert(xlsx_ops::copy_sheet(book,"/Sheet1","Private"));
        let path = "xl/workbook.xml";
        let wb = str(opc::read(book,path));
        let at = find(wb[..],"name=\"Private\"");
        assert(at > 0);
        let src = str(wb[..at],"state=\"",state,"\" ",wb[at..]);
        assert(opc::set_part(book,path,src[..]));
        assert(xlsx_ops::copy_sheet(book,"/Private","Backup",1));
        let updated = opc::read(book,path);
        let first = find(updated,"<sheets>");
        let next = find(updated,"name=\"Sheet1\"");
        assert(first > 0 && next > first);
        assert(find(updated[first..next],"name=\"Backup\"") > 0);
        assert(find(updated[first..next],str("state=\"",state,"\"")[..]) > 0);
        assert(find(updated[..first],"activeTab=\"1\"") > 0);
    }
}

fn test_copy_resolves_local_id_binding_and_strict_workbook_prefix() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    let rel = "http://purl.oclc.org/ooxml/officeDocument/relationships";
    let wb = str("<r:workbook xmlns:r=\"http://purl.oclc.org/ooxml/spreadsheetml/main\"><r:sheets>",
        "<r:sheet name=\"Sheet1\" sheetId=\"1\" xmlns:i=\"",rel,"\" i:id=\"rId1\"/></r:sheets></r:workbook>");
    let rels = str("<p:Relationships xmlns:p=\"http://schemas.openxmlformats.org/package/2006/relationships\">",
        "<p:Relationship Id=\"rId1\" Type=\"",rel,"/worksheet\" Target=\"worksheets/sheet1.xml\"/></p:Relationships>");
    assert(opc::set_part(book,"xl/workbook.xml",wb[..]));
    assert(opc::set_part(book,"xl/_rels/workbook.xml.rels",rels[..]));
    assert(xlsx_ops::copy_sheet(book,"/Sheet1","Copy",1));
    let out = opc::read(book,"xl/workbook.xml");
    assert(find(out,"<r:bookViews><r:workbookView activeTab=\"1\"") > 0);
    assert(find(out,"<r:sheet name=\"Copy\"") > 0);
    let links = opc::read(book,"xl/_rels/workbook.xml.rels");
    assert(find(links,str("<p:Relationship Id=\"rIdSheet2\" Type=\"",rel,"/worksheet\"")[..]) > 0);
}
