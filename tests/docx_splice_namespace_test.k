import std;
import koffice_docx;
import koffice_opc;
import koffice_xml;

fn test_splice_expands_aliased_and_default_namespace_text() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(bytes) && opc::open(bytes[..],book));
    let doc = str("<d:document xmlns:d=\"",markup::WORD_NS,"\"><d:body xmlns:w=\"urn:vendor\">",
        "<d:p/><d:p><d:r><x:t xmlns:x=\"",markup::WORD_NS,"\"/></d:r></d:p>",
        "<p xmlns=\"",markup::WORD_NS,"\"><r><t/></r></p></d:body></d:document>");
    assert(opc::set_part(book,"word/document.xml",doc[..]));
    for i in 3 { assert(docx_splice::apply(book,i+1,0,0," 字& ")); }
    let result = opc::read(book,"word/document.xml");
    assert(find(result,"<d:p><d:r><d:t xml:space=\"preserve\"> 字&amp; </d:t></d:r></d:p>") > 0);
    assert(find(result,"xml:space=\"preserve\"> 字&amp; </x:t></d:r>") > 0);
    assert(find(result,"<r><t xml:space=\"preserve\"> 字&amp; </t></r>") > 0);
}

fn test_splice_rejects_foreign_runs_and_preserves_aliased_revision() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(bytes) && opc::open(bytes[..],book));
    let revision = "<d:ins d:id=\"3\" d:author=\"审阅人\"><d:r><d:t>abc</d:t></d:r></d:ins>";
    let doc = str("<d:document xmlns:d=\"",markup::WORD_NS,"\"><d:body xmlns:w=\"urn:vendor\">",
        "<d:p><w:r><w:t>abc</w:t></w:r></d:p><d:p>",revision,"</d:p></d:body></d:document>");
    let settings = str("<w:settings xmlns:w=\"",markup::WORD_NS,"\"><w:trackRevisions w:val=\"false\"/></w:settings>");
    assert(opc::set_part(book,"word/document.xml",doc[..]));
    assert(opc::set_part(book,"word/settings.xml",settings[..]));
    assert(!docx_splice::apply(book,1,0,1,"x"));
    assert(!docx_splice::apply(book,2,0,1,"x",true));
    assert(opc::read(book,"word/document.xml") == doc[..]);
    assert(docx_splice::apply(book,2,3,0,"!",true));
    assert(find(opc::read(book,"word/document.xml"),str(revision,"<d:r><d:t xml:space=\"preserve\">!</d:t></d:r>")) > 0);
}
