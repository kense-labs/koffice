import std;
import koffice_docx;
import koffice_opc;
import koffice_xml;

fn make_doc(book: opc::Book&, paragraphs: const u8[:]) {
    var bytes: u8[>..] = [];
    assert(markup::create_blank_docx(bytes) && opc::open(bytes[..], book));
    let src = str(opc::XML, "<w:document xmlns:w=\"", markup::WORD_NS, "\"><w:body>", paragraphs, "<w:sectPr/></w:body></w:document>");
    assert(opc::set_part(book, "word/document.xml", src[..]));
}

fn test_docx_splice_preserves_runs_bookmarks_and_comments() {
    var book = opc::Book { .. };
    make_doc(book, "<w:p><w:r><w:t>unchanged</w:t></w:r></w:p><w:p><w:pPr><w:keepNext/></w:pPr><w:bookmarkStart w:id=\"4\" w:name=\"anchor\"/><w:r><w:rPr><w:b/></w:rPr><w:t>A中</w:t></w:r><w:r><w:rPr><w:i/></w:rPr><w:t>&amp;甲B</w:t></w:r><w:bookmarkEnd w:id=\"4\"/></w:p>");
    assert(docx_review::add(book, 2, "审阅", "原批注") == 1);
    var original = opc::Book { .. };
    opc::clone_book(book, original);
    assert(docx_splice::apply(book, 2, 1, 7, "😀<新>&"));
    assert(docx_splice::apply(book, 2, 12, 0, "  "));
    let src = opc::read(book, "word/document.xml");
    assert(find(src, "<w:b/></w:rPr><w:t>A😀</w:t>") >= 0);
    assert(find(src, "<w:i/></w:rPr><w:t xml:space=\"preserve\">&lt;新&gt;&amp;B  </w:t>") >= 0);
    assert(find(src, "<w:bookmarkStart w:id=\"4\" w:name=\"anchor\"/>") >= 0);
    assert(find(src, "<w:bookmarkEnd w:id=\"4\"/>") >= 0);
    assert(find(src, "<w:commentRangeEnd w:id=\"1\"/>") >= 0);
    assert(find(src, "<w:p><w:r><w:t>unchanged</w:t></w:r></w:p>") >= 0);
    var bytes: u8[>..] = [];
    var check = opc::Book { .. };
    assert(opc::save_book(book, bytes) && opc::open(bytes[..], check));
    for _, i in original.parts {
        let key = opc::name(original, i);
        if key != "word/document.xml" { assert(opc::read(check, key) == opc::read(original, key)); }
    }
    var doc = writer::WriterDocument { .. };
    assert(docx_review::load(check, doc) && doc.comments[0].anchor_path[..] == "/body/p[2]");
}

fn test_docx_splice_empty_paragraphs_runs_and_deletion() {
    var book = opc::Book { .. };
    make_doc(book, "<w:p w:rsidR=\"12345678\"/><w:p><w:pPr><w:jc w:val=\"left\"/></w:pPr></w:p><w:p><w:r><w:rPr><w:b/></w:rPr><w:t/></w:r></w:p><w:p><w:r><w:t xml:space=\"default\"></w:t></w:r></w:p>");
    assert(docx_splice::apply(book, 1, 0, 0, " 新段落 "));
    assert(docx_review::add(book, 2, "甲", "空段") == 1);
    assert(docx_splice::apply(book, 2, 0, 0, "<&>"));
    assert(docx_splice::apply(book, 3, 0, 0, " 字 "));
    assert(docx_splice::apply(book, 4, 0, 0, " tail"));
    let src = opc::read(book, "word/document.xml");
    assert(find(src, "<w:p w:rsidR=\"12345678\"><w:r><w:t xml:space=\"preserve\"> 新段落 </w:t>") >= 0);
    assert(find(src, "</w:pPr><w:commentRangeStart w:id=\"1\"/><w:r><w:t xml:space=\"preserve\">&lt;&amp;&gt;</w:t></w:r><w:commentRangeEnd") >= 0);
    assert(find(src, "<w:b/></w:rPr><w:t xml:space=\"preserve\"> 字 </w:t>") >= 0);
    assert(find(src, "<w:t xml:space=\"preserve\"> tail</w:t>") >= 0);
    assert(docx_splice::apply(book, 1, 0, 11, ""));
    assert(docx_splice::apply(book, 1, 0, 0, "重写"));
    assert(find(opc::read(book, "word/document.xml"), ">重写</w:t>") >= 0);
}

