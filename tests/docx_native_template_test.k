import std;
import koffice_docx;
import koffice_opc;

fn test_native_word_table_serializes_grid_rows_and_cell_text() {
    var book = opc::Book { .. };
    assert(native_template::blank(opc::KIND_WORD,book));
    var path: u8[>..] = [];
    var node: u8[>..] = [];
    assert(ooxml_rich::insert_word_table(book,"/body",1,2,path,node)=="");
    let table = "/body/tbl[1]";
    let cell = "/body/tbl[1]/tr[1]/tc[2]";
    assert(ooxml_edit::set_word_text(book,cell,"条款 & 甲",node)=="");
    assert(ooxml_rich::insert_word_row(book,table,3,path,node)=="");
    assert(ooxml_rich::insert_word_cell(book,"/body/tbl[1]/tr[2]"," 末尾 ",path,node)=="");
    let xml = opc::read(book,"word/document.xml");
    let decl = str(" xmlns:w=\"",markup::WORD_NS,"\"");
    assert(find(xml,str("<w:tbl",decl[..],"><w:tblPr>")[..])>0);
    assert(find(xml,str("<w:tr",decl[..],"><w:tc",decl[..],">")[..])>0);
    assert(find(xml,"<w:gridCol w:w=\"4680\"/><w:gridCol w:w=\"4680\"/>")>0);
    assert(find(xml,str("<w:gridCol",decl[..]," w:w=\"3120\"/>")[..])>0);
    assert(find(xml,"<w:t>条款 &amp; 甲</w:t>")>0 && find(xml,"<w:t></w:t>")>0);
    assert(find(xml,"<w:t xml:space=\"preserve\"> 末尾 </w:t>")>0);
}

fn test_native_word_spacing_and_legacy_serialization() {
    var book = opc::Book { .. };
    var other = opc::Book { .. };
    assert(native_template::blank(opc::KIND_WORD,book));
    assert(office_dump::blank(opc::KIND_WORD,other));
    assert(native_template::matches(book) && !native_template::matches(other));
    var path: u8[>..] = [];
    var node: u8[>..] = [];
    assert(ooxml_edit::insert_paragraph(book,"/body","x&<>\"'y\nz\tq\n　边界",path,node)=="");
    let doc = opc::read(book,"word/document.xml");
    assert(find(doc,"<w:t>x&amp;&lt;&gt;&quot;&apos;y</w:t><w:br/>")>0);
    assert(find(doc,"<w:t xml:space=\"preserve\">z\tq</w:t>")>0);
    assert(find(doc,"<w:t xml:space=\"preserve\">　边界</w:t>")>0);
    assert(ooxml_edit::insert_paragraph(other,"/body","Plain",path,node)=="");
    assert(find(opc::read(other,"word/document.xml"),"<w:t xml:space=\"preserve\">Plain</w:t>")>0);
}
