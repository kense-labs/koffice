import std;
import koffice_docx;
import koffice_opc;
import koffice_xml;

const MAIN: const u8[:] = "word/document.xml";

fn body(book: opc::Book&, value: const u8[:]) {
    var bytes: u8[>..] = [];
    assert(markup::create_blank_docx(bytes) && opc::open(bytes[..],book));
    let xml = str("<d:document xmlns:d=\"",markup::WORD_NS,"\" xmlns:x=\"urn:metadata\"><d:body>",value,
                  "<d:sectPr><d:pgSz/></d:sectPr></d:body></d:document>");
    assert(opc::set_part(book,MAIN,xml[..]));
}

fn test_word_paragraph_reuses_blank_and_inserts_before_only_body_section() {
    var book = opc::Book { .. };
    body(book,"<d:p d:rsidR=\"abcd\"/>");
    var path: u8[>..] = [];
    var node: u8[>..] = [];
    assert(ooxml_edit::insert_paragraph(book,"/"," 甲<&>\r\n乙 ",path,node) == "");
    assert(path[..] == "/body/p[1]" && find(node[..],"\"text\":\" 甲<&>\\n乙 \"") >= 0);
    assert(find(opc::read(book,MAIN),"<d:p d:rsidR=\"abcd\"><d:r>") >= 0);
    assert(find(opc::read(book,MAIN),"甲&lt;&amp;&gt;</d:t><d:br/>") >= 0);
    let original = str(opc::read(book,MAIN));
    assert(ooxml_edit::insert_paragraph(book,"/body/p[1]","bad",path,node) == "use.office.mutation_path_unsupported");
    assert(!ooxml_edit::add_paragraph(book,"bad\x01",path,node));
    assert(opc::read(book,MAIN) == original[..]);
    var sections = opc::Book { .. };
    let nested = "<d:p><d:pPr><d:sectPr/></d:pPr><d:r><d:t>first</d:t></d:r></d:p>";
    body(sections,nested);
    assert(ooxml_edit::add_paragraph(sections,"next",path,node));
    assert(path[..] == "/body/p[2]");
    assert(find(opc::read(sections,MAIN),str(nested,"<d:p><d:r>")[..]) >= 0);
    assert(find(opc::read(sections,MAIN),"next</d:t></d:r></d:p><d:sectPr>") >= 0);
}

fn test_word_rows_cells_grid_and_nested_tables_round_trip() {
    var book = opc::Book { .. };
    body(book,"<d:p/>");
    var path: u8[>..] = [];
    var node: u8[>..] = [];
    let table = "/body/tbl[1]";
    let row = "/body/tbl[1]/tr[2]";
    let cell = "/body/tbl[1]/tr[2]/tc[3]";
    assert(ooxml_rich::insert_word_table(book,"/",1,2,path,node) == "" && path[..] == table);
    assert(ooxml_rich::insert_word_row(book,table,-1,path,node) == "" && path[..] == row);
    assert(find(node[..],"\"childCount\":2") >= 0 && find(node[..],"/tr[2]/tc[2]") >= 0);
    assert(ooxml_rich::insert_word_cell(book,row," 价&税 ",path,node) == "" && path[..] == cell);
    assert(find(node[..],"\"text\":\" 价&税 \"") >= 0);
    assert(ooxml_rich::insert_word_row(book,table,-1,path,node) == "" && find(node[..],"/tr[3]/tc[3]") >= 0);
    var grid: xml_dom::Span[>..] = [];
    assert(xml_dom::find_spans_at_depth(opc::read(book,MAIN),"gridCol",5,grid) && grid.len == 3);
    assert(ooxml_rich::insert_word_table(book,cell,1,1,path,node) == "");
    let inside = "/body/tbl[1]/tr[2]/tc[3]/tbl[1]/tr[1]/tc[1]";
    assert(ooxml_edit::set_word_text(book,inside,"内",node) == "");
    assert(ooxml_edit::set_word_text(book,cell,"外",node) == "");
    assert(find(node[..],"\"text\":\"内\\n外\"") > 0);
    assert(ooxml::get_node_json(book,cell,3,node) && find(node[..],inside) >= 0);
    assert(find(node[..],"/tc[3]/p[1]") > find(node[..],inside));
    var bytes: u8[>..] = [];
    var reopened = opc::Book { .. };
    assert(opc::save_book(book,bytes) && opc::open(bytes[..],reopened));
    assert(ooxml::get_node_json(reopened,table,6,node) && find(node[..],inside) >= 0);
    assert(ooxml::get_node_json(reopened,row,1,node) && find(node[..],"内\\n外") >= 0);
    assert(!ooxml::get_node_json(reopened,"/body/tbl[1]/tr[02]",0,node));
    assert(!ooxml::get_node_json(reopened,"/body/tbl[1]/tr[1]/tc[3]",0,node));
}

