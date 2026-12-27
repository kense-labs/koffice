import std;
import koffice_docx;
import koffice_opc;
import koffice_pptx;

fn test_slide_cell_format_and_clear_survive_save() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_PRESENTATION,book));
    assert(slide_save::apply(book,true,0,"Title",true));
    var path: u8[>..] = [];
    assert(slide_tables::insert(book,"/slide[1]",1,2,path)=="");
    let paragraph = "/slide[1]/table[1]/tr[1]/tc[2]/paragraph[1]";
    let run = "/slide[1]/table[1]/tr[1]/tc[2]/paragraph[1]/run[1]";
    let empty = docx_format::RunPatch { .. };
    assert(slide_format::format_target(book,paragraph,empty,"justify",0,true,"测试")=="");
    var patch = docx_format::RunPatch { bold:1,italic:1,underline:2,.. };
    assert(docx_format::set_family(patch,"A&B"));
    assert(docx_format::set_language(patch,"fr-CA"));
    assert(docx_format::set_color(patch,"#00aacc"));
    assert(docx_format::set_highlight(patch,"dark-red"));
    assert(docx_format::set_script(patch,"superscript"));
    assert(docx_format::set_case(patch,"small-caps"));
    assert(slide_format::format_target(book,run,patch,"",1125,true,"行 & <")=="");
    var bytes: u8[>..] = [];
    var saved = opc::Book { .. };
    assert(opc::save_book(book,bytes) && opc::open(bytes[..],saved));
    var node: u8[>..] = [];
    assert(ooxml::get_node_json(saved,paragraph,0,node) && find(node[..],"\"alignment\":\"just\"")>0);
    assert(ooxml::get_node_json(saved,run,0,node) && find(node[..],"行 & <")>0);
    assert(find(node[..],"\"bold\":\"1\"")>0 && find(node[..],"\"size\":\"11.25pt\"")>0);
    assert(find(node[..],"\"font\":\"A&B\"")>0 && find(node[..],"\"language\":\"fr-CA\"")>0);
    assert(find(node[..],"\"highlight\":\"dark-red\"")>0 && find(node[..],"\"color\":\"00AACC\"")>0);
    assert(find(node[..],"\"script\":\"superscript\"")>0 && find(node[..],"\"textCase\":\"small-caps\"")>0);
    assert(ooxml::get_node_json(saved,"/slide[1]/table[1]/tr[1]/tc[1]/paragraph[1]",0,node));
    assert(find(node[..],"行 &")<0 && find(node[..],"just")<0);
    var reset = docx_format::RunPatch { bold:0,underline:0,text_case:0,.. };
    assert(docx_format::set_script(reset,"baseline") && docx_format::set_highlight(reset,"none"));
    assert(slide_format::format_target(saved,run,reset,"",0,false,"")=="");
    assert(ooxml::get_node_json(saved,run,0,node) && find(node[..],"行 & <")>0);
    assert(find(node[..],"\"highlight\"")<0 && find(node[..],"\"bold\":\"0\"")>0);
    assert(find(node[..],"\"script\":\"baseline\"")>0 && find(node[..],"\"underline\":\"none\"")>0);
    assert(find(node[..],"\"size\":\"11.25pt\"")>0 && find(node[..],"\"italic\":\"1\"")>0);
}

fn test_slide_shape_combined_edits_are_atomic() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_PRESENTATION,book));
    assert(slide_save::apply(book,true,0,"Title",true));
    let paragraph = "/slide[1]/shape[1]/paragraph[1]";
    let run = "/slide[1]/shape[1]/paragraph[1]/run[1]";
    let empty = docx_format::RunPatch { .. };
    let patch = docx_format::RunPatch { bold:0,.. };
    let strike = docx_format::RunPatch { strike:0,.. };
    var node: u8[>..] = [];
    assert(ooxml::get_node_json(book,run,0,node) && find(node[..],"32pt")>0 && find(node[..],"en-US")>0);
    assert(slide_format::format_target(book,paragraph,empty,"center",0,true,"One")=="");
    assert(slide_format::format_target(book,run,patch,"",1250,true,"Two")=="");
    assert(ooxml::get_node_json(book,paragraph,0,node) && find(node[..],"\"alignment\":\"ctr\"")>0);
    assert(ooxml::get_node_json(book,run,0,node) && find(node[..],"Two")>0 && find(node[..],"12.5pt")>0);
    let before = office_dump::fingerprint(book);
    assert(slide_format::format_target(book,run,strike,"",0,true,"BAD")=="use.office.presentation_strikethrough_unsupported");
    assert(slide_format::format_target(book,run,patch,"",40001,true,"BAD")!="");
    assert(slide_format::format_target(book,paragraph,patch,"",0,true,"BAD")!="");
    assert(slide_format::format_target(book,run,empty,"left",0,true,"BAD")!="");
    assert(slide_format::format_target(book,"/slide[1]/shape[1]/paragraph[2]",empty,"right",0,true,"BAD")!="");
    assert(office_dump::fingerprint(book)[..]==before[..]);
}

