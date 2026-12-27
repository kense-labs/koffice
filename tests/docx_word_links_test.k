import std;
import koffice_opc;
import koffice_docx;

fn test_word_hyperlink_roundtrip() {
    var data: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(data,"Intro") && opc::open(data[..],book));
    var link = ooxml::Hyperlink { has_display: true, has_tooltip: true, .. };
    link.target.append("https://example.com/docs?a=1&b=2");
    link.display.append("Open & 查看");
    link.tooltip.append("文档");
    var path: u8[>..] = [];
    assert(ooxml::write_word_hyperlink(book,"/body/p[1]/r[1]",link,false,path) == "use.office.hyperlink_owner_unsupported");
    assert(ooxml::write_word_hyperlink(book,"/body/p[1]/r[3]",link,false,path) == "use.office.node_not_found");
    assert(ooxml::write_word_hyperlink(book,"/body/p[1]",link,false,path).len == 0);
    assert(path[..] == "/body/p[1]/hyperlink[1]");
    var out: u8[>..] = [];
    var node: u8[>..] = [];
    var count = 0;
    assert(ooxml::get_node_json(book,path[..],0,node));
    assert(ooxml::query_json(book,"hyperlink[targetKind=external]",10,out,count) && count == 1 && out[..] == node[..]);
    assert(ooxml::get_node_json(book,"/body/p[1]",2,out));
    assert(find(out[..],"IntroOpen & 查看") >= 0 && find(out[..],"hyperlink[1]/r[2]") >= 0);
    assert(ooxml::get_node_json(book,"/body/p[1]/hyperlink[1]/r[2]",0,node));
    assert(find(out[..],node[..]) >= 0 && find(node[..],"\"color\":\"0563C1\"") >= 0);
    var anchor = ooxml::Hyperlink { external: false, .. };
    anchor.target.append("Intro_1");
    assert(ooxml::write_word_hyperlink(book,"/body/p[1]/hyperlink[1]",anchor,false,path).len == 0);
    assert(ooxml::get_node_json(book,path[..],1,out) && find(out[..],"Open & 查看") >= 0 && find(out[..],"tooltip") < 0);
    assert(find(opc::read(book,"word/_rels/document.xml.rels"),"example.com") < 0);
    assert(ooxml::write_word_hyperlink(book,"/body/p[1]/hyperlink[1]",anchor,true,path).len == 0);
    assert(ooxml::query_json(book,"hyperlink",1,out,count) && count == 0);
    assert(ooxml::get_node_json(book,"/body/p[1]",0,out) && find(out[..],"\"text\":\"Intro\"") >= 0);
}

