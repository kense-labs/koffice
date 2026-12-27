import std;
import koffice_opc;
import koffice_docx;
import koffice_pptx;

fn test_slide_replace_addresses_table_paragraph_and_preserves_other_parts() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_PRESENTATION,book));
    assert(slide_save::apply(book,true,0,"Same"));
    assert(slide_save::apply(book,true,1,"Same"));
    let first = str(opc::read(book,"ppt/slides/slide1.xml"));
    var path: u8[>..] = [];
    assert(slide_tables::insert(book,"/slide[2]",2,2,path)=="");
    let edit = slide_tables::Edit { kind:slide_tables::SET_TEXT,text:"Same",.. };
    let c = "/slide[2]/table[1]/tr[1]/tc[1]";
    assert(slide_tables::apply(book,c,edit,path)=="");
    assert(slide_tables::apply(book,"/slide[2]/table[1]/tr[1]/tc[2]",edit,path)=="");
    var matches = 0;
    var parts: u8[>..] = [];
    assert(ooxml_edit::replace_slide_text(book,str(c,"/paragraph[1]")[..],"Same","中文 & <",0,matches,parts)=="");
    assert(matches==1 && parts[..]=="\"/ppt/slides/slide2.xml\"");
    assert(opc::read(book,"ppt/slides/slide1.xml")==first[..]);
    var node: u8[>..] = [];
    assert(ooxml::get_node_json(book,c,0,node) && find(node[..],"中文 & <")>0);
    assert(ooxml::get_node_json(book,"/slide[2]/table[1]/tr[1]/tc[2]",0,node) && find(node[..],"Same")>0);
    let before = office_dump::fingerprint(book);
    assert(ooxml_edit::replace_slide_text(book,"/slide[2]/table[1]/col[1]","Same","BAD",0,matches,parts)=="use.office.text_scope_unsupported");
    assert(ooxml_edit::replace_slide_text(book,"/slide[2]/table[1]/tr[3]","Same","BAD",0,matches,parts)=="use.office.node_not_found");
    assert(ooxml_edit::replace_slide_text(book,"/","Same","BAD",4,matches,parts)=="use.office.text_occurrence_missing");
    assert(matches==3 && parts.len==0 && office_dump::fingerprint(book)[..]==before[..]);
}

fn test_slide_replace_runs_preserve_format_extensions_and_boundaries() {
    var book = opc::Book { .. };
    let part = "ppt/slides/slide1.xml";
    let source = str("<p:sld xmlns:p=\"",markup::PPT_NS,"\" xmlns:d=\"",markup::DRAW_NS,"\" xmlns:v=\"urn:ext\"><p:cSld><p:spTree><p:sp><p:txBody>",
                     "<d:p><d:r><d:t>前 A</d:t></d:r><d:r><d:rPr b=\"1\"/><d:t>B</d:t></d:r><d:r><d:t>C ABC</d:t></d:r></d:p>",
                     "<d:p><d:r><d:t>AB</d:t></d:r></d:p><d:p><d:r><d:t>C</d:t></d:r></d:p><v:p><v:t>ABC</v:t></v:p>",
                     "</p:txBody></p:sp></p:spTree></p:cSld></p:sld>");
    assert(opc::set_part(book,part,source[..]));
    var n = 0;
    var parts: u8[>..] = [];
    assert(ooxml_edit::replace_slide_text(book,"/","ABC","<&",1,n,parts)=="" && n==1);
    let changed = opc::read(book,part);
    assert(find(changed,"前 &lt;&amp;</d:t></d:r><d:r><d:rPr b=\"1\"/><d:t></d:t></d:r><d:r><d:t> ABC")>0);
    assert(find(changed,"<v:t>ABC</v:t>")>0);
    assert(ooxml_edit::replace_slide_text(book,"/","ABC","ABC",0,n,parts)=="" && n==1 && parts.len==0);
}

fn test_slide_replace_notes_and_package_order() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_PRESENTATION,book));
    assert(slide_save::apply(book,true,0,"Mark"));
    assert(slide_save::apply(book,true,1,"Mark"));
    assert(slide_notes::set(book,1,"Mark"));
    var n = 0;
    var parts: u8[>..] = [];
    assert(ooxml_edit::replace_slide_text(book,"/slide[2]/notes","Mark","Mark2",0,n,parts)=="" && n==1);
    assert(parts[..]=="\"/ppt/notesSlides/notesSlide1.xml\"");
    assert(ooxml_edit::replace_slide_text(book,"/","Mark","Text",2,n,parts)=="" && n==1);
    assert(parts[..]=="\"/ppt/slides/slide1.xml\"");
    assert(ooxml_edit::replace_slide_text(book,"/","Mark","Text",0,n,parts)=="" && n==2);
    assert(parts[..]=="\"/ppt/notesSlides/notesSlide1.xml\",\"/ppt/slides/slide2.xml\"");
}

fn test_slide_regex_find_does_not_modify_text() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_PRESENTATION,book));
    assert(slide_save::apply(book,true,0,"Q1 Q2 Q3"));
    var changes = office_text::Changes { limit:2,.. };
    var m,err = office_text::prepare(changes,"Q([1-3])","",true);
    assert(err=="");
    let before = office_dump::fingerprint(book);
    var parts: u8[>..] = [];
    assert(ooxml_edit::transform_slides(book,"/slide[1]/shape[1]",m,changes,parts)=="");
    assert(parts.len==0 && changes.found==3 && office_dump::fingerprint(book)[..]==before[..]);
    assert(find(changes.hits[..],"Q1")>0 && find(changes.hits[..],"Q2")>0 && find(changes.hits[..],"Q3")<0);
}
