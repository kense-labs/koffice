import std;
import koffice_docx;
import koffice_opc;

fn test_word_add_part_refuses_to_capture_dangling_header_target() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(bytes) && opc::open(bytes[..],book));
    let source = str("<w:document xmlns:w=\"",markup::WORD_NS,"\" xmlns:r=\"",opc::R,
        "\"><w:body><w:p><w:pPr><w:sectPr><w:headerReference w:type=\"first\" r:id=\"rId7\"/></w:sectPr></w:pPr></w:p>",
        "<w:sectPr><w:titlePg/></w:sectPr></w:body></w:document>");
    let link = opc::relation(7,"header","header1.xml");
    let links = opc::relations(link[..]);
    let owner = "word/_rels/document.xml.rels";
    assert(opc::set_part(book,"word/document.xml",source[..]));
    assert(opc::set_part(book,owner,links[..]));
    var part = ooxml::CreatedPart { .. };
    let original = book.buffer.len;
    assert(ooxml::add_part(book,"/","header","",part) == "use.office.relationship_target_missing");
    assert(opc::index(book,"word/header1.xml") < 0 && book.buffer.len == original);
    assert(opc::read(book,owner) == links[..] && opc::read(book,"word/document.xml") == source[..]);
    let existing = str("<w:hdr xmlns:w=\"",markup::WORD_NS,"\"><w:p/></w:hdr>");
    assert(opc::set_part(book,"word/header1.xml",existing[..]));
    let duplicate = opc::relations(str(link[..],link[..])[..]);
    assert(opc::set_part(book,owner,duplicate[..]));
    assert(ooxml::add_part(book,"/","footer","",part) == "use.office.relationship_id_duplicate");
    assert(opc::index(book,"word/footer1.xml") < 0 && opc::read(book,owner) == duplicate[..]);
    assert(opc::set_part(book,owner,links[..]));
    assert(ooxml::add_part(book,"/","header","",part) == "");
    assert(part.path[..] == "/header[2]" && part.part[..] == "word/header2.xml" && part.rid[..] == "rId1");
    assert(opc::read(book,"word/document.xml") == source[..] && opc::read(book,"word/header1.xml") == existing[..]);
}

fn test_word_add_part_checks_existing_header_dependencies() {
    var raw: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(raw) && opc::open(raw[..],book));
    var header = ooxml::CreatedPart { .. };
    assert(ooxml::add_part(book,"/","header","",header) == "");
    let links = "word/_rels/header1.xml.rels";
    assert(opc::set_part(book,links,opc::relations(opc::relation(1,"image","media/missing.png")[..])[..]));
    var footer = ooxml::CreatedPart { .. };
    assert(ooxml::add_part(book,"/","footer","",footer) == "use.office.relationship_target_missing");
    assert(opc::index(book,"word/footer1.xml") < 0);
    let external = str("<Relationship Id=\"rId1\" Type=\"",opc::R,"/hyperlink\" TargetMode=\"External\" Target=\"https://example.invalid/\"/>");
    assert(opc::set_part(book,links,opc::relations(external[..])[..]));
    assert(ooxml::add_part(book,"/","footer","",footer) == "");
    assert(footer.path[..] == "/footer[1]" && footer.rid[..] == "rId2");
}

fn test_word_add_part_preserves_locally_scoped_section_aliases() {
    var raw: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(raw) && opc::open(raw[..],book));
    let start = str("<d:document xmlns:d=\"",markup::WORD_NS,"\"><d:body><d:sectPr");
    let end = "><d:footerReference d:type=\"default\" rel:id=\"rId7\"/></d:sectPr></d:body></d:document>";
    assert(opc::set_part(book,"word/document.xml",str(start[..],end)[..]));
    var part = ooxml::CreatedPart { .. };
    assert(ooxml_edit::main_xml_error(opc::KIND_WORD,opc::read(book,"word/document.xml"),false) == "use.office.xml_namespace_invalid");
    assert(opc::index(book,"word/header1.xml") < 0);
    let valid = str(start[..]," xmlns:rel=\"",opc::R,"\"",end);
    assert(ooxml_edit::main_xml_error(opc::KIND_WORD,valid[..],false) == "");
    assert(opc::set_part(book,"word/document.xml",valid[..]));
    assert(ooxml::add_part(book,"/","header","",part) == "");
    assert(opc::read(book,"word/document.xml") == valid[..]);
}
