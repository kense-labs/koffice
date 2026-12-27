import std;
import koffice_docx;
import koffice_opc;
import koffice_pptx;
import koffice_xml;

fn test_shape_ordinal_is_independent_of_shared_drawing_ids() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_PRESENTATION,book));
    assert(slide_save::apply(book,true,0,"Existing"));
    var path: u8[>..] = [];
    var node: u8[>..] = [];
    assert(slide_tables::insert(book,"/slide[1]",1,1,path) == "");
    path.clear();
    assert(slide_shapes::add(book,"/slide[1]","正文",914400,0,false,path,node) == "");
    assert(path[..] == "/slide[1]/shape[2]");
    assert(find(node[..],"\"id\":\"4\"") > 0 && find(node[..],"\"placeholderIndex\":\"1\"") > 0);
    assert(ooxml_rich::add_pptx_shape(book,1,"Free shape",360000,-720000));
    assert(ooxml::get_node_json(book,"/slide[1]/shape[3]",2,node));
    assert(find(node[..],"\"type\":\"shape\"") > 0 && find(node[..],"\"id\":\"5\"") > 0);
    assert(find(node[..],"\"y\":\"-2.0000cm\"") > 0 && find(node[..],"\"width\":\"7.6200cm\"") > 0);
    var count = 0;
    assert(ooxml::query_json(book,"shape",1,node,count) && count == 3);
    assert(find(node[..],"Existing") > 0 && find(node[..],"Free shape") < 0);
    assert(ooxml::query_json(book,"placeholder",10,node,count) && count == 1);
    assert(find(node[..],"正文") > 0);
    let before = office_dump::fingerprint(book);
    assert(!ooxml_rich::add_pptx_shape(book,1,"Bad",100000001,0));
    assert(slide_shapes::add(book,"/slide[2]","Bad",0,0,true,path,node) == "use.office.node_not_found");
    assert(slide_shapes::set_text(book,"/slide[1]/shape[3]/paragraph[1]/run[2]","Bad",node) == "use.office.node_not_found");
    assert(office_dump::fingerprint(book)[..] == before[..]);
}

fn test_shape_replacement_preserves_runs_prefixes_and_extensions() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_PRESENTATION,book));
    assert(slide_save::apply(book,true,0,""));
    let key = "ppt/slides/slide1.xml";
    let source = str("<s:sld xmlns:s=\"",markup::PPT_NS,"\" xmlns:d=\"",markup::DRAW_NS,"\"><s:cSld><s:spTree>",
        "<s:sp><s:nvSpPr><s:cNvPr id=\"41\" name=\"Test\"/></s:nvSpPr><s:txBody>",
        "<d:p><d:r><d:rPr b=\"1\"/><d:t/></d:r><d:r><d:rPr i=\"1\"/><d:t>Old</d:t></d:r></d:p>",
        "<d:p><d:endParaRPr/></d:p></s:txBody></s:sp><s:extLst/></s:spTree></s:cSld></s:sld>");
    assert(opc::set_part(book,key,source[..]));
    var path: u8[>..] = [];
    var node: u8[>..] = [];
    assert(slide_shapes::set_text(book,"/slide[1]/shape[1]"," <new>& ",node) == "");
    assert(find(opc::read(book,key),"<d:rPr b=\"1\"/><d:t xml:space=\"preserve\"> &lt;new&gt;&amp; </d:t>") > 0);
    assert(find(opc::read(book,key),"<d:rPr i=\"1\"/><d:t></d:t>") > 0);
    assert(slide_shapes::set_text(book,"/slide[1]/shape[1]/paragraph[2]","空段",node) == "");
    assert(find(opc::read(book,key),"<d:t>空段</d:t></d:r><d:endParaRPr/>") > 0);
    assert(slide_shapes::add(book,"/slide[1]","After",0,0,true,path,node) == "");
    assert(find(node[..],"\"id\":\"42\"") > 0);
    assert(find(opc::read(book,key),"</p:sp><s:extLst/></s:spTree>") > 0);
}