fn test_docx_splice_rejects_complex_markup_and_invalid_offsets() {
    var book = opc::Book { .. };
    make_doc(book, "<w:p><w:r><w:t>A😀中</w:t></w:r></w:p><w:p><w:ins><w:r><w:t>inserted</w:t></w:r></w:ins></w:p><w:p><w:r><w:drawing/></w:r></w:p><w:p><w:r><w:fldChar w:fldCharType=\"begin\"/></w:r></w:p><w:p><w:r><w:t>formula</w:t></w:r></w:p><w:p><w:r><w:fldChar w:fldCharType=\"end\"/></w:r></w:p><w:p><w:r><w:t>safe</w:t></w:r></w:p>");
    let before = str(book.buffer[..]);
    assert(!docx_splice::apply(book, 0, 0, 0, "x"));
    assert(!docx_splice::apply(book, 8, 0, 0, "x"));
    assert(!docx_splice::apply(book, 1, -1, 0, "x"));
    assert(!docx_splice::apply(book, 1, 2, 0, "x"));
    assert(!docx_splice::apply(book, 1, 1, 1, "x"));
    assert(!docx_splice::apply(book, 1, 5, 4, "x"));
    assert(!docx_splice::apply(book, 1, 1, -1, "x"));
    assert(!docx_splice::apply(book, 1, 9, 0, "x"));
    let bad: u8[1] = [255];
    assert(!docx_splice::apply(book, 1, 0, 0, bad[..]));
    for i in 5 { assert(!docx_splice::apply(book, i + 2, 0, 0, "x")); }
    assert(book.buffer[..] == before[..]);
    assert(docx_splice::apply(book, 7, 4, 0, "&"));
    assert(find(opc::read(book, "word/document.xml"), ">safe&amp;</w:t>") >= 0);
}

fn test_docx_local_edits_around_revision_boundaries() {
    var book = opc::Book { .. };
    let plain = "<w:r><w:rPr><w:b/></w:rPr><w:t>ABC</w:t></w:r>";
    let inserted = "<w:ins w:id=\"3\" w:author=\"审阅人\"><w:r><w:t>签订</w:t></w:r></w:ins>";
    let deleted = "<w:del w:id=\"4\" w:author=\"审阅人\"><w:r><w:delText>旧</w:delText></w:r></w:del>";
    make_doc(book,str("<w:p>",plain,deleted,inserted,"</w:p>"));
    let settings = str("<w:settings xmlns:w=\"",markup::WORD_NS,"\"><w:trackRevisions w:val=\"false\"/></w:settings>");
    assert(!docx_splice::apply(book,1,9,0,"added",true));
    assert(opc::set_part(book,"word/settings.xml",settings[..]));
    let before = str(opc::read(book,"word/document.xml"));
    assert(!docx_splice::apply(book,1,9,0,"remote"));
    assert(!docx_splice::apply(book,1,6,0,"inside",true));
    assert(!docx_splice::apply(book,1,3,6,"replace",true));
    assert(!docx_splice::apply(book,1,2,4,"cross",true));
    assert(opc::read(book,"word/document.xml") == before[..]);
    assert(docx_splice::apply(book,1,1,1,"X",true));
    assert(docx_splice::apply(book,1,9,0," After🌟",true));
    let changed = opc::read(book,"word/document.xml");
    assert(find(changed,"<w:b/></w:rPr><w:t>AXC</w:t>") > 0);
    assert(find(changed,str(deleted,inserted,"<w:r><w:t xml:space=\"preserve\"> After🌟</w:t></w:r>")) > 0);
    assert(opc::read(book,"word/settings.xml") == settings[..]);
    let enabled = str("<w:settings xmlns:w=\"",markup::WORD_NS,"\"><w:trackRevisions/></w:settings>");
    assert(opc::set_part(book,"word/settings.xml",enabled[..]));
    assert(!docx_splice::apply(book,1,9,0,"new",true));
}
