import std;
import koffice_opc;
import koffice_xml;
import koffice_docx;

fn test_replace_visible_text_across_runs_and_preserve_reviews() {
    var raw: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(raw) && opc::open(raw[..], book));
    let doc = str(opc::XML, "<w:document xmlns:w=\"", markup::WORD_NS, "\"><w:body>",
        "<w:p><w:pPr><w:keepNext/></w:pPr><w:r><w:rPr><w:b/></w:rPr><w:t>前甲</w:t></w:r>",
        "<w:r><w:rPr><w:i/></w:rPr><w:t>&amp;</w:t></w:r><w:r><w:t>乙后甲&amp;乙</w:t></w:r></w:p>",
        "<w:tbl><w:tr><w:tc><w:p><w:r><w:t>甲&amp;乙</w:t></w:r></w:p></w:tc></w:tr></w:tbl>",
        "<w:sectPr/></w:body></w:document>");
    assert(opc::set_part(book, "word/document.xml", doc[..]));
    assert(docx_review::add(book, 1, "甲&乙", "甲&乙") == 1);
    var before = opc::Book { .. };
    opc::clone_book(book, before);
    assert(docx_search::replace_all(book, "甲&乙", "新😀<终> ") == 3);
    let text = opc::read(book, "word/document.xml");
    assert(find(text, "<w:rPr><w:b/></w:rPr><w:t>前新</w:t>") >= 0);
    assert(find(text, "<w:rPr><w:i/></w:rPr><w:t>😀</w:t>") >= 0);
    assert(find(text, "<w:t xml:space=\"preserve\">&lt;终&gt; 后新😀&lt;终&gt; </w:t>") >= 0);
    assert(find(text, "<w:commentRangeStart w:id=\"1\"/>") >= 0);
    assert(find(text, "<w:commentRangeEnd w:id=\"1\"/>") >= 0);
    assert(find(text, "<w:commentReference w:id=\"1\"/>") >= 0);
    assert(find(text, "<w:keepNext/>") >= 0);
    for _, i in before.parts {
        let name = opc::name(before, i);
        if name != "word/document.xml" { assert(opc::read(book, name) == opc::read(before, name)); }
    }
    var out: u8[>..] = [];
    var check = opc::Book { .. };
    assert(opc::save_book(book, out) && opc::open(out[..], check));
    var writer_doc = writer::WriterDocument { .. };
    assert(docx_review::load(check, writer_doc));
    assert(writer_doc.comments[0].text[..] == "甲&乙" && writer_doc.comments[0].anchor_path[..] == "/body/p[1]");
    assert(docx_search::replace_all(check, "新😀<终> ", "") == 3);
    var visible: u8[>..] = [];
    assert(xml_dom::extract_t_text(opc::read(check, "word/document.xml"), visible) && visible[..] == "前后");
}

fn test_replace_respects_word_boundaries_and_hidden_text() {
    var raw: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(raw) && opc::open(raw[..], book));
    let doc = str(opc::XML, "<w:document xmlns:w=\"", markup::WORD_NS, "\" xmlns:a=\"", markup::DRAW_NS, "\"><w:body>",
        "<w:p><w:r><w:t>A</w:t><w:br/><w:t>B</w:t><w:t>A</w:t><w:tab/><w:t>B</w:t><w:t>A</w:t></w:r></w:p>",
        "<w:p><w:r><w:t>B</w:t><w:t>A</w:t><w:fldChar w:fldCharType=\"begin\"/><w:instrText>AB</w:instrText>",
        "<w:fldChar w:fldCharType=\"end\"/><w:t>B</w:t></w:r>",
        "<w:del><w:r><w:delText>AB</w:delText></w:r></w:del>",
        "<w:moveFrom><w:r><w:t>AB</w:t></w:r></w:moveFrom>",
        "<w:r><w:drawing><a:t>AB</a:t></w:drawing></w:r>",
        "<w:r><w:t xml:space=\"default\">ABA</w:t></w:r><w:r><w:t>BAB</w:t></w:r></w:p>",
        "</w:body></w:document>");
    assert(opc::set_part(book, "word/document.xml", doc[..]));
    let before = book.buffer.len;
    assert(docx_search::replace_all(book, "", "x") == -1);
    assert(docx_search::replace_all(book, "ab", "x") == 0);
    assert(docx_search::replace_all(book, "AB", "AB") == 3);
    assert(book.buffer.len == before);
    assert(docx_search::replace_all(book, "AB", " ") == 3);
    let current = opc::read(book, "word/document.xml");
    assert(starts_with(current, doc[..find(doc[..], "<w:t xml:space=")]));
    assert(find(current, "<w:t xml:space=\"preserve\">  </w:t>") >= 0);
    assert(find(current, "<w:t xml:space=\"preserve\"> </w:t>") >= 0);
}

fn test_replace_atomic_failure_and_nonoverlapping_occurrences() {
    var raw: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(raw, "aaaaa") && opc::open(raw[..], book));
    assert(docx_search::replace_all(book, "aa", "aaa") == 2);
    assert(find(opc::read(book, "word/document.xml"), ">aaaaaaa</w:t>") >= 0);
    let broken = "<w:document><w:body><w:p><w:r><w:t>match</w:t></w:r></w:p></w:body>";
    assert(opc::set_part(book, "word/document.xml", broken));
    let before = book.buffer.len;
    assert(docx_search::replace_all(book, "match", "blocked") == -1);
    assert(book.buffer.len == before && opc::read(book, "word/document.xml") == broken);
}