fn test_slide_format_preserves_drawing_prefix_effects_and_link() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_PRESENTATION,book));
    assert(slide_save::apply(book,true,0,"Title",true));
    let part = "ppt/slides/slide1.xml";
    let source = str("<p:sld xmlns:p=\"",markup::PPT_NS,"\" xmlns:d=\"",markup::DRAW_NS,"\"><p:cSld><p:spTree><p:sp><p:txBody>",
                     "<d:p><d:pPr lvl=\"2\"/><d:r><d:rPr b=\"1\"><d:solidFill><d:schemeClr val=\"accent2\"><d:alpha val=\"75000\"/></d:schemeClr></d:solidFill>",
                     "<d:latin typeface=\"Old\" pitchFamily=\"34\"/><d:hlinkClick action=\"ppaction://noaction\"/></d:rPr><d:t>One</d:t></d:r>",
                     "<d:r><d:t>Keep</d:t></d:r></d:p><d:p/></p:txBody></p:sp></p:spTree></p:cSld></p:sld>");
    assert(opc::set_part(book,part,source[..]));
    var patch = docx_format::RunPatch { bold:0,.. };
    assert(docx_format::set_color(patch,"#123abc") && docx_format::set_family(patch,"A&B"));
    assert(slide_format::format_target(book,"/slide[1]/shape[1]/paragraph[1]/run[1]",patch,"",0,true," New ")=="");
    let empty = docx_format::RunPatch { .. };
    assert(slide_format::format_target(book,"/slide[1]/shape[1]/paragraph[2]",empty,"left",0,false,"")=="");
    let xml = opc::read(book,part);
    assert(find(xml,"<d:srgbClr val=\"123ABC\"><d:alpha val=\"75000\"/></d:srgbClr>")>0);
    assert(find(xml,"pitchFamily=\"34\"")>0 && find(xml,"typeface=\"A&amp;B\"")>0);
    assert(find(xml,"<d:cs")>0 && find(xml,"<d:cs")<find(xml,"<d:hlinkClick action=\"ppaction://noaction\"/>"));
    assert(find(xml,"<d:t xml:space=\"preserve\"> New </d:t>")>0);
    assert(find(xml,"<d:r><d:t>Keep</d:t></d:r>")>0);
    var node: u8[>..] = [];
    assert(ooxml::get_node_json(book,"/slide[1]/shape[1]/paragraph[2]",0,node) && find(node[..],"\"alignment\":\"l\"")>0);
}

fn test_semantic_title_and_body_are_distinct_from_plain_shapes() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_PRESENTATION,book));
    assert(slide_save::apply(book,true,0," 标题 ",true));
    var path: u8[>..] = [];
    var node: u8[>..] = [];
    assert(slide_shapes::add(book,"/slide[1]","Body",914400,0,false,path,node)=="");
    assert(ooxml_rich::add_pptx_shape(book,1,"Plain",0,0));
    var count = 0;
    assert(ooxml::query_json(book,"placeholder",10,node,count) && count==2);
    assert(find(node[..],"\"placeholderType\":\"title\"")>0 && find(node[..],"\"placeholderType\":\"body\"")>0);
    assert(find(node[..],"\"placeholderIndex\":\"1\"")>0 && find(node[..],"Plain")<0);
    assert(ooxml::get_node_json(book,"/slide[1]/shape[1]",2,node));
    assert(find(node[..]," 标题 ")>0 && find(node[..],"\"name\":\"Title 1\"")>0);
    assert(find(node[..],"\"height\":\"3.1750cm\"")>0 && find(node[..],"\"size\":\"32pt\"")>0);
    assert(ooxml::get_node_json(book,"/slide[1]/shape[3]",0,node) && find(node[..],"\"type\":\"shape\"")>0);
}
