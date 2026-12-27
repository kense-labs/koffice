import std;
import koffice_docx;
import koffice_opc;
import koffice_xlsx;

fn test_annotated_spreadsheet_and_formula_errors() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    assert(opc::set_part(book,"xl/worksheets/sheet1.xml","""
        <worksheet><sheetData><row r="2"><c r="B2"><f>Ghost!A1</f></c></row></sheetData></worksheet>
    """));
    var out: u8[>..] = [];
    var human: u8[>..] = [];
    assert(ooxml::annotated_report(book,200,out,human).len == 0);
    assert(human[..] == "[/Sheet1] [Worksheet]\n  [/Sheet1/B2] [Cell] column=B empty=true formula=Ghost!A1 formulaCached=false row=2 valuePresent=false valueType=Number");
    assert(ooxml_issues::issue_report(book,"c",1,out,human).len == 0);
    assert(find(out[..],"\"id\":\"formula_ref_missing_sheet:/Sheet1/B2\"") >= 0);
}

fn test_annotated_word_limit_and_escaping() {
    var raw: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(raw) && opc::open(raw[..],book));
    assert(opc::set_part(book,"word/document.xml","""
      <w:document><w:body>
        <w:p><w:r><w:rPr><w:b/></w:rPr><w:t>第一行</w:t><w:br/><w:t>&quot;second&quot;</w:t></w:r></w:p>
        <w:tbl><w:tr><w:tc><w:p><w:r><w:t>表格</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
      </w:body></w:document>
    """));
    var json: u8[>..] = [];
    var human: u8[>..] = [];
    assert(ooxml::annotated_report(book,2,json,human).len == 0);
    assert(find(json[..],"\"total\":5,\"returned\":2,\"truncated\":true") >= 0);
    assert(find(human[..],"第一行\\n\\\"second\\\"") >= 0);
    assert(find(human[..],"  [/body/p[1]/r[1]] [Run]") >= 0 && find(human[..],"bold=true") >= 0);
    assert(ends_with(human[..],"... (showed 2 of 5 annotated entries; use --limit up to 1000)"));
    assert(ooxml::annotated_report(book,1000,json,human).len == 0);
    assert(find(human[..],"    [/body/tbl[1]/tr[1]/tc[1]/p[1]/r[1]] [Run]") >= 0);
    assert(ooxml::annotated_report(book,0,json,human) == "use.office.annotated_limit_invalid");
    assert(ooxml::annotated_report(book,1001,json,human) == "use.office.annotated_limit_invalid");
    var long: u8[>..] = [];
    for i in 1366 { long.append("界"); }
    assert(opc::set_part(book,"word/document.xml",str("<w:document><w:body><w:p><w:r><w:t>",long[..],"</w:t></w:r></w:p></w:body></w:document>")[..]));
    assert(ooxml::annotated_report(book,1,json,human).len == 0);
    assert(find(human[..],str(long[..4095],"…\" textTruncated=true")[..]) >= 0);
    assert(find(json[..],"\"textTruncated\":true") >= 0);
}

fn test_annotated_number_formats() {
    assert(ooxml::view_number("0.125","0.0%")[..] == "12.5%");
    assert(ooxml::view_number("10","0.00")[..] == "10.00");
    assert(ooxml::view_number("60","yyyy-mm-dd")[..] == "1900-02-28");
    assert(ooxml::view_number("61","yyyy-mm-dd")[..] == "1900-03-01");
    assert(ooxml::view_number("45292","yyyy-mm-dd")[..] == "2024-01-01");
    assert(ooxml::view_number("12.5","General")[..] == "12.5");
}

fn test_annotated_slide_and_color_issue() {
    var raw: u8[>..] = [];
    var book = opc::Book { .. };
    var path: u8[>..] = [];
    var out: u8[>..] = [];
    var human: u8[>..] = [];
    assert(markup::create_blank_pptx(raw) && opc::open(raw[..],book));
    assert(ooxml_edit::add_slide(book,path,out));
    assert(opc::set_part(book,"ppt/slides/slide1.xml","""
      <p:sld><p:cSld><p:spTree><p:sp>
        <p:nvSpPr><p:cNvPr id="4" name="Title"/><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr>
        <p:spPr><a:xfrm><a:off x="360000" y="180000"/></a:xfrm><a:solidFill><a:srgbClr val="FFFFFF"/></a:solidFill></p:spPr>
        <p:txBody><a:p><a:r><a:rPr lang="en-US" sz="3200"><a:solidFill><a:srgbClr val="CCCCCC"/></a:solidFill></a:rPr>
          <a:t>Hello</a:t></a:r></a:p></p:txBody>
      </p:sp></p:spTree></p:cSld></p:sld>
    """));
    assert(ooxml::annotated_report(book,10,out,human).len == 0);
    assert(find(human[..],"[/slide[1]] [Slide] \"Hello\"") == 0);
    assert(find(human[..],"[Placeholder] \"Hello\" fill=FFFFFF name=Title placeholderType=title title=true x=1.0000cm y=0.5000cm") >= 0);
    assert(find(human[..],"[Run] \"Hello\" color=CCCCCC language=en-US size=32pt") >= 0);
    assert(ooxml_issues::issue_report(book,"F",200,out,human).len == 0);
    assert(find(out[..],"\"id\":\"low_contrast:/slide[1]/shape[1]/paragraph[1]/run[1]\"") >= 0);
}

