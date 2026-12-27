import std;
import koffice_docx;
import koffice_opc;
import koffice_pptx;

fn test_shape_external_internal_and_delete() {
    var data: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_pptx(data) && opc::open(data[..],book));
    assert(slide_save::apply(book,true,0,"Start") && slide_save::apply(book,true,0,"End"));
    let shape = "/slide[1]/shape[1]";
    let jump = "/slide[1]/shape[1]/hyperlink";
    var link = ooxml::Hyperlink { has_tooltip:true, .. };
    link.target.append("https://example.org/docs?sec=1&para=2");
    link.tooltip.append("说明 & 开始");
    var path: u8[>..] = [];
    var node: u8[>..] = [];
    assert(slide_links::write(book,shape,link,false,path) == "");
    assert(path[..] == jump);
    assert(ooxml::get_node_json(book,jump,0,node));
    assert(find(node[..],"https://example.org/docs?sec=1&para=2") > 0);
    assert(find(node[..],"说明 & 开始") > 0);
    var dest = ooxml::Hyperlink { external:false, .. };
    dest.target.append("slide[2]");
    path.clear();
    assert(slide_links::write(book,jump,dest,false,path) == "");
    assert(ooxml::get_node_json(book,jump,0,node));
    assert(find(node[..],"ppaction://hlinksldjump") > 0 && find(node[..],"/slide[2]") > 0);
    let rels = "ppt/slides/_rels/slide1.xml.rels";
    assert(find(opc::read(book,rels),"example.org") < 0);
    var total = 0;
    node.clear();
    assert(ooxml::query_json(book,"hyperlink[targetKind=internal]",10,node,total) && total == 1);
    assert(ooxml::query_json(book,"slide > shape > hyperlink[action]",10,node,total) && total == 1);
    assert(ooxml::query_json(book,"hyperlink[1]",10,node,total) && total == 0);
    path.clear();
    assert(slide_links::write(book,jump,dest,true,path) == "");
    assert(!ooxml::get_node_json(book,jump,0,node));
    assert(ooxml::get_node_json(book,shape,1,node) && find(node[..],"Start") > 0);
    assert(find(opc::read(book,rels),"slide2.xml") < 0);
}

fn test_invalid_slide_target_keeps_archive() {
    var data: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_pptx(data) && opc::open(data[..],book));
    assert(slide_save::apply(book,true,0,"Title"));
    var link = ooxml::Hyperlink { external:false, .. };
    link.target.append("slide[2]");
    var path: u8[>..] = [];
    let n = book.buffer.len;
    assert(slide_links::write(book,"/slide[1]/shape[1]",link,false,path) == "use.office.hyperlink_location_invalid");
    link.has_display = true;
    link.display.append("New title");
    assert(slide_links::write(book,"/slide[1]/shape[1]",link,false,path) == "use.office.hyperlink_display_unsupported");
    assert(book.buffer.len == n && path.len == 0);
}
