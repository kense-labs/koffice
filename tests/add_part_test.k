import std;
import koffice_docx;
import koffice_opc;
import koffice_xml;

fn test_add_part_word_receipt_and_repeated_headers() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(bytes) && opc::open(bytes[..],book));
    let original = str(opc::read(book,"word/document.xml"));
    assert(opc::set_part(book,"word/header1.xml","<existing/>"));
    let old_rels = str("<r:Relationships xmlns:r=\"",opc::REL,"\"><r:Relationship Id=\"rId2\" Type=\"",opc::R,
                       "/styles\" Target=\"styles.xml\"/></r:Relationships>");
    assert(opc::set_part(book,"word/_rels/document.xml.rels",old_rels[..]));
    var missing = ooxml::CreatedPart { .. };
    let initial = book.buffer.len;
    assert(ooxml::add_part(book,"/","header","",missing) == "use.office.relationship_target_missing");
    assert(book.buffer.len == initial && opc::index(book,"word/header2.xml") < 0);
    assert(opc::set_part(book,"word/styles.xml",str("<w:styles xmlns:w=\"",markup::WORD_NS,"\"/>")[..]));
    var first = ooxml::CreatedPart { .. };
    assert(ooxml::add_part(book,"/","HEADER"," A & B ",first) == "");
    assert(first.path[..] == "/header[1]" && first.part[..] == "word/header2.xml" && first.rid[..] == "rId1");
    assert(find(opc::read(book,first.part[..])," A &amp; B ") >= 0);
    var second = ooxml::CreatedPart { .. };
    assert(ooxml::add_part(book,"/","header","",second) == "");
    assert(second.path[..] == "/header[2]" && second.rid[..] == "rId3");
    var footer = ooxml::CreatedPart { .. };
    assert(ooxml::add_part(book,"/","footer","",footer) == "");
    assert(find(opc::read(book,"word/footer1.xml"),"<w:p/></w:ftr>") >= 0);
    assert(opc::read(book,"word/header1.xml") == "<existing/>");
    assert(opc::read(book,"word/document.xml") == original[..]);
    assert(find(opc::read(book,"word/_rels/document.xml.rels"),"<r:Relationship Id=\"rId3\"") >= 0);
    var json: u8[>..] = [];
    ooxml::created_part_json(first,json);
    assert(find(json[..],"\"part\":\"/word/header2.xml\"") >= 0 && find(json[..],"\"ownerPart\":\"/word/document.xml\"") >= 0);
}

fn test_add_part_chart_reuses_worksheet_drawing_and_preserves_suffix() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    let sheet = "xl/worksheets/sheet1.xml";
    let src = str("<x:worksheet xmlns:x=\"",markup::XL_NS,"\"><x:sheetData/><x:tableParts count=\"0\"/><x:extLst/></x:worksheet>");
    assert(opc::set_part(book,sheet,src[..]));
    var first = ooxml::CreatedPart { .. };
    assert(ooxml::add_part(book,"/sheet1","chart","",first) == "");
    assert(first.owner[..] == "xl/drawings/drawing1.xml" && first.path[..] == "/Sheet1/chart[1]");
    let annotated = str(opc::read(book,sheet));
    assert(find(annotated[..],"<x:drawing ") > 0 && find(annotated[..],"/><x:tableParts") > find(annotated[..],"<x:drawing "));
    let drawing = str(opc::read(book,first.owner[..]));
    var second = ooxml::CreatedPart { .. };
    assert(ooxml::add_part(book,"/Sheet1","chart","",second) == "");
    assert(second.owner[..] == first.owner[..] && second.path[..] == "/Sheet1/chart[2]" && second.rid[..] == "rId2");
    assert(annotated[..] == opc::read(book,sheet) && drawing[..] == opc::read(book,second.owner[..]));
    assert(find(opc::read(book,"xl/drawings/_rels/drawing1.xml.rels"),"../charts/chart2.xml") >= 0);
    assert(find(opc::read(book,"[Content_Types].xml"),"/xl/charts/chart1.xml") >= 0);
    assert(xml_dom::validate(opc::read(book,second.part[..])));
}

fn test_add_part_rollback_on_invalid_drawing_and_content_type_conflict() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    var created = ooxml::CreatedPart { .. };
    assert(ooxml::add_part(book,"/Sheet1","header","",created) == ooxml::PART_TYPE);
    assert(ooxml::add_part(book,"/","chart","",created) == ooxml::PART_PARENT);
    assert(ooxml::add_part(book,"/Missing","chart","",created) == ooxml::PART_MISSING);
    assert(ooxml::add_part(book,"/Sheet1/A1","chart","",created) == ooxml::PART_MISSING);
    let broken = str("<x:worksheet xmlns:x=\"",markup::XL_NS,"\"><x:sheetData/><x:drawing/></x:worksheet>");
    let sheet = "xl/worksheets/sheet1.xml";
    let saved = str(opc::read(book,sheet));
    let populated = str("<worksheet xmlns=\"",markup::XL_NS,"\"><sheetData><row r=\"1\"><c r=\"A1\"><v>1</v></c></row></sheetData></worksheet>");
    assert(opc::set_part(book,sheet,populated[..]));
    assert(ooxml::add_part(book,"/Sheet1/A1","chart","",created) == ooxml::PART_PARENT);
    assert(opc::set_part(book,sheet,broken[..]));
    assert(ooxml::add_part(book,"/Sheet1","chart","",created) == ooxml::PART_BAD_DRAWING);
    assert(opc::set_part(book,sheet,saved[..]));
    assert(opc::set_part(book,"[Content_Types].xml","<Types><Override PartName=\"/xl/charts/chart1.xml\" ContentType=\"other\"/></Types>"));
    let start = book.buffer.len;
    var conflict = ooxml::CreatedPart { .. };
    assert(ooxml::add_part(book,"/Sheet1","chart","",conflict) == "use.office.content_type_conflict");
    assert(book.buffer.len == start && opc::index(book,"xl/drawings/drawing1.xml") < 0 && opc::read(book,sheet) == saved[..]);
}

fn test_add_part_slide_and_strict_word_chart() {
    var bytes: u8[>..] = [];
    var deck = opc::Book { .. };
    assert(markup::create_blank_pptx(bytes) && opc::open(bytes[..],deck));
    var path: u8[>..] = [];
    var node: u8[>..] = [];
    assert(ooxml_edit::add_slide(deck,path,node));
    var chart = ooxml::CreatedPart { .. };
    assert(ooxml::add_part(deck,path[..],"chart","",chart) == "");
    assert(chart.path[..] == "/slide[1]/chart[1]" && chart.owner[..] == "ppt/slides/slide1.xml");
    assert(find(opc::read(deck,"ppt/slides/_rels/slide1.xml.rels"),"../charts/chart1.xml") >= 0);
    var word = opc::Book { .. };
    bytes.clear();
    assert(markup::create_blank_docx(bytes) && opc::open(bytes[..],word));
    let strict = str("<d:document xmlns:d=\"",ooxml::PART_WORD_STRICT,"\"><d:body/></d:document>");
    assert(opc::set_part(word,"word/document.xml",strict[..]));
    var created = ooxml::CreatedPart { .. };
    assert(ooxml::add_part(word,"/","chart","",created) == "");
    assert(find(opc::read(word,"word/charts/chart1.xml"),"http://purl.oclc.org/ooxml/drawingml/chart") >= 0);
    assert(find(opc::read(word,"word/_rels/document.xml.rels"),ooxml::PART_R_STRICT) >= 0);
}