fn test_word_link_header_footer_and_shared_relationship() {
    var data: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(data,"Body") && opc::open(data[..],book));
    let main_rels = """
      <Relationships>
        <Relationship Id="head" Type="test/header" Target="header3.xml"/>
        <Relationship Id="foot" Type="test/footer" Target="footer4.xml"/>
      </Relationships>
    """;
    assert(opc::set_part(book,"word/_rels/document.xml.rels",main_rels));
    let header = """
      <w:hdr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"
             xmlns:rel="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
        <w:p><w:r><w:t>Header</w:t></w:r>
          <w:hyperlink rel:id="keep" w:history="1" w:tooltip="old">
            <w:r><w:rPr><w:b/></w:rPr><w:t>A</w:t></w:r>
            <w:r><w:rPr><w:i/></w:rPr><w:t>B</w:t></w:r>
          </w:hyperlink>
          <w:hyperlink rel:id="keep"><w:r><w:t>Second</w:t></w:r></w:hyperlink>
        </w:p></w:hdr>
    """;
    let rels = """
      <Relationships><Relationship Id="keep" Type="test/hyperlink" Target="https://example.org" TargetMode="External"/></Relationships>
    """;
    assert(opc::set_part(book,"word/header3.xml",header));
    assert(opc::set_part(book,"word/_rels/header3.xml.rels",rels));
    assert(opc::set_part(book,"word/footer4.xml","<w:ftr><w:p/></w:ftr>"));
    var link = ooxml::Hyperlink { has_display: true, .. };
    link.target.append("https://example.org/new");
    link.display.append("中文 & text");
    var path: u8[>..] = [];
    var out: u8[>..] = [];
    var count = 0;
    let first = "/header[1]/p[1]/hyperlink[1]";
    assert(ooxml::write_word_hyperlink(book,first,link,false,path).len == 0 && path[..] == first);
    assert(opc::read(book,"word/_rels/document.xml.rels") == main_rels);
    assert(find(opc::read(book,"word/_rels/header3.xml.rels"),"Id=\"keep\"") >= 0);
    let xml = opc::read(book,"word/header3.xml");
    assert(find(xml,"w:history=\"1\"") >= 0 && find(xml,"w:tooltip") < 0 && find(xml,"rel:id=\"rId1\"") >= 0);
    assert(find(xml,"<w:rPr><w:b/></w:rPr><w:t>中文 &amp; text</w:t>") >= 0);
    assert(find(xml,"<w:rPr><w:i/></w:rPr><w:t></w:t>") >= 0);
    assert(ooxml::get_node_json(book,"/header[1]",3,out) && find(out[..],"Header中文 & textSecond") >= 0);
    assert(ooxml::get_node_json(book,"/header[1]/p[1]/hyperlink[2]/r[4]",0,out) && find(out[..],"Second") >= 0);
    assert(ooxml::query_json(book,"hyperlink:contains(中文)",10,out,count) && count == 1 && find(out[..],first) >= 0);
    assert(ooxml::query_json(book,"hyperlink > run",10,out,count) && count == 3);
    assert(ooxml::write_word_hyperlink(book,"/footer[1]/p[1]",link,false,path).len == 0);
    assert(path[..] == "/footer[1]/p[1]/hyperlink[1]");
    assert(ooxml::get_node_json(book,path[..],1,out) && find(out[..],"example.org/new") >= 0);
    assert(ooxml::query_json(book,"p > hyperlink",2,out,count) && count == 3 && find(out[..],"footer") < 0);
    assert(ooxml::write_word_hyperlink(book,"/header[1]/p[1]/hyperlink[2]",link,true,path).len == 0);
    assert(find(opc::read(book,"word/_rels/header3.xml.rels"),"Id=\"keep\"") < 0);
}

fn test_word_link_body_extension_table_paragraph_and_rollback() {
    var data: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(data) && opc::open(data[..],book));
    let part = "word/document.xml";
    let original = """
      <w:document><w:body>
        <w:p><w:hyperlink w:anchor="Ref"><w:r><w:br/></w:r></w:hyperlink></w:p>
        <w:tbl><w:tr><w:tc><w:p/></w:tc></w:tr></w:tbl>
        <w:sectPr/></w:body></w:document>
    """;
    assert(opc::set_part(book,part,original));
    let rels = str(opc::read(book,"word/_rels/document.xml.rels"));
    var path: u8[>..] = [];
    var out: u8[>..] = [];
    var link = ooxml::Hyperlink { has_display: true, .. };
    link.target.append("https://example.org/docs");
    link.display.append("Docs");
    assert(ooxml::write_word_hyperlink(book,"/body/p[1]/hyperlink[1]",link,false,path) == "use.office.xml_edit_invalid");
    assert(opc::read(book,part) == original && opc::read(book,"word/_rels/document.xml.rels") == rels[..]);
    var bad = ooxml::Hyperlink { external: false, .. };
    bad.target.append("1invalid");
    assert(ooxml::write_word_hyperlink(book,"/body/p[1]",bad,false,path) == "use.office.hyperlink_location_invalid");
    assert(ooxml::write_word_hyperlink(book,"/body/tbl[1]/tr[1]/tc[1]/p[1]",link,false,path).len == 0);
    assert(ooxml::get_node_json(book,path[..],2,out) && find(out[..],"Docs") >= 0);
    assert(ooxml::get_node_json(book,"/body/tbl[1]",4,out) && find(out[..],path[..]) >= 0);
    assert(ooxml::write_word_hyperlink(book,"/body",link,false,path).len == 0);
    assert(path[..] == "/body/p[2]/hyperlink[1]");
    assert(ooxml::get_node_json(book,path[..],1,out) && find(out[..],"Docs") >= 0);
    let xml = opc::read(book,part);
    assert(find(xml,"</w:p><w:sectPr/>") >= 0);
    var count = 0;
    assert(ooxml::query_json(book,"hyperlink",5,out,count) && count == 3);
}
