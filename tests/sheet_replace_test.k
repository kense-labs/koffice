import std;
import koffice_docx;
import koffice_opc;

fn shared_text_book(book: opc::Book&) {
    assert(office_dump::blank(opc::KIND_SPREADSHEET,book));
    let data = str("<worksheet xmlns=\"",markup::XL_NS,"\"><sheetData><row r=\"1\">",
        "<c r=\"A1\" t=\"s\"><v>0</v></c><c r=\"B1\" t=\"s\"><v>0</v></c>",
        "<c r=\"C1\" t=\"inlineStr\"><is><t>Q2</t></is></c><c r=\"D1\" t=\"str\"><v>Q3</v></c>",
        "<c r=\"E1\" t=\"str\"><f>&quot;Q1&quot;</f><v>Q1</v></c><c r=\"F1\"><v>42</v></c>",
        "<c r=\"G1\" t=\"b\"><v>1</v></c></row></sheetData></worksheet>");
    let sst = str("<sst xmlns=\"",markup::XL_NS,"\" uniqueCount=\"1\" count=\"2\"><si><r><rPr><b/></rPr><t>Q</t></r>",
                  "<r><t>1</t></r><rPh sb=\"0\" eb=\"1\"><t>Q4</t></rPh></si><extLst/></sst>");
    assert(opc::set_part(book,"xl/worksheets/sheet1.xml",data[..]));
    assert(opc::set_part(book,"xl/sharedStrings.xml",sst[..]));
}

fn test_replace_sheet_clones_shared_item_and_keeps_unselected_cell() {
    var book = opc::Book { .. };
    shared_text_book(book);
    var changes = office_text::Changes { .. };
    var m,err = office_text::prepare(changes,"Q([1-4])","R$1 & <>",true);
    assert(err=="");
    var parts: u8[>..] = [];
    assert(ooxml_edit::transform_sheets(book,"/sheet1/B1",m,changes,parts)=="");
    assert(changes.found==1 && parts[..]=="\"/xl/sharedStrings.xml\",\"/xl/worksheets/sheet1.xml\"");
    let sheet = opc::read(book,"xl/worksheets/sheet1.xml");
    assert(find(sheet,"<c r=\"A1\" t=\"s\"><v>0</v></c><c r=\"B1\" t=\"s\"><v>1</v></c>")>0);
    let sst = opc::read(book,"xl/sharedStrings.xml");
    assert(find(sst,"uniqueCount")<0 && find(sst,"count=\"2\"")>0);
    assert(find(sst,"<rPr><b/></rPr><t>Q</t>")>0 && find(sst,"<rPr><b/></rPr><t>R1 &amp; &lt;")>0);
    assert(find(sst,"<t>Q4</t></rPh></si><extLst/>")>0);
}

fn test_replace_sheet_find_and_ambiguous_occurrence_are_read_only() {
    var book = opc::Book { .. };
    shared_text_book(book);
    let before = office_dump::fingerprint(book);
    var parts: u8[>..] = [];
    var q = office_text::Changes { limit:3,.. };
    var m,err = office_text::prepare(q,"Q[1-4]","",true);
    assert(err=="" && ooxml_edit::transform_sheets(book,"/",m,q,parts)=="");
    assert(q.found==4 && parts.len==0);
    assert(find(q.hits[..],"\"occurrence\":2,\"text\":\"Q1\"")>0 && find(q.hits[..],"Q2")>0 && find(q.hits[..],"Q3")<0);
    var changes = office_text::Changes { occurrence:2,.. };
    var replace,problem = office_text::prepare(changes,"Q1","X",false);
    assert(problem=="");
    assert(ooxml_edit::transform_sheets(book,"/Sheet1",replace,changes,parts)=="use.office.text_occurrence_ambiguous");
    assert(changes.shared_uses==2 && parts.len==0 && office_dump::fingerprint(book)[..]==before[..]);
}

fn test_replace_sheet_global_and_range_limits() {
    var book = opc::Book { .. };
    shared_text_book(book);
    var changes = office_text::Changes { .. };
    var m,err = office_text::prepare(changes,"Q","X",false);
    var parts: u8[>..] = [];
    assert(err=="");
    assert(ooxml_edit::transform_sheets(book,"/Sheet1/A1:A100001",m,changes,parts)=="use.office.text_scope_too_large");
    assert(ooxml_edit::transform_sheets(book,"/Bad/A1",m,changes,parts)=="use.office.node_not_found");
    assert(ooxml_edit::transform_sheets(book,"/Sheet1/A0",m,changes,parts)=="use.office.spreadsheet_cell_reference_invalid");
    assert(ooxml_edit::transform_sheets(book,"/Sheet1/G1:A1",m,changes,parts)=="" && changes.found==4);
    let sheet = opc::read(book,"xl/worksheets/sheet1.xml");
    assert(find(sheet,"<t>X2</t>")>0 && find(sheet,"<v>X3</v>")>0 && find(sheet,"</f><v>Q1</v>")>0);
    assert(find(opc::read(book,"xl/sharedStrings.xml"),"<t>X</t>")>0);
}

fn test_replace_sheet_does_not_rewrite_other_containers() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_SPREADSHEET,book));
    let part = "xl/worksheets/sheet1.xml";
    let xml = str("<worksheet xmlns=\"",markup::XL_NS,"\" xmlns:v=\"urn:extension\">",
        "<sheetData><row><c t=\"inlineStr\"><is><t>same</t><v:t>same</v:t></is></c></row></sheetData>",
        "<v:history><row><c t=\"inlineStr\"><is><t>same</t></is></c></row></v:history></worksheet>");
    assert(opc::set_part(book,part,xml[..]));
    var changes = office_text::Changes { .. };
    var m,err = office_text::prepare(changes,"same","changed",false);
    var parts: u8[>..] = [];
    assert(err=="" && ooxml_edit::transform_sheets(book,"/Sheet1",m,changes,parts)=="");
    assert(changes.found==1);
    let edited = opc::read(book,part);
    assert(find(edited,"<t>changed</t><v:t>same</v:t>")>0);
    assert(find(edited,"<v:history><row><c t=\"inlineStr\"><is><t>same</t>")>0);
}
