import std;
import koffice_docx;
import koffice_opc;

fn test_word_table_text_and_format_survive_save() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_WORD,book));
    var path: u8[>..] = [];
    var node: u8[>..] = [];
    assert(ooxml_rich::insert_word_table(book,"/body",1,2,path,node)=="");
    let paragraph = "/body/tbl[1]/tr[1]/tc[2]/p[1]";
    let run = "/body/tbl[1]/tr[1]/tc[2]/p[1]/r[1]";
    let empty = docx_format::RunPatch { .. };
    assert(docx_format::format_target(book,paragraph,empty,"justify",true,"Title")=="");
    var patch = docx_format::RunPatch { bold:1,half_points:25,.. };
    assert(docx_format::set_family(patch,"A&B"));
    assert(docx_format::format_target(book,run,patch,"",true,"测试 & <")=="");
    var bytes: u8[>..] = [];
    var saved = opc::Book { .. };
    assert(opc::save_book(book,bytes) && opc::open(bytes[..],saved));
    assert(ooxml::get_node_json(saved,paragraph,0,node) && find(node[..],"\"alignment\":\"both\"")>0);
    assert(ooxml::get_node_json(saved,run,0,node) && find(node[..],"测试 & <")>0);
    assert(find(node[..],"\"bold\":\"true\"")>0 && find(node[..],"\"size\":\"12.5pt\"")>0);
    assert(find(node[..],"\"font\":\"A&B\"")>0);
    assert(ooxml::get_node_json(saved,"/body/tbl[1]/tr[1]/tc[1]/p[1]",0,node));
    assert(find(node[..],"测试")<0 && find(node[..],"alignment")<0);
    let before = office_dump::fingerprint(saved);
    assert(docx_format::format_target(saved,paragraph,patch,"",true,"BAD")!="");
    assert(docx_format::format_target(saved,run,empty,"right",true,"BAD")!="");
    assert(docx_format::format_target(saved,"/body/tbl[1]/tr[1]/tc[3]/p[1]",empty,"center",true,"BAD")!="");
    assert(office_dump::fingerprint(saved)[..]==before[..]);
}
