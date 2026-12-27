import std;
import koffice_docx;
import koffice_xml;
import koffice_opc;
import koffice_xlsx;

fn cf_book(xml: const u8[:], book: opc::Book&) {
    var bytes: u8[>..] = [];
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    assert(opc::set_part(book,"xl/worksheets/sheet1.xml",xml));
}

fn test_cf_document_order_scope_style_and_selectors() {
    var book = opc::Book { .. };
    let src = """
      <s:worksheet xmlns:s="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:f="urn:foreign">
        <s:sheetData/>
        <f:conditionalFormatting sqref="A1"><f:cfRule type="duplicateValues" priority="1"/></f:conditionalFormatting>
        <s:conditionalFormatting sqref="c3:c1 A2">
          <s:cfRule type="cellIs" priority="4" operator="between" dxfId="0" stopIfTrue="1">
            <s:formula>10</s:formula><s:formula>20</s:formula>
          </s:cfRule>
          <f:cfRule type="uniqueValues" priority="5"/>
          <s:cfRule type="expression" priority="2"><s:formula>A2&lt;10</s:formula></s:cfRule>
        </s:conditionalFormatting>
        <s:conditionalFormatting sqref="D1">
          <s:cfRule type="duplicateValues" priority="1" dxfId="1"/>
        </s:conditionalFormatting>
      </s:worksheet>
    """;
    cf_book(src,book);
    assert(opc::set_part(book,"xl/styles.xml","""
      <styleSheet><dxfs count="2">
        <dxf><font><b val="0"/><color rgb="FF12ab34"/></font><fill><patternFill patternType="solid">
          <fgColor rgb="ffaabbcc"/></patternFill></fill></dxf>
        <dxf><font><i/><b/></font></dxf>
      </dxfs></styleSheet>
    """));
    var groups: xml_dom::Span[>..] = [];
    var rules: xml_dom::Span[>..] = [];
    assert(ooxml::conditional_spans(src,groups,rules) && groups.len == 2 && rules.len == 3);
    assert(rules[1].end < groups[0].end && rules[2].start > groups[1].start);
    var first: u8[>..] = [];
    var second: u8[>..] = [];
    var third: u8[>..] = [];
    assert(ooxml::get_node_json(book,"/Sheet1/CF[1]",0,first));
    assert(ooxml::get_node_json(book,"/Sheet1/cf[2]",0,second));
    assert(ooxml::get_node_json(book,"/Sheet1/cf[3]",0,third));
    assert(find(first[..],"\"ref\":\"C1:C3 A2\"") >= 0 && find(first[..],"\"fontBold\":\"false\"") >= 0);
    assert(find(first[..],"\"fill\":\"AABBCC\"") >= 0 && find(first[..],"\"fontColor\":\"12AB34\"") >= 0);
    assert(find(first[..],"\"formula1\":\"10\"") >= 0 && find(first[..],"\"formula2\":\"20\"") >= 0);
    assert(find(second[..],"\"formula\":\"A2<10\"") >= 0);
    assert(find(third[..],"\"nativeMutable\":\"false\"") >= 0);
    var out: u8[>..] = [];
    var total = 0;
    assert(ooxml::query_json(book,"conditionalFormatting",1,out,total) && total == 3 && out[..] == first[..]);
    assert(ooxml::query_json(book,"conditionalFormatting[TYPE='cellis'][stopIfTrue][fill=#aabbcc]",10,out,total));
    assert(total == 1 && out[..] == first[..]);
    assert(ooxml::query_json(book,"conditionalFormatting[path=/Sheet1/cf[2]]",10,out,total));
    assert(total == 1 && out[..] == second[..]);
    assert(ooxml::query_json(book,"conditionalFormatting[nativeMutable=false]",10,out,total));
    assert(total == 1 && out[..] == third[..]);
    assert(!ooxml::get_node_json(book,"/Sheet1/cf[01]",0,out));
    assert(!ooxml::get_node_json(book,"/Sheet1/cf[4]",0,out));
    assert(!ooxml::query_json(book,"conditionalFormatting[type=]",10,out,total));
}

