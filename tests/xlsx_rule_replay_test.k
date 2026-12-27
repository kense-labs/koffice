import std;
import koffice_opc;
import koffice_docx;
import koffice_xlsx;

const RULE_PART: const u8[:] = "xl/worksheets/sheet1.xml";

fn write_rules(book: opc::Book&) {
    var validation = ooxml::ValidationRule { .. };
    var dv = xlsx_ops::ValidationEdit { .. };
    assert(xlsx_ops::open_validation(book,"/Sheet1",true,dv,validation) == "");
    validation.refs.append("Z2");
    validation.kind.append("custom");
    validation.first.append("=LEN('Sheet1'!A1)");
    validation.prompt.append("O'Brien");
    assert(xlsx_ops::save_validation(book,dv,validation,false) == "");
    var conditional = ooxml::ConditionalRule { bold:1, .. };
    var cf = xlsx_ops::ConditionalEdit { .. };
    assert(xlsx_ops::open_conditional(book,"/Sheet1",true,cf,conditional) == "");
    conditional.kind.append("containsText");
    conditional.refs.append("D2");
    conditional.text.append("O'Brien & <\">");
    assert(xlsx_ops::save_conditional(book,cf,conditional,false) == "");
}

fn test_native_rules_use_sorted_attributes_and_escape_apostrophes_in_xml_text_and_attributes() {
    var book = opc::Book { .. };
    assert(native_template::blank(opc::KIND_SPREADSHEET,book));
    write_rules(book);
    let src = opc::read(book,RULE_PART);
    let expected = str("<conditionalFormatting sqref=\"D2\"><cfRule dxfId=\"0\" operator=\"containsText\" priority=\"1\" ",
        "text=\"O&apos;Brien &amp; &lt;&quot;&gt;\" type=\"containsText\"><formula>NOT(ISERROR(SEARCH(",
        "&quot;O&apos;Brien &amp; &lt;&quot;&quot;&gt;&quot;,D2)))</formula></cfRule></conditionalFormatting>",
        "<dataValidations count=\"1\"><dataValidation allowBlank=\"1\" prompt=\"O&apos;Brien\" showErrorMessage=\"1\" ",
        "showInputMessage=\"1\" sqref=\"Z2\" type=\"custom\"><formula1>LEN(&apos;Sheet1&apos;!A1)</formula1>",
        "</dataValidation></dataValidations>");
    assert(find(src,expected[..]) >= 0);
    assert(find(opc::read(book,"xl/styles.xml"),"<name val=\"Aptos\"/>") > 0);
}

fn test_existing_k_rule_bytes_are_stable() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    write_rules(book);
    let src = opc::read(book,RULE_PART);
    let expected = str("<conditionalFormatting sqref=\"D2\"><cfRule type=\"containsText\" priority=\"1\" dxfId=\"0\" ",
        "operator=\"containsText\" text=\"O'Brien &amp; &lt;&quot;&gt;\"><formula>NOT(ISERROR(SEARCH(",
        "&quot;O'Brien &amp; &lt;&quot;&quot;&gt;&quot;,D2)))</formula></cfRule></conditionalFormatting>",
        "<dataValidations count=\"1\"><dataValidation type=\"custom\" sqref=\"Z2\" allowBlank=\"1\" showInputMessage=\"1\" ",
        "showErrorMessage=\"1\" prompt=\"O'Brien\"><formula1>LEN('Sheet1'!A1)</formula1>",
        "</dataValidation></dataValidations>");
    assert(find(src,expected[..]) >= 0);
    assert(find(opc::read(book,"xl/styles.xml"),"<name val=\"Calibri\"/>") > 0);
}
