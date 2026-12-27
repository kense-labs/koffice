import std;
import koffice_docx;
import koffice_opc;

const WORKSHEET: const u8[:] = "xl/worksheets/sheet1.xml";
const STRINGS: const u8[:] = "xl/sharedStrings.xml";

fn test_sheet_replace_counts_unselected_aliases_before_cloning() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_SPREADSHEET,book));
    let data = str("<worksheet xmlns=\"",markup::XL_NS,"\"><sheetData><row r=\"1\" xmlns:x=\"",markup::XL_NS,
        "\"><c r=\"A1\" t=\"s\"><v>0</v></c><x:c r=\"B1\" t=\"s\"><x:v>0</x:v></x:c></row>",
        "<row r=\"2\"><c r=\"A2\" t=\"s\" xmlns:y=\"",markup::XL_NS,"\"><y:v>0</y:v></c></row></sheetData></worksheet>");
    let strings = str("<sst xmlns=\"",markup::XL_NS,"\" count=\"3\" uniqueCount=\"1\"><si><t>Token</t></si></sst>");
    assert(opc::set_part(book,WORKSHEET,data[..]) && opc::set_part(book,STRINGS,strings[..]));
    var parts: u8[>..] = [];
    var changes = office_text::Changes { .. };
    var m,err = office_text::prepare(changes,"Token","New",false);
    assert(err == "" && ooxml_edit::transform_sheets(book,"/Sheet1/A1",m,changes,parts) == "");
    assert(changes.found == 1 && parts[..] == "\"/xl/sharedStrings.xml\",\"/xl/worksheets/sheet1.xml\"");
    let updated = opc::read(book,WORKSHEET);
    assert(find(updated,"<v>1</v></c><x:c r=\"B1\" t=\"s\"><x:v>0</x:v>") > 0);
    assert(find(updated,"<y:v>0</y:v>") > 0);
    assert(find(opc::read(book,STRINGS),"<si><t>Token</t></si><si><t>New</t></si>") > 0);
    var query = office_text::Changes { limit:10,.. };
    var matcher,error = office_text::prepare(query,"Token","",false);
    assert(error == "" && ooxml_edit::transform_sheets(book,"/",matcher,query,parts) == "");
    assert(query.found == 2 && find(query.hits[..],"\"sharedUses\":2") > 0);
}

fn test_sheet_replace_inline_aliases_keep_extension_text_and_inferred_positions() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_SPREADSHEET,book));
    let before = str("<worksheet xmlns=\"",markup::XL_NS,"\" xmlns:e=\"urn:other\"><sheetData xmlns:s=\"",markup::XL_NS,
        "\"><e:row><c t=\"inlineStr\"><is><t>Token</t></is></c></e:row>",
        "<s:row xmlns:z=\"",markup::XL_NS,"\"><e:c t=\"inlineStr\"><is><t>Token</t></is></e:c>",
        "<s:c t=\"inlineStr\" xmlns:a=\"",markup::XL_NS,"\"><e:f>Token</e:f><z:is><a:r><s:t>");
    let after = "</s:t><z:t xmlns:z=\"urn:other\">Token</z:t></a:r></z:is></s:c></s:row></sheetData></worksheet>";
    let source = str(before[..],"Token",after);
    assert(opc::set_part(book,WORKSHEET,source[..]));
    var changes = office_text::Changes { .. };
    var m,err = office_text::prepare(changes,"Token","Changed",false);
    var parts: u8[>..] = [];
    assert(err == "" && ooxml_edit::transform_sheets(book,"/Sheet1/A1",m,changes,parts) == "");
    assert(changes.found == 1 && opc::read(book,WORKSHEET) == str(before[..],"Changed",after)[..]);
}