fn test_annotated_headers_comments_and_boundaries() {
    var raw: u8[>..] = [];
    var word = opc::Book { .. };
    var out: u8[>..] = [];
    var human: u8[>..] = [];
    assert(markup::create_blank_docx(raw) && opc::open(raw[..],word));
    assert(opc::set_part(word,"word/document.xml","""
      <w:document><w:body><w:p><w:commentRangeStart w:id="5"/><w:r><w:t>Body</w:t></w:r></w:p></w:body></w:document>
    """));
    assert(opc::set_part(word,"word/_rels/document.xml.rels","""
      <Relationships><Relationship Id="r1" Type="x/header" Target="header1.xml"/>
        <Relationship Id="r2" Type="x/comments" Target="comments.xml"/></Relationships>
    """));
    assert(opc::set_part(word,"word/comments.xml","""
      <w:comments><w:comment w:id="5" w:author="Author"><w:p><w:r><w:t>Note</w:t></w:r></w:p></w:comment></w:comments>
    """));
    assert(opc::set_part(word,"word/header1.xml","""
      <w:hdr><w:p><w:hyperlink w:anchor="Here"><w:r><w:t>Jump</w:t></w:r></w:hyperlink></w:p></w:hdr>
    """));
    assert(ooxml::annotated_report(word,10,out,human).len == 0);
    assert(find(human[..],"[/comments/comment[1]] [Comment] \"Note\" anchoredTo=/body/p[1] author=Author") >= 0);
    assert(find(human[..],"[/header[1]/p[1]/hyperlink[1]] [Hyperlink] \"Jump\" target=Here targetKind=internal") >= 0);
    assert(find(out[..],"\"total\":7") >= 0);
}

fn test_annotated_sheet_comments_pictures_and_issue_owner() {
    var raw: u8[>..] = [];
    var book = opc::Book { .. };
    var out: u8[>..] = [];
    var human: u8[>..] = [];
    assert(markup::create_blank_xlsx(raw) && opc::open(raw[..],book));
    assert(opc::set_part(book,"xl/worksheets/sheet1.xml","""
      <worksheet><sheetData><row r="2"><c r="B2"><v>1</v></c></row></sheetData><drawing r:id="r1"/></worksheet>
    """));
    assert(opc::set_part(book,"xl/worksheets/_rels/sheet1.xml.rels","""
      <Relationships><Relationship Id="r1" Type="x/drawing" Target="../drawings/drawing1.xml"/>
        <Relationship Id="r2" Type="x/comments" Target="../comments.xml"/></Relationships>
    """));
    assert(opc::set_part(book,"xl/comments.xml","""
      <comments><authors><author>林</author></authors><commentList>
        <comment ref="B2" authorId="0"><text><t>Yes</t></text></comment>
        <comment ref="D7" authorId="0"><text><t>未填</t></text></comment>
      </commentList></comments>
    """));
    assert(opc::set_part(book,"xl/drawings/drawing1.xml","""
      <xdr:wsDr><xdr:oneCellAnchor><xdr:from><xdr:col>3</xdr:col><xdr:row>4</xdr:row></xdr:from>
        <xdr:ext cx="95250" cy="190500"/><xdr:pic><xdr:cNvPr name="Badge"/><a:blip r:embed="rMissing"/></xdr:pic>
      </xdr:oneCellAnchor></xdr:wsDr>
    """));
    assert(ooxml::annotated_report(book,10,out,human).len == 0);
    assert(find(human[..],"\n    [/Sheet1/B2/comment] [Comment] \"Yes\" author=林") >= 0);
    assert(find(human[..],"\n  [/Sheet1/D7/comment] [Comment]") >= 0);
    assert(find(human[..],"[Picture] anchorCell=D5 heightPx=20 name=Badge widthPx=10") >= 0);
    assert(ooxml::annotated_report(book,1,out,human).len == 0 && find(out[..],"\"total\":5") >= 0);
    assert(ooxml_issues::issue_report(book,"",200,out,human).len == 0);
    assert(find(out[..],"\"count\":2") >= 0 && find(human[..],"/xl/drawings/drawing1.xml") >= 0);
}