fn test_cf_nested_sheet_and_workbook() {
    var book = opc::Book { .. };
    cf_book("""
      <worksheet>
        <sheetData><row r="2"><c r="A2"><v>1</v></c><c r="B2"><v>2</v></c></row></sheetData>
        <mergeCells><mergeCell ref="A2:A3"/></mergeCells>
        <conditionalFormatting sqref="A2:B2"><cfRule type="uniqueValues" priority="1"/></conditionalFormatting>
        <dataValidations><dataValidation type="whole" sqref="B2"><formula1>0</formula1><formula2>10</formula2></dataValidation></dataValidations>
      </worksheet>
    """,book);
    var sheet: u8[>..] = [];
    var node: u8[>..] = [];
    var total = 0;
    assert(ooxml::get_node_json(book,"/Sheet1",0,sheet));
    assert(ooxml::query_json(book,"sheet",1,node,total) && total == 1 && sheet[..] == node[..]);
    assert(find(sheet[..],"\"childCount\":4") >= 0 && find(sheet[..],"\"conditionalFormatCount\":\"1\"") >= 0);
    assert(find(sheet[..],"\"text\":\"1\\t2\"") >= 0 && find(sheet[..],"\"children\"") < 0);
    assert(ooxml::get_node_json(book,"/",1,node) && find(node[..],sheet[..]) >= 0);
    assert(ooxml::get_node_json(book,"/Sheet1",2,sheet));
    assert(ooxml::get_node_json(book,"/Sheet1/row[2]",1,node) && find(sheet[..],node[..]) >= 0);
    assert(ooxml::get_node_json(book,"/Sheet1/A2",0,node) && find(sheet[..],node[..]) >= 0);
    assert(ooxml::get_node_json(book,"/Sheet1/B2",0,node) && find(sheet[..],node[..]) >= 0);
    assert(ooxml::get_node_json(book,"/Sheet1/cf[1]",0,node));
    let index = find(sheet[..],node[..]);
    assert(index > find(sheet[..],"/Sheet1/mergeCell[1]") && index < find(sheet[..],"\"path\":\"/Sheet1/dataValidation[1]\""));
}

fn test_cf_visual_thresholds_and_unsupported_rules() {
    var book = opc::Book { .. };
    cf_book("""
      <worksheet><sheetData/><conditionalFormatting sqref="A1:B2">
        <cfRule type="dataBar" priority="1"><dataBar showValue="false" minLength="5" maxLength="95">
          <cfvo type="min"/><cfvo type="num" val="100"/><color rgb="FFAABBCC"/>
        </dataBar></cfRule>
        <cfRule type="colorScale" priority="2"><colorScale>
          <cfvo type="min"/><cfvo type="percentile" val="50"/><cfvo type="max"/>
          <color rgb="FFED1234"/><color rgb="FFCCAACC"/><color rgb="FF00AABB"/>
        </colorScale></cfRule>
        <cfRule type="iconSet" priority="3"><iconSet reverse="1">
          <cfvo type="percent" val="0"/><cfvo type="percent" val="33"/><cfvo type="percent" val="67"/>
        </iconSet></cfRule>
        <cfRule type="iconSet" priority="4"><iconSet><cfvo type="percent" val="50"/></iconSet></cfRule>
        <cfRule type="uniqueValues" priority="5" dxfId="99"/>
      </conditionalFormatting></worksheet>
    """,book);
    var node: u8[>..] = [];
    var count = 0;
    assert(ooxml::query_json(book,"conditionalFormatting[showValue=false]",10,node,count) && count == 1);
    assert(find(node[..],"\"max\":\"number:100\"") >= 0 && find(node[..],"\"minLength\":\"5\"") >= 0);
    assert(ooxml::query_json(book,"conditionalFormatting[midColor=ccaacc]",10,node,count) && count == 1);
    assert(find(node[..],"\"mid\":\"percentile:50\"") >= 0 && find(node[..],"\"maxColor\":\"00AABB\"") >= 0);
    assert(ooxml::query_json(book,"conditionalFormatting[reverse]",10,node,count) && count == 1);
    assert(find(node[..],"\"thresholds\":\"percent:0;percent:33;percent:67\"") >= 0);
    assert(ooxml::query_json(book,"conditionalFormatting[nativeMutable=false]",10,node,count) && count == 2);
    assert(find(node[..],"/Sheet1/cf[4]") >= 0 && find(node[..],"\"dxfId\":\"99\"") >= 0);
}

fn test_cf_malformed_input_is_not_an_empty_query() {
    var book = opc::Book { .. };
    cf_book("<worksheet><conditionalFormatting></worksheet>",book);
    var out: u8[>..] = [];
    var count = 0;
    assert(!ooxml::query_json(book,"conditionalFormatting",10,out,count));
    var groups: xml_dom::Span[>..] = [];
    var rules: xml_dom::Span[>..] = [];
    let duplicate = """
      <worksheet>
        <conditionalFormatting sqref="A2"><cfRule type="uniqueValues" priority="1"/></conditionalFormatting>
        <conditionalFormatting sqref="B3"><cfRule type="uniqueValues" priority="1"/></conditionalFormatting>
      </worksheet>
    """;
    assert(!ooxml::conditional_spans(duplicate,groups,rules));
    assert(ooxml::conditional_spans(duplicate,groups,rules,false) && rules.len == 2);
    assert(!ooxml::conditional_spans("<worksheet><conditionalFormatting sqref=\"A0\"/></worksheet>",groups,rules));
}
