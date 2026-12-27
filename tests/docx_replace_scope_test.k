import std;
import koffice_docx;
import koffice_opc;
import koffice_xml;

const DOC: const u8[:] = "word/document.xml";

fn edit_run(book: opc::Book&, path: const u8[:], replacement: const u8[:], expected: const u8[:]) {
    var changes = office_text::Changes { .. };
    var matcher,error = office_text::prepare(changes,"Token",replacement,false);
    var parts: u8[>..] = [];
    assert(error == "" && ooxml_edit::transform_word(book,path,matcher,changes,parts,true) == "");
    assert(changes.found == 1 && parts[..] == "\"/word/document.xml\"");
    assert(opc::read(book,DOC) == expected);
}

fn test_scoped_word_runs_keep_paragraph_numbering_through_wrappers() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(bytes) && opc::open(bytes[..],book));
    let start = str("<w:document xmlns:w=\"",markup::WORD_NS,"\"><w:body><w:p>",
        "<w:r><w:rPr/><w:commentReference w:id=\"0\"/></w:r>",
        "<w:ins w:id=\"5\" w:author=\"A\"><w:r><w:t>");
    let first = "</w:t></w:r></w:ins><w:sdt><w:sdtContent><w:r><w:t>";
    let second = "</w:t></w:r></w:sdtContent></w:sdt><w:fldSimple w:instr=\"AUTHOR\"><w:r><w:t>";
    let third = "</w:t></w:r></w:fldSimple><w:hyperlink w:anchor=\"mark\"><w:r><w:t>";
    let end = "</w:t></w:r></w:hyperlink><w:r><w:t>Token</w:t></w:r></w:p></w:body></w:document>";
    let source = str(start[..],"Token",first,"Token",second,"Token",third,"Token",end);
    assert(opc::set_part(book,DOC,source[..]));
    edit_run(book,"/body/p[1]/r[1]","改",str(start[..],"改",first,"Token",second,"Token",third,"Token",end)[..]);
    edit_run(book,"/body/p[1]/run[2]","B",str(start[..],"改",first,"B",second,"Token",third,"Token",end)[..]);
    edit_run(book,"/body/p[1]/r[3]","C",str(start[..],"改",first,"B",second,"C",third,"Token",end)[..]);
    edit_run(book,"/body/p[1]/hyperlink[1]/r[4]","D",str(start[..],"改",first,"B",second,"C",third,"D",end)[..]);
    var span = xml_dom::Span { .. };
    assert(ooxml_edit::word_text_scope(opc::read(book,DOC),"/body","p[1]/hyperlink[1]/r[5]",span) ==
           "use.office.node_not_found");
}

fn test_word_search_resolves_scoped_aliases_and_ignores_foreign_text() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(bytes) && opc::open(bytes[..],book));
    let start = str("<w:document xmlns:w=\"",markup::WORD_NS,"\"><w:body><d:p xmlns:d=\"",markup::WORD_NS,"\">",
        "<w:r><w:t xmlns:w=\"urn:metadata\">Token</w:t><d:t>");
    let end = "</d:t></w:r></d:p><w:p><w:r><w:t>Token</w:t></w:r></w:p></w:body></w:document>";
    let source = str(start[..],"Token",end);
    assert(opc::set_part(book,DOC,source[..]));
    edit_run(book,"/body/p[1]","New",str(start[..],"New",end)[..]);
    assert(docx_search::replace_all(book,"Token","Done") == 1);
    assert(find(opc::read(book,DOC),"xmlns:w=\"urn:metadata\">Token</w:t><d:t>New</d:t>") > 0);
    assert(find(opc::read(book,DOC),"<w:t>Done</w:t>") > 0);
}

fn test_strict_word_aliases_work_in_adjacent_runs() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(bytes) && opc::open(bytes[..],book));
    let start = str("<document xmlns=\"",ooxml::PART_WORD_STRICT,"\"><body><p><r><t>");
    let rest = str("</t></r><r><z:t xmlns:z=\"",ooxml::PART_WORD_STRICT,"\">");
    let end = "</z:t></r></p></body></document>";
    let source = str(start[..],"To",rest[..],"ken",end);
    assert(opc::set_part(book,DOC,source[..]));
    edit_run(book,"/body/p[1]","OK",str(start[..],"OK",rest[..],end)[..]);
}

