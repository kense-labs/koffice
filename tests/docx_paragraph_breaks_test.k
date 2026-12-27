import std;
import koffice_docx;
import koffice_opc;
import koffice_xml;

fn make_breaks_doc(book: opc::Book&, body: const u8[:]) {
    var bytes: u8[>..] = [];
    assert(markup::create_blank_docx(bytes) && opc::open(bytes[..],book));
    let src = str("<d:document xmlns:d=\"",markup::WORD_NS,"\"><d:body>",body,"<d:sectPr/></d:body></d:document>");
    assert(opc::set_part(book,"word/document.xml",src[..]));
}

fn test_word_split_join_linked_text_and_list_properties() {
    var book = opc::Book { .. };
    let props = "<d:pPr><d:numPr><d:ilvl d:val=\"0\"/><d:numId d:val=\"3\"/></d:numPr></d:pPr>";
    let link = "<d:hyperlink d:anchor=\"ref\"><d:r><d:rPr><d:i/></d:rPr>";
    make_breaks_doc(book,str("<d:p>",props,link,"<d:t>中 &amp; 🌟</d:t></d:r></d:hyperlink></d:p>")[..]);
    let before = str(book.buffer[..]);
    assert(!docx_breaks::paragraph_edit(book,1,2,1,true) && before[..] == book.buffer[..]);
    assert(docx_breaks::paragraph_edit(book,1,4,1,true));
    let saved = opc::read(book,"word/document.xml");
    assert(find(saved,str(props,link,"<d:t xml:space=\"preserve\">中 </d:t>")[..]) >= 0);
    assert(find(saved,str(props,link,"<d:t xml:space=\"preserve\"> 🌟</d:t>")[..]) >= 0);
    assert(docx_breaks::paragraph_edit(book,1,0,0,false));
    var spans: xml_dom::Span[>..] = [];
    var body: u8[>..] = [];
    let result = opc::read(book,"word/document.xml");
    assert(ooxml::word_body_spans(result,"p",spans) && spans.len == 1);
    assert(xml_dom::extract_t_text(result,body) && body[..] == "中  🌟");
    assert(ends_with(result,"</d:p><d:sectPr/></d:body></d:document>"));
}

fn test_word_breaks_preserve_structure_or_reject() {
    var book = opc::Book { .. };
    make_breaks_doc(book,"""
        <d:p/><d:p><d:r><d:t>A</d:t></d:r></d:p><d:tbl/><d:p/>
        <d:p><d:pPr><d:sectPr/></d:pPr></d:p>
        <d:p><d:bookmarkStart d:id="3" d:name="name"/></d:p>
        <d:p xmlns:v="urn:v" v:paraId="1"/>
        <d:p><d:r><d:drawing/></d:r></d:p>
        <d:p><d:r><d:fldChar d:fldCharType="begin"/></d:r></d:p>
    """);
    let before = str(book.buffer[..]);
    for i in 5 { assert(!docx_breaks::paragraph_edit(book,i+4,0,0,true)); }
    assert(!docx_breaks::paragraph_edit(book,2,0,0,false));
    assert(before[..] == book.buffer[..]);
    assert(docx_breaks::paragraph_edit(book,1,0,0,true));
    assert(docx_breaks::paragraph_edit(book,1,0,0,false));
    assert(docx_breaks::paragraph_edit(book,1,0,0,false));
    assert(find(opc::read(book,"word/document.xml"),"<d:body>") > 0);
    var spans: xml_dom::Span[>..] = [];
    assert(ooxml::word_body_spans(opc::read(book,"word/document.xml"),"p",spans) && spans.len == 7);
}