fn test_word_grid_new_grid_and_rejected_indices_leave_source_untouched() {
    var book = opc::Book { .. };
    body(book,"<d:tbl><d:tr><d:tc><d:p/></d:tc><d:tc><d:p/></d:tc></d:tr></d:tbl><d:tbl><d:tblGrid/></d:tbl>");
    var path: u8[>..] = [];
    var node: u8[>..] = [];
    assert(ooxml_rich::insert_word_row(book,"/body/tbl[1]",-1,path,node) == "" && find(node[..],"/tr[2]/tc[2]") > 0);
    assert(ooxml_rich::insert_word_row(book,"/body/tbl[2]",3,path,node) == "" && find(node[..],"/tr[1]/tc[3]") > 0);
    var grid: xml_dom::Span[>..] = [];
    assert(xml_dom::find_spans_at_depth(opc::read(book,MAIN),"gridCol",5,grid) && grid.len == 5);
    let before = str(opc::read(book,MAIN));
    assert(ooxml_rich::insert_word_row(book,"/body/tbl[1]",0,path,node) == "use.office.word_table_dimensions_invalid");
    assert(ooxml_rich::insert_word_row(book,"/body/tbl[1]",64,path,node) == "use.office.word_table_limit");
    assert(ooxml_rich::insert_word_row(book,"/body/tbl[0]",2,path,node) == "use.office.path_invalid");
    assert(ooxml_rich::insert_word_row(book,"/body/tbl[03]",1,path,node) == "use.office.node_not_found");
    assert(ooxml_rich::insert_word_cell(book,"/body/tbl[1]","wrong",path,node) == "use.office.mutation_path_unsupported");
    assert(ooxml_rich::insert_word_cell(book,"/body/tbl[1]/tr[3]","wrong",path,node) == "use.office.node_not_found");
    assert(ooxml_edit::insert_paragraph(book,"/body/tbl[1]/tr[1]/tc[1]","bad",path,node) == "use.office.mutation_path_unsupported");
    assert(opc::read(book,MAIN) == before[..]);
}

fn test_word_set_uses_get_ordinals_and_preserves_markers_properties_and_other_cells() {
    var book = opc::Book { .. };
    body(book,"""
        <d:p><d:pPr><d:keepNext/></d:pPr><d:bookmarkStart d:id="4"/><d:r><d:commentReference d:id="1"/></d:r><d:r><d:rPr><d:b/></d:rPr><d:t>Old</d:t><d:br/><d:t>X</d:t></d:r><d:bookmarkEnd d:id="4"/></d:p>
        <d:p><d:r><d:drawing/></d:r></d:p><d:tbl><d:tr><d:tc><d:p/></d:tc><d:tc><d:p><d:r><d:t>Keep</d:t></d:r></d:p></d:tc></d:tr></d:tbl>
    """);
    var node: u8[>..] = [];
    assert(ooxml_edit::set_word_text(book,"/body/p[1]/r[1]","A&B",node) == "");
    assert(find(node[..],"\"text\":\"A&B\"") > 0);
    assert(ooxml_edit::set_word_text(book,"/body/p[1]","a\rb",node) == "");
    assert(find(node[..],"\"text\":\"a\\nb\"") > 0);
    assert(ooxml_edit::set_word_text(book,"/body/tbl[1]/tr[1]/tc[1]","First",node) == "");
    assert(ooxml_edit::set_word_text(book,"/body/tbl[1]/tr[1]/tc[1]/p[1]/r[1]","New",node) == "");
    let part = str(opc::read(book,MAIN));
    assert(find(part[..],"<d:keepNext/>") > 0 && find(part[..],"<d:b/>") > 0);
    assert(find(part[..],"<d:commentReference d:id=\"1\"/>") > 0 && find(part[..],"<d:bookmarkEnd d:id=\"4\"/>") > 0);
    assert(find(part[..],"New") > 0 && find(part[..],"Keep") > 0 && find(part[..],"First") < 0);
    assert(ooxml_edit::set_word_text(book,"/body/p[2]","Bad",node) == "use.office.mutation_type_unsupported");
    assert(ooxml_edit::set_word_text(book,"/body/p[1]/r[2]","Bad",node) == "use.office.node_not_found");
    assert(ooxml_edit::set_word_text(book,"/body/p[01]","Bad",node) == "use.office.node_not_found");
    assert(opc::read(book,MAIN) == part[..]);
}

