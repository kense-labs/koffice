import std;
import koffice_docx;
import koffice_opc;

fn test_word_namespace_aliases_survive_parent_and_link_scopes() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_WORD,book));
    let src = str("<document xmlns=\"",markup::WORD_NS,"\" xmlns:w=\"urn:vendor\"><body>",
        "<p xmlns:d=\"",markup::WORD_NS,"\"><r><rPr><b/><lang d:val=\"pt-BR\" d:eastAsia=\"zh-CN\" d:bidi=\"ar-SA\"/></rPr><t>DEF</t></r>",
        "<hyperlink d:anchor=\"a\" xmlns:w=\"",markup::WORD_NS,"\"><r><rPr><w:i/><w:lang w:val=\"de\"/></rPr><t>Link</t></r></hyperlink>",
        "<r><rPr><w:b/><w:lang w:val=\"vendor\"/></rPr><t>No style</t></r></p>",
        "<tbl><tr><tc xmlns:q=\"",markup::WORD_NS,"\"><p><r><rPr><q:lang q:val=\"es-MX\"/></rPr><t>Cell</t></r></p></tc></tr></tbl>",
        "</body></document>");
    assert(opc::set_part(book,"word/document.xml",src[..]));
    var out: u8[>..] = [];
    assert(ooxml::get_node_json(book,"/body/p[1]/r[1]",0,out));
    for field in split("\"bold\":\"true\" \"language\":\"pt-BR\" \"language.eastAsia\":\"zh-CN\" \"language.complexScript\":\"ar-SA\"",' ') {
        assert(find(out[..],field)>0);
    }
    assert(ooxml::get_node_json(book,"/body/p[1]/hyperlink[1]/r[2]",0,out));
    assert(find(out[..],"\"italic\":\"true\"")>0 && find(out[..],"\"language\":\"de\"")>0);
    assert(ooxml::get_node_json(book,"/body/p[1]/r[3]",0,out) && find(out[..],"\"format\"")<0);
    var total = 0;
    assert(ooxml::query_json(book,"run",10,out,total) && total==4);
    assert(find(out[..],"pt-BR")>0 && find(out[..],"es-MX")>0 && find(out[..],"vendor")<0);
    var text: u8[>..] = [];
    assert(ooxml::annotated_report(book,100,out,text)=="");
    assert(find(text[..],"pt-BR")>0 && find(text[..],"es-MX")>0 && find(text[..],"vendor")<0);
    assert(opc::read(book,"word/document.xml")==src[..]);
}

fn test_word_run_ignores_foreign_properties_and_unqualified_attributes() {
    let scope = str("xmlns:d=\"",markup::WORD_NS,"\" xmlns:w=\"urn:vendor\" xmlns:s=\"",ooxml::PART_WORD_STRICT,"\"");
    let run = """
        <d:r><w:rPr><d:i/></w:rPr>
          <d:rPr><w:b/><d:b val="0"/><w:lang d:val="foreign"/>
            <d:lang val="plain" w:eastAsia="foreign" d:bidi="ar-SA"/>
            <d:rFonts w:ascii="foreign" eastAsia="plain" d:cs="Complex"/>
            <s:sz s:val="23"/><d:rPrChange><d:rPr><d:strike/></d:rPr></d:rPrChange>
          </d:rPr><d:t>X</d:t></d:r>
    """;
    var fmt: u8[>..] = [];
    assert(ooxml::run_format(run,fmt,scope[..]));
    assert(fmt[..]=="{\"bold\":\"true\",\"language.complexScript\":\"ar-SA\",\"font.complexScript\":\"Complex\",\"size\":\"11.5pt\"}");
}
