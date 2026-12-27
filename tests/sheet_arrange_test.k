import std;
import koffice_docx;
import koffice_opc;
import koffice_xlsx;

const WORKBOOK: const u8[:] = "xl/workbook.xml";

fn test_move_preserves_scope_tabs_relationships_and_extensions() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    assert(xlsx_ops::copy_sheet(book,"/Sheet1","预算",2));
    let wb = str(opc::read(book,WORKBOOK));
    let start = find(wb[..],"<sheets>");
    let tabs = find(wb[..],"</sheets>");
    assert(start > 0 && tabs > start);
    let extension = "<extLst><ext uri=\"urn:data\"><v:definedName xmlns:v=\"urn:v\" localSheetId=\"1\"/></ext></extLst>";
    let src = str(wb[..start],"<bookViews><workbookView activeTab=\"1\" firstSheet=\"0\"/></bookViews>",
        wb[start..tabs],"<!--keep--></sheets><definedNames><definedName name=\"Local\" localSheetId=\"1\">预算!A1</definedName>",
        "<definedName name=\"Other\" localSheetId=\"0\">Sheet1!A1</definedName></definedNames>",extension,wb[tabs+9..]);
    assert(opc::set_part(book,WORKBOOK,src[..]));
    let rels = str(opc::read(book,"xl/_rels/workbook.xml.rels"));
    assert(!xlsx_ops::move_sheet(book,"/预算",3));
    assert(opc::read(book,WORKBOOK) == src[..]);
    assert(xlsx_ops::move_sheet(book,"/预算",1));
    let after = str(opc::read(book,WORKBOOK));
    assert(find(after[..],"activeTab=\"0\" firstSheet=\"1\"") > 0);
    assert(find(after[..],"name=\"Local\" localSheetId=\"0\"") > 0);
    assert(find(after[..],"name=\"Other\" localSheetId=\"1\"") > 0);
    assert(find(after[..],"<!--keep-->") > 0 && find(after[..],extension) > 0);
    assert(opc::read(book,"xl/_rels/workbook.xml.rels") == rels[..]);
    var part: u8[>..] = [];
    assert(xlsx_ops::find_sheet_part(book,"/预算",part) == 0 && part[..] == "xl/worksheets/sheet2.xml");
    assert(xlsx_ops::move_sheet(book,"/预算",2));
    assert(opc::read(book,WORKBOOK) == src[..]);
}

fn test_copy_and_move_worksheet_anchors() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    var path: u8[>..] = [];
    var changed = false;
    let before = ooxml_rich::BlockPosition { anchor:"/Sheet1", .. };
    assert(xlsx_ops::arrange_sheet(book,"/Sheet1","/","Before",before,true,path,changed) == "");
    assert(changed && path[..] == "/Before");
    var part: u8[>..] = [];
    assert(xlsx_ops::find_sheet_part(book,"/Before",part) == 0);
    let after = ooxml_rich::BlockPosition { anchor:"/Sheet1",after:true, .. };
    path.clear();
    assert(xlsx_ops::arrange_sheet(book,"/Before","","",after,false,path,changed) == "");
    assert(changed && xlsx_ops::find_sheet_part(book,"/Before",part) == 1);
    path.clear();
    assert(xlsx_ops::arrange_sheet(book,"/Before","","",after,false,path,changed) == "");
    assert(!changed && path[..] == "/Before");
    let original = str(opc::read(book,WORKBOOK));
    let bad = ooxml_rich::BlockPosition { index:2, .. };
    assert(xlsx_ops::arrange_sheet(book,"/Before","","",bad,false,path,changed) == "use.office.position_invalid");
    assert(xlsx_ops::arrange_sheet(book,"/Before","","",after,true,path,changed) == "use.office.spreadsheet_copy_name_required");
    assert(xlsx_ops::arrange_sheet(book,"/Before","/Sheet1","New",before,true,path,changed) == "use.office.mutation_parent_unsupported");
    assert(opc::read(book,WORKBOOK) == original[..]);
}
