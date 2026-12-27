import std;
import koffice_opc;
import koffice_docx;
import koffice_xlsx;

fn names_fixture(book: opc::Book&, group: const u8[:] = "", sheet: const u8[:] = "Sheet1") {
    var blank: u8[>..] = [];
    assert(markup::create_blank_xlsx(blank) && opc::open(blank[..],book));
    let workbook = str("<x:workbook xmlns:x=\"",markup::XL_NS,"\" xmlns:r=\"",opc::R,"\" xmlns:v=\"urn:vendor\">",
        "<x:sheets><x:sheet name=\"",sheet,"\" sheetId=\"1\" r:id=\"rId1\"/></x:sheets>",
        group,"<x:calcPr calcId=\"7\" v:flag=\"keep\"/></x:workbook>");
    assert(opc::set_part(book,"xl/workbook.xml",workbook[..]));
}

fn edit_name(book: opc::Book&, action: i64, path: const u8[:], name: const u8[:] = "",
             reference: const u8[:] = "", scope: const u8[:] = "") -> const u8[:] {
    var patch = xlsx_ops::NamedPatch { .. };
    patch.name.append(name);
    patch.reference.append(reference);
    patch.scope.append(scope);
    var selected = ooxml::NamedSelector { .. };
    var value = ooxml::NamedValue { .. };
    return xlsx_ops::edit_named_range(book,action,path,patch,selected,value);
}

fn test_names_scope_identity_query_and_remove() {
    var book = opc::Book { .. };
    names_fixture(book);
    assert(edit_name(book,xlsx_ops::NAME_ADD,"/","Revenue","Sheet1!A1") == "");
    assert(edit_name(book,xlsx_ops::NAME_ADD,"/","revenue","1") == ooxml::NAME_DUPLICATE);
    assert(edit_name(book,xlsx_ops::NAME_ADD,"/","Revenue","A1:B10","sheet1") == "");
    assert(edit_name(book,xlsx_ops::NAME_REMOVE,"/name[revenue]") == ooxml::NAME_AMBIGUOUS);
    assert(edit_name(book,xlsx_ops::NAME_SET,"/name[2]","","","workbook") == ooxml::NAME_DUPLICATE);
    var sheets = ooxml::SheetList { .. };
    assert(ooxml::list_sheets(book,sheets));
    var total = 0;
    var found: u8[>..] = [];
    assert(ooxml::query_named_ranges(book,sheets,"namedrange[name=REVENUE][scope='Sheet1']",1,found,total));
    assert(total == 1 && find(found[..],"'Sheet1'!A1:B10") >= 0);
    assert(edit_name(book,xlsx_ops::NAME_REMOVE,"/definedName[@name=revenue][@scope=Sheet1]") == "");
    var selected = ooxml::NamedSelector { .. };
    var node: u8[>..] = [];
    assert(ooxml::get_named_range(book,sheets,"/namedrange[Revenue]",1,selected,node) == "");
    assert(find(node[..],"/namedrange[@name=Revenue][@scope=workbook]") >= 0);
    assert(edit_name(book,xlsx_ops::NAME_REMOVE,"/name[1]") == "");
    assert(find(opc::read(book,"xl/workbook.xml"),"definedNames") < 0);
}

fn test_names_unicode_paths_and_sheet_quoting() {
    var book = opc::Book { .. };
    names_fixture(book,"","Q1's Sales");
    assert(edit_name(book,xlsx_ops::NAME_ADD,"/","收入","$A$1","Q1's Sales") == "");
    assert(find(opc::read(book,"xl/workbook.xml"),"Q1''s Sales") >= 0);
    let path = ooxml::named_path("收入","Q1's Sales");
    assert(path[..] == "/namedrange[@name=%E6%94%B6%E5%85%A5][@scope=Q1%27s%20Sales]");
    assert(edit_name(book,xlsx_ops::NAME_SET,path[..],"合计") == "");
    assert(edit_name(book,xlsx_ops::NAME_REMOVE,path[..]) == ooxml::NAME_MISSING);
    assert(edit_name(book,xlsx_ops::NAME_REMOVE,"/name[%FF]") == "use.office.path_invalid");
    assert(edit_name(book,xlsx_ops::NAME_REMOVE,"/name[合计]") == "");
}