fn test_word_properties_follow_semantic_ordinals_and_reject_deleting_images() {
    var book = opc::Book { .. };
    var bytes: u8[>..] = [];
    assert(markup::create_blank_docx(bytes) && opc::open(bytes[..],book));
    let part = str("<w:document xmlns:w=\"",markup::WORD_NS,"\"><w:body>",
        "<w:p><w:r><w:commentReference w:id=\"2\"/></w:r><w:r><w:t>First</w:t></w:r><w:r><w:t>Last</w:t></w:r></w:p>",
        "<w:p><w:r><w:drawing/></w:r></w:p></w:body></w:document>");
    assert(opc::set_part(book,MAIN,part[..]));
    let patch = docx_format::RunPatch { bold:1,.. };
    assert(docx_format::update_run(book,1,2,patch,true,"Final") == "");
    var node: u8[>..] = [];
    assert(ooxml::get_node_json(book,"/body/p[1]",0,node) && find(node[..],"FirstFinal") > 0);
    let before = str(opc::read(book,MAIN));
    assert(docx_format::update_paragraph(book,2,"center",true,"Bad") == "use.office.mutation_type_unsupported");
    assert(opc::read(book,MAIN) == before[..]);
}

fn test_word_foreign_names_do_not_consume_ordinals() {
    var book = opc::Book { .. };
    body(book,"<x:p/><d:p><d:r><d:t>Word</d:t></d:r></d:p><x:tbl/>");
    var path: u8[>..] = [];
    var node: u8[>..] = [];
    assert(ooxml_edit::add_paragraph(book,"Second",path,node) && path[..] == "/body/p[2]");
    assert(ooxml_edit::set_word_text(book,"/body/p[1]","First",node) == "");
    assert(ooxml_rich::insert_word_table(book,"/",1,1,path,node) == "" && path[..] == "/body/tbl[1]");
    assert(ooxml::get_node_json(book,"/body",1,node) && find(node[..],"\"childCount\":3") > 0);
    var total = 0;
    assert(ooxml::query_json(book,"paragraph",10,node,total) && total == 3);
    assert(ooxml::query_json(book,"body > paragraph",10,node,total) && total == 2);
    assert(find(node[..],"First") < find(node[..],"Second"));
    assert(ooxml::query_json(book,"table",10,node,total) && total == 1);
    assert(find(opc::read(book,MAIN),"<x:p/>") > 0 && find(opc::read(book,MAIN),"<x:tbl/>") > 0);
}

fn test_word_logical_cell_locations_and_vertical_merges() {
    var book = opc::Book { .. };
    body(book,"""
        <d:tbl><d:tblGrid><d:gridCol/><d:gridCol/><d:gridCol/><d:gridCol/></d:tblGrid>
        <d:tr><d:trPr><d:gridBefore d:val="1"/></d:trPr><d:tc><d:tcPr><d:gridSpan d:val="2"/><d:vMerge d:val="restart"/></d:tcPr><d:p/></d:tc><d:tc><d:p/></d:tc></d:tr>
        <d:tr><d:tc><d:p/></d:tc><d:tc><d:tcPr><d:gridSpan d:val="2"/><d:vMerge/></d:tcPr><d:p/></d:tc></d:tr>
        <d:tr><d:tc><d:p/></d:tc><d:tc><d:tcPr><d:gridSpan d:val="2"/><d:vMerge d:val="continue"/></d:tcPr><d:p/></d:tc></d:tr>
        </d:tbl>
    """);
    var node: u8[>..] = [];
    assert(ooxml::get_node_json(book,"/body/tbl[1]/tr[1]/tc[1]",0,node));
    assert(find(node[..],"\"column\":\"2\"") > 0 && find(node[..],"\"rowSpan\":\"3\"") > 0);
    assert(find(node[..],"\"mergeAnchor\":\"true\"") > 0 && find(node[..],"\"columnSpan\":\"2\"") > 0);
    assert(ooxml::get_node_json(book,"/body/tbl[1]/tr[1]/tc[2]",0,node) && find(node[..],"\"column\":\"4\"") > 0);
    assert(ooxml::get_node_json(book,"/body/tbl[1]/tr[3]/tc[2]",0,node));
    assert(find(node[..],"\"row\":\"3\"") > 0 && find(node[..],"\"mergeAnchor\":\"false\"") > 0);
    assert(find(node[..],"\"mergeAnchorPath\":\"/body/tbl[1]/tr[1]/tc[1]\"") > 0);
    var tree: u8[>..] = [];
    assert(ooxml::get_node_json(book,"/body/tbl[1]",2,tree) && find(tree[..],node[..]) > 0);
    assert(ooxml::get_node_json(book,"/body/tbl[1]/tr[3]",1,tree) && find(tree[..],node[..]) > 0);
    var invalid = opc::Book { .. };
    body(invalid,"<d:tbl><d:tr><d:tc><d:tcPr><d:vMerge/></d:tcPr><d:p/></d:tc></d:tr></d:tbl>");
    assert(!ooxml::get_node_json(invalid,"/body/tbl[1]/tr[1]/tc[1]",0,node));
}
