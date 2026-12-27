import std;
import koffice_docx;
import koffice_opc;
import koffice_xlsx;

const CF_SHEET: const u8[:] = "xl/worksheets/sheet1.xml";

fn conditional_fixture(book: opc::Book&, children: const u8[:]) {
    var bytes: u8[>..] = [];
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    let source = str("<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData/>",children,"</worksheet>");
    assert(opc::set_part(book,CF_SHEET,source[..]));
}

fn test_conditional_dxf_reuse_priority_and_reopen() {
    var book = opc::Book { .. };
    let old = "<conditionalFormatting sqref=\"B2\"><cfRule type=\"duplicateValues\" priority=\"7\"/></conditionalFormatting>";
    conditional_fixture(book,str(old,"<dataValidations count=\"0\"/><pageMargins left=\"1\"/>")[..]);
    for i in 3 {
        var edit = xlsx_ops::ConditionalEdit { .. };
        var rule = ooxml::ConditionalRule { bold: if i < 2 { 0 } else { 1 }, stop: true, .. };
        assert(xlsx_ops::open_conditional(book,"/sheet1",true,edit,rule) == "");
        rule.refs.append("c4:b2 E2");
        rule.kind.append("expression");
        rule.first.append("B2<100");
        rule.fill.append("0033EE");
        rule.font_color.append("FFFFFF");
        assert(xlsx_ops::save_conditional(book,edit,rule,false) == "");
        assert(edit.sheet[..] == "Sheet1" && edit.index == i+2 && rule.priority == i+8);
        assert(rule.dxf_id == i/2);
    }
    let sheet = opc::read(book,CF_SHEET);
    assert(find(sheet,old) >= 0 && find(sheet,"</conditionalFormatting><dataValidations") >= 0);
    let styles = opc::read(book,"xl/styles.xml");
    assert(find(styles,"<dxfs count=\"2\">") >= 0);
    var bytes: u8[>..] = [];
    var reopened = opc::Book { .. };
    assert(opc::save_book(book,bytes) && opc::open(bytes[..],reopened));
    var second = ooxml::ConditionalRule { .. };
    var selected = xlsx_ops::ConditionalEdit { .. };
    assert(xlsx_ops::open_conditional(reopened,"/Sheet1/cf[2]",false,selected,second) == "");
    assert(second.mutable && second.stop && second.priority == 8 && second.first[..] == "B2<100");
    assert(second.refs[..] == "B2:C4 E2" && second.bold == 0 && second.font_color[..] == "FFFFFF" && second.fill[..] == "0033EE");
    second.bold = 1;
    assert(xlsx_ops::save_conditional(reopened,selected,second,false) == "");
    assert(second.dxf_id == 1 && opc::read(reopened,"xl/styles.xml") == styles);
    var remove = xlsx_ops::ConditionalEdit { .. };
    var current = ooxml::ConditionalRule { .. };
    assert(xlsx_ops::open_conditional(reopened,"/Sheet1/conditional-format[2]",false,remove,current) == "");
    assert(current.bold == 1 && current.priority == 8);
    assert(xlsx_ops::save_conditional(reopened,remove,current,true) == "");
    var next = xlsx_ops::ConditionalEdit { .. };
    var moved = ooxml::ConditionalRule { .. };
    assert(xlsx_ops::open_conditional(reopened,"/Sheet1/cf[2]",false,next,moved) == "");
    assert(moved.priority == 9 && moved.dxf_id == 0);
}

fn test_conditional_shared_container_preserves_siblings() {
    var book = opc::Book { .. };
    let sibling = "<cfRule type=\"duplicateValues\" priority=\"3\"/>";
    let fixture = str("<conditionalFormatting sqref=\"c5:c1\">",sibling,
                      "<cfRule type=\"expression\" priority=\"2\" xmlns:v=\"urn:vendor\" v:flag=\"keep\"><formula>C1</formula></cfRule></conditionalFormatting>");
    conditional_fixture(book,fixture[..]);
    var edit = xlsx_ops::ConditionalEdit { .. };
    var rule = ooxml::ConditionalRule { .. };
    assert(xlsx_ops::open_conditional(book,"/Sheet1/cf[2]",false,edit,rule) == "");
    rule.refs.clear();
    rule.refs.append("A1");
    rule.fill.append("ABCDEF");
    assert(xlsx_ops::save_conditional(book,edit,rule,false) == "use.office.spreadsheet_conditional_format_shared_range");
    assert(find(opc::read(book,CF_SHEET),fixture[..]) >= 0 && find(opc::read(book,"xl/styles.xml"),"dxfs") < 0);
    rule.refs.clear();
    rule.refs.append("C1:C5");
    rule.first.append(">0");
    assert(xlsx_ops::save_conditional(book,edit,rule,false) == "");
    let updated = opc::read(book,CF_SHEET);
    assert(find(updated,sibling) >= 0 && find(updated,"sqref=\"c5:c1\"") >= 0 && find(updated,"v:flag=\"keep\"") >= 0);
    var remove = xlsx_ops::ConditionalEdit { .. };
    var old = ooxml::ConditionalRule { .. };
    assert(xlsx_ops::open_conditional(book,"/Sheet1/cf[2]",false,remove,old) == "");
    assert(xlsx_ops::save_conditional(book,remove,old,true) == "");
    assert(find(opc::read(book,CF_SHEET),str(sibling,"</conditionalFormatting>")[..]) >= 0);
}

