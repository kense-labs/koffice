import std;
import koffice_docx;
import koffice_opc;

fn test_word_root_lists_comments_before_other_stories_and_respects_depth() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_WORD,book));
    var node: u8[>..] = [];
    var path: u8[>..] = [];
    assert(ooxml_edit::insert_paragraph(book,"/body","Intro",path,node)=="");
    var header = ooxml::CreatedPart { .. };
    var footer = ooxml::CreatedPart { .. };
    assert(ooxml::add_part(book,"/","header","Head",header)=="");
    assert(ooxml::add_part(book,"/","footer","Foot",footer)=="");
    var note = ooxml::CommentEdit { .. };
    note.author.append("Review");
    note.text.append("Please CHECK");
    path.clear();
    assert(ooxml::edit_comment(book,"add","/body/p[1]",note,path)=="");
    assert(ooxml::get_node_json(book,"/",0,node));
    assert(find(node[..],"\"childCount\":4")>0 && find(node[..],"children")<0);
    assert(ooxml::get_node_json(book,"/",1,node));
    let comment = find(node[..],"\"path\":\"/comments/comment[1]\"");
    assert(comment>0 && find(node[..],"\"path\":\"/body\"")<comment);
    assert(comment<find(node[..],"/header[1]") && find(node[..],"/header[1]")<find(node[..],"/footer[1]"));
    assert(find(node[..],"\"anchoredTo\":\"/body/p[1]\"")>0);
    var total = 0;
    assert(ooxml::query_json(book,"comment[author=Review]:contains(check)",5,node,total) && total==1);
    assert(ooxml::query_json(book,"document > comment:contains(none)",5,node,total) && total==0);
    assert(ooxml::query_json(book,"header:contains(HEAD)",5,node,total) && total==1);
    assert(ooxml::query_json(book,"footer > p > run",5,node,total) && total==1);
    assert(find(node[..],"/footer[1]/p[1]/r[1]")>0);
    assert(ooxml::query_json(book,"p",1,node,total) && total==3);
    assert(find(node[..],"Intro")>0 && find(node[..],"Head")<0 && find(node[..],"Foot")<0);
    assert(ooxml::query_json(book,"p,run,p",2,node,total) && total==6);
    assert(find(node[..],"/body/p[1]/r[1]")>0 && find(node[..],"/header")<0);
    assert(ooxml::query_json(book,"p,",1,node,total) && total==3);
    assert(ooxml::query_json(book,"body >",5,node,total) && total==1);
    assert(ooxml::query_json(book,"body,comment:has(author),header,footer",5,node,total) && total==4);
    assert(find(node[..],"/comments/comment[1]")<find(node[..],"/header[1]"));
    assert(ooxml::query_json(book,"document > body:contains(Intro) > p > run",4,node,total) && total==1);
    assert(!ooxml::query_json(book,"body > > p",4,node,total));
}

fn test_word_query_nested_header_table_preserves_grid_and_order() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_WORD,book));
    var header = ooxml::CreatedPart { .. };
    assert(ooxml::add_part(book,"/","header","",header)=="");
    let body = str("<d:hdr xmlns:d=\"",markup::WORD_NS,"\" xmlns:v=\"urn:hidden\">",
        "<v:p/><d:tbl><d:tr><d:tc><d:p><d:r><d:t>First</d:t></d:r></d:p>",
        "<d:tbl><d:tr><d:tc><d:p><d:r><d:t>Nested</d:t></d:r></d:p></d:tc></d:tr></d:tbl><d:p/></d:tc>",
        "<v:tc/><d:tc><d:tcPr><d:gridSpan d:val=\"2\"/></d:tcPr><d:p><d:r><d:t>Right</d:t></d:r></d:p></d:tc></d:tr></d:tbl></d:hdr>");
    assert(opc::set_part(book,header.part[..],body[..]));
    var out: u8[>..] = [];
    var direct: u8[>..] = [];
    var total = 0;
    var human: u8[>..] = [];
    assert(ooxml::annotated_report(book,100,out,human)=="");
    assert(find(out[..],"First\\nNested\\n\\tRight")>0);
    let right = "/header[1]/tbl[1]/tr[1]/tc[2]";
    assert(ooxml::get_node_json(book,right,0,direct) && find(direct[..],"\"columnSpan\":\"2\"")>0);
    assert(ooxml::query_json(book,"header > table > row > cell[column=2]",5,out,total) && total==1);
    assert(out[..]==direct[..]);
    assert(ooxml::query_json(book,"header > table > row > cell[column=2 and columnSpan=2] > p > r",5,out,total));
    assert(total==1 && find(out[..],"Right")>0);
    assert(ooxml::query_json(book,"header:contains(First) > tbl > tr > tc[last()]",5,out,total));
    assert(total==1 && out[..]==direct[..]);
    assert(ooxml::query_json(book,"header > tbl > tr > tc",5,out,total) && total==2);
    assert(ooxml::query_json(book,"tc",2,out,total) && total==3);
    assert(find(out[..],"/tc[1]/tbl[1]/tr[1]/tc[1]")>0 && find(out[..],right)<0);
    assert(ooxml::query_json(book,"/header[1]/p",8,out,total) && total==4);
    assert(find(out[..],"First")<find(out[..],"Nested") && find(out[..],"Nested")<find(out[..],"Right"));
    assert(ooxml::query_json(book,"p[2]",4,out,total) && total==1);
    assert(ooxml::get_node_json(book,"/header[1]/tbl[1]/tr[1]/tc[1]/tbl[1]/tr[1]",1,out));
    assert(find(out[..],"Nested")>0 && find(out[..],"Right")<0);
}