fn test_names_invalid_input_keeps_workbook() {
    var book = opc::Book { .. };
    names_fixture(book);
    let original = str(opc::read(book,"xl/workbook.xml"));
    let bad: const u8[:][7] = ["A1","R15C3","c","r","1Name","A B","💡"];
    for name in bad { assert(edit_name(book,xlsx_ops::NAME_ADD,"/",name,"1") == xlsx_ops::NAME_BAD_NAME); }
    assert(edit_name(book,xlsx_ops::NAME_ADD,"/","_xlnm.Print_Area","Sheet1!A1") == ooxml::NAME_RESERVED);
    assert(edit_name(book,xlsx_ops::NAME_ADD,"/","Sales","1","Missing") == xlsx_ops::NAME_BAD_SCOPE);
    let bad_refs: const u8[:][4] = ["A1","Missing!B2","=42","[other.xlsx]Sheet1!A1"];
    for ref in bad_refs { assert(edit_name(book,xlsx_ops::NAME_ADD,"/","Sales",ref) == ooxml::NAME_REF_INVALID); }
    assert(opc::set_part(book,"xl/tables/table1.xml","<table name=\"TableOne\" displayName=\"Sales\"/>"));
    assert(edit_name(book,xlsx_ops::NAME_ADD,"/","sales","42") == xlsx_ops::NAME_COLLISION);
    assert(original[..] == opc::read(book,"xl/workbook.xml"));
}

fn test_names_partial_update_preserves_attributes_and_siblings() {
    var book = opc::Book { .. };
    let sibling = "<x:definedName v:keep=\"1\" name=\"Other\">7</x:definedName>";
    let group = str("<x:definedNames>",sibling,"<x:definedName v:name=\"extra\" hidden=\"1\" name=\"Sales\" comment=\"A &amp; B\" function=\"1\">42</x:definedName></x:definedNames>");
    names_fixture(book,group[..]);
    assert(edit_name(book,xlsx_ops::NAME_SET,"/name[Sales]","","99") == "");
    let changed = str(opc::read(book,"xl/workbook.xml"));
    assert(find(changed[..],sibling) >= 0 && find(changed[..],"v:name=\"extra\"") >= 0);
    assert(find(changed[..],"hidden=\"1\"") >= 0 && find(changed[..],"comment=\"A &amp; B\"") >= 0);
    assert(find(changed[..],"v:flag=\"keep\"") >= 0 && find(changed[..],"function=\"1\">99</x:definedName>") >= 0);
    var patch = xlsx_ops::NamedPatch { replace_comment: true, volatile: 0, .. };
    var selected = ooxml::NamedSelector { .. };
    var value = ooxml::NamedValue { .. };
    assert(xlsx_ops::edit_named_range(book,xlsx_ops::NAME_SET,"/name[Sales]",patch,selected,value) == "");
    assert(!value.volatile && !value.has_comment && value.reference[..] == "99");
    assert(find(opc::read(book,"xl/workbook.xml"),"comment=") < 0);
}

fn test_names_unknown_content_blocks_destructive_edits() {
    let extras: const u8[:][3] = ["<v:extension/>","<!--keep-->","<v:definedName name=\"Unknown\"/>"];
    for extra in extras {
        var book = opc::Book { .. };
        let group = str("<x:definedNames><x:definedName name=\"Sales\">1</x:definedName>",extra,"</x:definedNames>");
        names_fixture(book,group[..]);
        let original = str(opc::read(book,"xl/workbook.xml"));
        assert(edit_name(book,xlsx_ops::NAME_REMOVE,"/name[Sales]") == ooxml::NAME_UNKNOWN);
        assert(opc::read(book,"xl/workbook.xml") == original[..]);
    }
}

fn test_names_distinguish_a_sheet_named_workbook_and_preserve_collection_attributes() {
    var book = opc::Book { .. };
    names_fixture(book,"<x:definedNames v:stamp=\"keep\"/>","workbook");
    assert(edit_name(book,xlsx_ops::NAME_ADD,"/","Budget","42") == "");
    assert(edit_name(book,xlsx_ops::NAME_ADD,"/","Budget","B2","worksheet:workbook") == "");
    let path = ooxml::named_path("Budget","worksheet:workbook");
    assert(path[..] == "/namedrange[@name=Budget][@scope=worksheet%3Aworkbook]");
    var sheets = ooxml::SheetList { .. };
    assert(ooxml::list_sheets(book,sheets));
    var total = 0;
    var out: u8[>..] = [];
    assert(ooxml::query_named_ranges(book,sheets,"namedrange[volatile]",10,out,total) && total == 0);
    assert(ooxml::query_named_ranges(book,sheets,"namedrange[type=namedrange][text=42]",10,out,total));
    assert(total == 1 && find(out[..],"[@scope=workbook]") >= 0);
    assert(edit_name(book,xlsx_ops::NAME_REMOVE,path[..]) == "");
    let saved = str(opc::read(book,"xl/workbook.xml"));
    assert(find(saved[..],"v:stamp=\"keep\"") >= 0);
    assert(edit_name(book,xlsx_ops::NAME_REMOVE,"/name[Budget]") == ooxml::NAME_UNKNOWN);
    assert(opc::read(book,"xl/workbook.xml") == saved[..]);
}
