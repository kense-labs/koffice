import std;
import koffice_docx;
import koffice_surface;
import koffice_opc;
import koffice_xml;

fn heading_fixture(book: opc::Book&, content: const u8[:]) {
    var bytes: u8[>..] = [];
    assert(markup::create_blank_docx(bytes) && opc::open(bytes[..],book));
    let xml = str("<d:document xmlns:d=\"",markup::WORD_NS,"\"><d:body>",content,"<d:sectPr/></d:body></d:document>");
    assert(opc::set_part(book,"word/document.xml",xml[..]));
}

fn test_heading_changes_only_direct_style() {
    var book = opc::Book { .. };
    let body = "<d:p><d:pPr><d:jc d:val=\"center\"/></d:pPr><d:r><d:t>甲</d:t></d:r></d:p><d:p/>";
    heading_fixture(book,body);
    let before = str(opc::read(book,"word/document.xml"));
    assert(docx_heading::apply(book,1,1) == 1);
    assert(find(opc::read(book,"word/document.xml"),"<d:pStyle d:val=\"Heading1\"/><d:jc") >= 0);
    assert(docx_heading::apply(book,1,1) == 0);
    assert(docx_heading::apply(book,1,2) == 1);
    var doc = writer::WriterDocument { .. };
    assert(koffice_workspace::read_writer(book,doc));
    assert(doc.blocks[0].kind == writer::BLK_HEADING && doc.blocks[0].heading_level == 2);
    assert(docx_heading::apply(book,1,0) == 1);
    assert(opc::read(book,"word/document.xml") == before[..]);
    assert(koffice_workspace::read_writer(book,doc) && doc.blocks[0].kind == writer::BLK_PARA);
    assert(docx_heading::apply(book,2,3) == 1);
    assert(find(opc::read(book,"word/document.xml"),"<d:p><d:pPr><d:pStyle d:val=\"Heading3\"/></d:pPr></d:p><d:sectPr/>") >= 0);
    for i in 3 {
        let tag = str("w:styleId=\"",docx_heading::id(i+1),"\"");
        let styles = opc::read(book,"word/styles.xml");
        assert(find(styles,tag[..]) >= 0 && find(styles,tag[..]) == rfind(styles,tag[..]));
    }
}

fn test_heading_rejects_unsupported_styles() {
    var book = opc::Book { .. };
    heading_fixture(book,"""
        <d:p><d:pPr><d:pStyle d:val="Title"/></d:pPr></d:p>
        <d:p><d:pPr><d:numPr/></d:pPr></d:p>
        <d:p><d:pPr><d:outlineLvl d:val="2"/></d:pPr></d:p>
        <d:p><d:pPr><d:pStyle d:val="Heading1"/><d:pStyle d:val="Heading2"/></d:pPr></d:p>
        <d:p><d:pPr><d:sectPr/></d:pPr></d:p>
        <d:p><d:pPr><d:pPrChange/></d:pPr></d:p>
        <d:p><d:pPr xmlns:v="urn:vendor"><v:pStyle d:val="Heading1"/></d:pPr></d:p>
        <d:p><d:pPr xmlns:v="urn:vendor"><d:pStyle d:val="Heading1" v:val="original"/></d:pPr></d:p>
    """);
    let before = str(book.buffer[..]);
    for i in 10 { assert(docx_heading::apply(book,i,3) == -1); }
    assert(before[..] == book.buffer[..]);
}

fn test_heading_default_namespace_and_empty_properties() {
    var book = opc::Book { .. };
    let para = str("<p xmlns=\"",markup::WORD_NS,"\" xmlns:w=\"urn:vendor\"><pPr/><r><t>ABC</t></r></p>");
    heading_fixture(book,para[..]);
    assert(docx_heading::apply(book,1,3) == 1);
    let result = opc::read(book,"word/document.xml");
    assert(find(result,str("<pStyle xmlns:w1=\"",markup::WORD_NS,"\" w1:val=\"Heading3\"/>")[..]) >= 0);
    assert(docx_heading::apply(book,1,0) == 1);
    assert(find(opc::read(book,"word/document.xml"),"pStyle") == -1);
}
