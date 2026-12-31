import std;
import os;
import koffice_opc;
import koffice_docx;
import koffice_xml;

fn test_docx_review_roundtrip() {
    var raw: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(raw, "正文") && opc::open(raw[..], book));
    assert(docx_review::add(book, 1, "甲&\"乙", " 备注 <&> ") == 1);
    assert(docx_review::reply(book, 1, "乙", "已确认 & 检查"));
    assert(docx_review::resolve(book, 1, true));
    assert(docx_review::next_id(book) == 2);
    var out: u8[>..] = [];
    var check = opc::Book { .. };
    assert(opc::save_book(book, out) && opc::open(out[..], check));
    var doc = writer::WriterDocument { .. };
    assert(docx_review::load(check, doc));
    assert(doc.comments.len == 1 && doc.replies.len == 1);
    assert(doc.comments[0].id == 1 && doc.comments[0].anchor_path[..] == "/body/p[1]");
    assert(doc.comments[0].author[..] == "甲&\"乙" && doc.comments[0].text[..] == " 备注 <&> ");
    assert(doc.comments[0].resolved && doc.replies[0].text[..] == "已确认 & 检查");
    assert(doc.replies[0].comment_id == 1 && doc.replies[0].author[..] == "乙");
    assert(docx_review::resolve(check, 1, false) && docx_review::load(check, doc));
    assert(!doc.comments[0].resolved && doc.replies.len == 1);
    let links = opc::read(check, "word/_rels/document.xml.rels");
    assert(find(links, "Target=\"comments.xml\"") >= 0 && find(links, "Target=\"commentsExtended.xml\"") >= 0);
    let types = opc::read(check, "[Content_Types].xml");
    assert(find(types, "wordprocessingml.comments+xml") >= 0 && find(types, "wordprocessingml.commentsExtended+xml") >= 0);
}

fn test_docx_existing_review_and_unrelated_parts_preserved() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(read_file("tests/fixtures/docx/ent_lossless_01.docx", bytes) && opc::open(bytes[..], book));
    var original = opc::Book { .. };
    opc::clone_book(book, original);
    let note = opc::read(original, "word/comments.xml");
    let source = opc::read(original, "word/document.xml");
    let pos = find(source, "<w:ins ");
    let end = find(source, "</w:ins>");
    assert(pos >= 0 && end > pos);
    assert(docx_review::add(book, 2, "审阅者", "第二段") == 1);
    let current = opc::read(book, "word/comments.xml");
    assert(starts_with(current, note[..find(note, "</w:comments>")]));
    let docxml = opc::read(book, "word/document.xml");
    assert(find(docxml, source[pos..end + 8]) >= 0);
    assert(find(docxml, "</w:pPr><w:commentRangeStart w:id=\"1\"/>") >= 0);
    assert(find(docxml, "</w:ins><w:commentRangeEnd w:id=\"1\"/>") >= 0);
    assert(find(docxml, "<w:commentReference w:id=\"1\"/>") >= 0);
    assert(docx_review::reply(book, 0, "法务", "同意"));
    assert(docx_review::resolve(book, 0, true));
    var out: u8[>..] = [];
    var check = opc::Book { .. };
    assert(opc::save_book(book, out) && opc::open(out[..], check));
    for _, i in original.parts {
        let name = opc::name(original, i);
        if name == "word/document.xml" || name == "word/comments.xml" || name == "[Content_Types].xml" { continue; }
        assert(opc::read(original, name) == opc::read(check, name));
    }
    var doc = writer::WriterDocument { .. };
    assert(docx_review::load(check, doc));
    assert(doc.comments.len == 2 && doc.comments[0].id == 0 && doc.comments[0].resolved);
    assert(doc.comments[0].text[..] == "Reviewed fixture 1" && doc.comments[0].author[..] == "Legal");
    assert(doc.replies.len == 1 && doc.replies[0].comment_id == 0 && doc.replies[0].text[..] == "同意");
    assert(doc.comments[1].anchor_path[..] == "/body/p[2]" && doc.comments[1].text[..] == "第二段");
}

fn test_docx_review_rejects_invalid_edits_atomically() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(bytes, "only") && opc::open(bytes[..], book));
    let before = str(book.buffer[..]);
    let count = book.parts.len;
    assert(docx_review::add(book, 2, "Alice", "absent") < 0);
    assert(docx_review::add(book, 1, "", "absent") < 0);
    assert(!docx_review::reply(book, 9, "Alice", "missing"));
    assert(!docx_review::resolve(book, -1, true));
    assert(book.buffer[..] == before[..] && book.parts.len == count);
    assert(opc::set_part(book, "word/comments.xml", "<w:comments>"));
    let bad = str(book.buffer[..]);
    assert(docx_review::add(book, 1, "Alice", "blocked") < 0);
    assert(book.buffer[..] == bad[..]);
}

fn test_decide_tracked_runs_and_preserve_comment_anchors() {
    var raw: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(raw,"test") && opc::open(raw[..],book));
    let begin = """<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p>""";
    let end = "</w:p></w:body></w:document>";
    let add = """<w:ins w:id="4"><w:r><w:rPr><w:b/></w:rPr><w:t>新</w:t></w:r></w:ins>""";
    let del = """<w:del w:id="5"><w:r><w:delText xml:space="preserve"> 旧 &amp; 文 </w:delText></w:r></w:del>""";
    let main = "word/document.xml";
    for i in 4 {
        let source = str(begin,add,del,end);
        assert(opc::set_part(book,main,source[..]));
        let keep_new = i%2 == 1;
        let keep_old = i < 2;
        var doc = writer::WriterDocument { .. };
        docx_review::preview_revision(source[..],doc);
        assert(doc.pending_revision == 4 && !doc.pending_deletion && doc.revision_preview[..] == "新");
        assert(docx_review::decide_text_revision(book,4,keep_new));
        assert(!docx_review::decide_text_revision(book,4,true));
        assert(docx_review::decide_text_revision(book,5,!keep_old));
        let expected = str(begin,if keep_new { "<w:r><w:rPr><w:b/></w:rPr><w:t>新</w:t></w:r>" } else { "" },
            if keep_old { """<w:r><w:t xml:space="preserve"> 旧 &amp; 文 </w:t></w:r>""" } else { "" },end);
        assert(opc::read(book,main) == expected[..]);
    }
    let bad: const u8[:][4] = [
        """<w:ins w:id="4"><w:r><w:t>2</w:t></w:r></w:ins>""",
        """<w:ins w:id="6"><w:commentRangeStart w:id="2"/><w:r><w:t>X</w:t></w:r></w:ins>""",
        """<w:ins w:id="6"><w:ins w:id="7"><w:r><w:t>X</w:t></w:r></w:ins></w:ins>""",
        """<w:ins w:id="6"><w:r><w:drawing/></w:r></w:ins>"""
    ];
    for fragment,i in bad {
        let src = str(begin,add,fragment,end);
        assert(opc::set_part(book,main,src[..]));
        assert(!docx_review::decide_text_revision(book,if i == 0 { 4 } else { 6 },false));
        assert(opc::read(book,main) == src[..]);
    }
}
