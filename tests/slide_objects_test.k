import std;
import koffice_docx;
import koffice_opc;
import koffice_pptx;

fn drawing_fixture(book: opc::Book&, title: bool = false) {
    var data: u8[>..] = [];
    assert(markup::create_blank_pptx(data) && opc::open(data[..],book));
    assert(slide_save::apply(book,true,0,"First",title));
    let key = "ppt/slides/slide1.xml";
    let src = str(opc::read(book,key));
    let at = find(src[..],"</p:spTree>");
    assert(at > 0);
    let chart = "<p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id=\"3\" name=\"Summary\"/></p:nvGraphicFramePr><a:graphic><a:graphicData><c:chart xmlns:c=\"http://schemas.openxmlformats.org/drawingml/2006/chart\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" r:id=\"rId2\"/></a:graphicData></a:graphic></p:graphicFrame>";
    let line = "<p:cxnSp><p:nvCxnSpPr><p:cNvPr id=\"4\" name=\"Line\"/></p:nvCxnSpPr></p:cxnSp>";
    let group = str("<p:grpSp><p:nvGrpSpPr><p:cNvPr id=\"5\" name=\"Group A\"/></p:nvGrpSpPr>",
        "<p:grpSpPr/><p:cxnSp><p:nvCxnSpPr><p:cNvPr id=\"6\" name=\"Inside\"/></p:nvCxnSpPr></p:cxnSp>",
        slide_save::text_shape(7,false,"Grouped")[..],"</p:grpSp>");
    assert(opc::set_part(book,key,str(src[..at],chart,line,group[..],src[at..])[..]));
}

fn test_drawing_queries_preserve_group_scope_and_counts_with_limits() {
    var book = opc::Book { .. };
    drawing_fixture(book);
    var out: u8[>..] = [];
    var total = 0;
    assert(ooxml::query_json(book,"connector",1,out,total) && total == 2);
    assert(find(out[..],"Line") > 0 && find(out[..],"Inside") < 0);
    assert(ooxml::query_json(book,"group > connector",20,out,total) && total == 1);
    assert(find(out[..],"/slide[1]/group[1]/connector[1]") > 0);
    assert(ooxml::query_json(book,"slide > connector",20,out,total) && total == 1);
    assert(ooxml::query_json(book,"chart[relationshipId=rId2]",20,out,total) && total == 1);
    assert(ooxml::query_json(book,"shape:contains(Grouped)",20,out,total) && total == 1);
    assert(find(out[..],"/slide[1]/group[1]/shape[1]") > 0);
}

fn test_slide_tree_and_swapped_group_reopen_with_their_own_children() {
    var book = opc::Book { .. };
    drawing_fixture(book);
    var node: u8[>..] = [];
    assert(ooxml::get_node_json(book,"/slide[1]",2,node));
    assert(find(node[..],"\"childCount\":4") > 0 && find(node[..],"\"children\":[,") < 0);
    assert(find(node[..],"\"relationshipId\":\"rId2\"") > 0);
    let page = "/slide[1]/group[1]";
    var first: u8[>..] = [];
    var second: u8[>..] = [];
    var changed = false;
    let pos = ooxml_rich::BlockPosition { .. };
    assert(slide_arrange::edit(book,"swap",page,"",pos,"/slide[1]/chart[1]",first,second,changed) == "");
    assert(changed && first[..] == page);
    assert(ooxml::get_node_json(book,page,1,node) && find(node[..],"\"childCount\":2") > 0);
    assert(find(node[..],"Grouped") > 0 && find(node[..],"Inside") > 0);
    assert(ooxml::get_node_json(book,"/slide[1]/group[1]/shape[1]",1,node));
    assert(find(node[..],"/slide[1]/group[1]/shape[1]/paragraph[1]") > 0);
}

fn test_slide_queries_select_root_text_and_grouped_runs_at_their_canonical_paths() {
    var book = opc::Book { .. };
    drawing_fixture(book,true);
    var out: u8[>..] = [];
    var total = 0;
    let target = "/slide[1]/group[1]/shape[1]/paragraph[1]/run[1]";
    assert(ooxml::query_json(book,"presentation > slide > group > shape > p > r",2,out,total));
    assert(total == 1 && find(out[..],target) > 0 && find(out[..],"Grouped") > 0);
    let record = str(out[..]);
    assert(ooxml::get_node_json(book,target,0,out) && out[..] == record[..]);
    assert(ooxml::get_node_json(book,"/slide[1]/group[1]/shape[1]",1,out));
    assert(find(out[..],"paragraph[1]") > 0 && find(out[..],target) < 0);
    assert(ooxml::get_node_json(book,"/slide[1]/placeholder[title]",0,out));
    assert(find(out[..],"/slide[1]/shape[1]") > 0 && find(out[..],"children") < 0);
    assert(ooxml::query_json(book,"presentation, slide, run",1,out,total) && total == 4);
    assert(find(out[..],"presentation") > 0 && find(out[..],"children") < 0);
}