fn test_conditional_unknown_extensions_fail_before_edit() {
    var book = opc::Book { .. };
    let group = "<conditionalFormatting sqref=\"B3\"><cfRule type=\"expression\" priority=\"1\"><formula>B3</formula><extLst/></cfRule></conditionalFormatting>";
    conditional_fixture(book,group);
    var edit = xlsx_ops::ConditionalEdit { .. };
    var rule = ooxml::ConditionalRule { .. };
    assert(xlsx_ops::open_conditional(book,"/Sheet1/cf[1]",false,edit,rule) == "");
    rule.fill.append("123456");
    assert(xlsx_ops::save_conditional(book,edit,rule,false) == xlsx_ops::CF_UNKNOWN);
    assert(xlsx_ops::save_conditional(book,edit,rule,true) == xlsx_ops::CF_UNKNOWN);
    assert(find(opc::read(book,CF_SHEET),group) >= 0 && find(opc::read(book,"xl/styles.xml"),"dxfs") < 0);
    let unknown = "<styleSheet><dxfs count=\"0\"><extension/></dxfs></styleSheet>";
    assert(opc::set_part(book,"xl/styles.xml",unknown));
    var add = xlsx_ops::ConditionalEdit { .. };
    var new_rule = ooxml::ConditionalRule { .. };
    assert(xlsx_ops::open_conditional(book,"/Sheet1",true,add,new_rule) == "");
    new_rule.kind.append("uniqueValues");
    new_rule.refs.append("B2:B8");
    new_rule.bold = 0;
    assert(xlsx_ops::save_conditional(book,add,new_rule,false) == xlsx_ops::CF_STYLES_UNKNOWN);
    assert(opc::read(book,"xl/styles.xml") == unknown && find(opc::read(book,CF_SHEET),group) >= 0);
}

fn test_conditional_invalid_and_exhausted_priorities() {
    var book = opc::Book { .. };
    conditional_fixture(book,"""
        <conditionalFormatting sqref="B3"><cfRule type="expression" priority="3"><formula>B3</formula></cfRule>
        <cfRule type="duplicateValues" priority="3"/></conditionalFormatting>
    """);
    var edit = xlsx_ops::ConditionalEdit { .. };
    var rule = ooxml::ConditionalRule { .. };
    assert(xlsx_ops::open_conditional(book,"/Sheet1",true,edit,rule) == xlsx_ops::CF_INVALID);
    var exhausted = opc::Book { .. };
    conditional_fixture(exhausted,"""
        <conditionalFormatting sqref="B3"><cfRule type="duplicateValues" priority="4294967295"/></conditionalFormatting>
    """);
    var add = xlsx_ops::ConditionalEdit { .. };
    assert(xlsx_ops::open_conditional(exhausted,"/Sheet1",true,add,rule) == "use.office.spreadsheet_conditional_format_priority_exhausted");
}

fn test_conditional_invalid_priority_rejects_edit_and_removal() {
    var book = opc::Book { .. };
    let original = "<conditionalFormatting sqref=\"C1\"><cfRule type=\"expression\" priority=\"0\"><formula>C1</formula></cfRule></conditionalFormatting>";
    conditional_fixture(book,original);
    var edit = xlsx_ops::ConditionalEdit { .. };
    var rule = ooxml::ConditionalRule { .. };
    assert(xlsx_ops::open_conditional(book,"/Sheet1/cf[1]",false,edit,rule) == "" && !rule.mutable);
    assert(xlsx_ops::save_conditional(book,edit,rule,false) == "use.cli.invalid_usage");
    assert(xlsx_ops::save_conditional(book,edit,rule,true) == xlsx_ops::CF_INVALID);
    assert(find(opc::read(book,CF_SHEET),original) >= 0);
}

fn test_conditional_dxf_preserves_comment_and_prefixed_style_records() {
    var book = opc::Book { .. };
    conditional_fixture(book,"");
    let original = "<!--retain--><x:dxf><x:font><x:i/></x:font></x:dxf><!--next-->";
    let styles = str("<x:styleSheet xmlns:x=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><x:dxfs count=\"1\">",
                     original,"</x:dxfs><x:tableStyles/></x:styleSheet>");
    assert(opc::set_part(book,"xl/styles.xml",styles[..]));
    var edit = xlsx_ops::ConditionalEdit { .. };
    var rule = ooxml::ConditionalRule { bold: 1, .. };
    assert(xlsx_ops::open_conditional(book,"/Sheet1",true,edit,rule) == "");
    rule.kind.append("containsErrors");
    rule.refs.append("B7");
    assert(xlsx_ops::save_conditional(book,edit,rule,false) == "");
    assert(rule.dxf_id == 1);
    let saved = opc::read(book,"xl/styles.xml");
    assert(find(saved,original) >= 0 && find(saved,"<x:dxfs count=\"2\">") >= 0);
    assert(find(saved,"<x:dxf><x:font><x:b val=\"1\"/></x:font></x:dxf></x:dxfs><x:tableStyles/>") >= 0);
}