fn test_get_find_and_query_agree_on_revisions_fields_and_namespace_aliases() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(bytes) && opc::open(bytes[..],book));
    let source = str("<w:document xmlns:w=\"",markup::WORD_NS,"\" xmlns:m=\"http://schemas.openxmlformats.org/officeDocument/2006/math\">",
        "<w:body xmlns:alias=\"",markup::WORD_NS,"\"><w:p><w:ins w:id=\"2\" w:author=\"A\"><alias:r><alias:t>First</alias:t></alias:r></w:ins>",
        "<w:r><w:t xmlns:w=\"urn:metadata\">Ignore</w:t></w:r><w:r><w:commentReference w:id=\"9\"/></w:r>",
        "<w:sdt><w:sdtContent><w:r><w:t>Second</w:t></w:r></w:sdtContent></w:sdt>",
        "<m:oMath><m:r><m:t>Formula</m:t></m:r></m:oMath><w:fldSimple w:instr=\"AUTHOR\"><w:r><w:t>Third</w:t></w:r></w:fldSimple>",
        "<w:hyperlink w:anchor=\"a\"><w:r><w:t>Link</w:t></w:r></w:hyperlink><w:r><w:t>Last</w:t></w:r></w:p></w:body></w:document>");
    assert(opc::set_part(book,DOC,source[..]));
    var paragraph: u8[>..] = [];
    assert(ooxml::get_node_json(book,"/body/p[1]",2,paragraph));
    assert(find(paragraph[..],"\"text\":\"FirstSecondThirdLinkLast\"") > 0 && find(paragraph[..],"\"childCount\":6") > 0);
    var query: u8[>..] = [];
    var count = 0;
    assert(ooxml::query_json(book,"run",10,query,count) && count == 6);
    var node: u8[>..] = [];
    let values: const u8[:][6] = ["First","","Second","Third","Link","Last"];
    for value,i in values {
        let path = str("/body/p[1]",if i == 4 { "/hyperlink[1]" } else { "" },"/r[",i+1,"]");
        assert(ooxml::get_node_json(book,path[..],0,node));
        assert(find(node[..],str("\"text\":\"",value,"\"")[..]) > 0);
        assert(find(query[..],node[..]) >= 0 && find(paragraph[..],node[..]) >= 0);
        var changes = office_text::Changes { limit:2,.. };
        var m,err = office_text::prepare(changes,if value.len == 0 { "Ignore" } else { value },"",false);
        var parts: u8[>..] = [];
        assert(err == "" && ooxml_edit::transform_word(book,path[..],m,changes,parts,true) == "");
        assert(changes.found == (if value.len == 0 { 0 } else { 1 }));
    }
}

fn test_table_run_namespaces_are_inherited_and_do_not_leak_between_cells() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(bytes) && opc::open(bytes[..],book));
    let start = str("<w:document xmlns:w=\"",markup::WORD_NS,"\"><w:body><w:tbl xmlns:u=\"urn:metadata\"><w:tr>",
        "<w:tc xmlns:u=\"",markup::WORD_NS,"\"><w:p><u:r><u:t>");
    let end = str("</u:t></u:r><w:r><w:t>Last</w:t></w:r></w:p></w:tc>",
        "<w:tc><w:p><w:r><u:t>Hidden</u:t><w:t>Other</w:t></w:r></w:p></w:tc></w:tr></w:tbl></w:body></w:document>");
    let source = str(start[..],"Token",end[..]);
    assert(opc::set_part(book,DOC,source[..]));
    let path = "/body/tbl[1]/tr[1]/tc[1]/p[1]/r[1]";
    var node: u8[>..] = [];
    assert(ooxml::get_node_json(book,path,0,node) && find(node[..],"Token") > 0);
    edit_run(book,path,"First",str(start[..],"First",end[..])[..]);
    assert(ooxml::get_node_json(book,path,0,node) && find(node[..],"First") > 0);
    var count = 0;
    var query: u8[>..] = [];
    assert(ooxml::query_json(book,"run",10,query,count) && count == 3);
    assert(find(query[..],node[..]) >= 0 && find(query[..],"Hidden") < 0);
    assert(ooxml::get_node_json(book,"/body/tbl[1]",4,query) && find(query[..],node[..]) > 0);
    assert(find(query[..],"Hidden") < 0);
    assert(ooxml::get_node_json(book,"/body",0,query) && find(query[..],"Hidden") < 0);
}
