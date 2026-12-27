import std;
import json;
import koffice_cli;
import koffice_docx;
import koffice_opc;

fn apply_input(book: opc::Book&, source: const u8[:], receipt: office_batch::Result&, mcp: bool = false) -> const u8[:] {
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let ops,issue = json::parse(source,nodes,decoded);
    assert(issue.len == 0);
    return office_batch::apply(book,ops,source.len,receipt,mcp);
}

fn test_batch_rolls_back_both_schema_and_editor_failures() {
    var book = opc::Book { .. };
    var result = office_batch::Result { .. };
    assert(office_dump::blank(opc::KIND_WORD,book));
    let original = office_dump::fingerprint(book);
    let head = """[{"operation":"add-paragraph","parent":"/body","text":"rollback 🗂"},""";
    let bad = str(head,"""{"operation":"remove","path":"/body/p[10]"}]""");
    assert(apply_input(book,bad[..],result) == "use.office.node_not_found");
    assert(result.applied == 0 && result.json.len == 0 && find(result.details[..],"\"index\":1") >= 0);
    assert(office_dump::fingerprint(book)[..] == original[..]);
    let extra = str(head,"""{"operation":"set-text","path":"/body/p[1]","text":"ok","value":"must not be ignored"}]""");
    assert(apply_input(book,extra[..],result) == office_dump::INVALID);
    assert(office_dump::fingerprint(book)[..] == original[..]);
    let duplicate = str(head,"""{"operation":"set-text","path":"/body/p[1]","text":"one","text":"two"}]""");
    assert(apply_input(book,duplicate[..],result) == office_dump::INVALID);
    assert(office_dump::fingerprint(book)[..] == original[..]);
    let preflight = """[{"operation":"remove","path":"/body/p[9]"},{"operation":"add-slide","title":false}]""";
    assert(apply_input(book,preflight,result) == office_dump::INVALID);
    assert(find(result.details[..],"\"index\":1") > 0 && result.applied == 0);
    assert(apply_input(book,"[]",result) == office_dump::INVALID);
    assert(office_dump::fingerprint(book)[..] == original[..]);
}

fn test_batch_receipts_and_readback_share_one_staged_package() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_WORD,book));
    var result = office_batch::Result { .. };
    let ops = """
    [
      {"operation":"add-paragraph","parent":"/body","text":"first {{name}}"},
      {"operation":"replace-placeholder","key":"name","replace":"雾","expectedMatches":1},
      {"operation":"replace-text","path":"/body","replacement":{"mode":"literal","find":"first","replace":"晨"}},
      {"operation":"copy","path":"/body/p[1]"},
      {"operation":"set-text","path":"/body/p[2]","text":"last"},
      {"operation":"swap","path":"/body/p[1]","with":"/body/p[2]"},
      {"operation":"add-part","parent":"/","type":"footer"}
    ]
    """;
    assert(apply_input(book,ops,result).len == 0 && result.applied == 7);
    assert(result.details.len == 0);
    assert(find(result.json[..],"""["/body/p[1]","/word/document.xml","/body","/body/p[2]","/body/p[2]","/body/p[2]","/footer[1]"]""") >= 0);
    assert(find(result.json[..],""""swaps":[{"first":"/body/p[2]","second":"/body/p[1]"}]""") > 0);
    assert(find(result.json[..],"\"textReplacements\":[{") > 0);
    assert(find(result.json[..],"\"createdParts\":[{") > 0);
    var bytes: u8[>..] = [];
    var reopened = opc::Book { .. };
    assert(opc::save_book(book,bytes) && opc::open(bytes[..],reopened));
    var node: u8[>..] = [];
    assert(ooxml::get_node_json(reopened,"/body/p[1]",0,node) && find(node[..],"last") > 0);
    assert(ooxml::get_node_json(reopened,"/body/p[2]",0,node) && find(node[..],"晨 雾") > 0);
    assert(opc::index(reopened,"word/footer1.xml") >= 0);
}

fn test_batch_mcp_and_cli_text_are_equivalent_and_do_not_leak_aliases() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_WORD,book));
    var result = office_batch::Result { .. };
    let input = """[{"operation":"add-paragraph","parent":"/body","text":"{{test}}"},{"operation":"replace-placeholder","key":"test","with":"Done"}]""";
    assert(apply_input(book,input,result) == office_dump::INVALID);
    assert(apply_input(book,input,result,true).len == 0);
    assert(result.applied == 2 && result.details.len == 0);
    var node: u8[>..] = [];
    assert(ooxml::get_node_json(book,"/body/p[1]",0,node) && find(node[..],"Done") > 0);
    assert(!ooxml::get_node_json(book,"/body/p[2]",0,node));
}

fn test_raw_edit_preserves_expanded_root_and_protected_parts() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_WORD,book));
    let original = office_dump::fingerprint(book);
    let part = "word/document.xml";
    var path: u8[>..] = [];
    let xml = """<d:document xmlns:d="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><d:body><d:p/></d:body></d:document>""";
    assert(ooxml_edit::replace_xml_part(book,"[Content_Types].xml","<Types/>",path) == "use.office.raw_part_protected");
    assert(ooxml_edit::replace_xml_part(book,"/_rels/.rels","<Relationships/>",path) == "use.office.raw_part_protected");
    assert(ooxml_edit::replace_xml_part(book,part,"<bad/>",path) == "use.office.raw_root_mismatch");
    assert(ooxml_edit::replace_xml_part(book,part,"<document xmlns=\"urn:other\"/>",path) == "use.office.raw_root_mismatch");
    let bad = """<document><p xmlns:x="urn:a" x:a="1"/><q x:b="2"/></document>""";
    assert(ooxml_edit::replace_xml_part(book,part,bad,path) == ooxml_edit::RAW_NAMESPACE);
    let encoding = str("<?xml version=\"1.0\" encoding=\"windows-1252\"?>",xml);
    assert(ooxml_edit::replace_xml_part(book,part,encoding[..],path) == "use.office.raw_encoding_unsupported");
    assert(path.len == 0 && office_dump::fingerprint(book)[..] == original[..]);
    assert(ooxml_edit::replace_xml_part(book,"/word/document.xml",xml,path).len == 0);
    assert(path[..] == "/word/document.xml" && opc::read(book,part) == xml);
}

fn test_native_word_first_paragraph_is_an_append_on_both_readers() {
    var book = opc::Book { .. };
    var receipt = office_batch::Result { .. };
    assert(native_template::blank(opc::KIND_WORD,book));
    let request = """[{"operation":"add-paragraph","parent":"/body","text":"甲方 & 乙方"}]""";
    assert(apply_input(book,request,receipt) == "");
    var plan = office_dump::Plan { .. };
    assert(office_dump::collect(book,plan) == "");
    assert(plan.mutations[..] == request);
}

fn test_dump_dates_share_one_style_and_follow_merges() {
    let request = """[{"operation":"set-cell-value","path":"/Sheet1/A1","value":{"type":"number","value":"45210"}},{"operation":"set-cell-value","path":"/Sheet1/B1","value":{"type":"number","value":"45211"}},{"operation":"merge-cells","path":"/Sheet1/A2:B2"},{"operation":"set-cell-format","path":"/Sheet1/A1","format":{"numberFormat":"yyyy-mm-dd"}},{"operation":"set-cell-format","path":"/Sheet1/B1","format":{"numberFormat":"yyyy-mm-dd"}}]""";
    for i in 2 {
        var book = opc::Book { .. };
        var receipt = office_batch::Result { .. };
        if i == 0 { assert(native_template::blank(opc::KIND_SPREADSHEET,book)); }
        else { assert(office_dump::blank(opc::KIND_SPREADSHEET,book)); }
        assert(apply_input(book,request,receipt) == "");
        assert(find(opc::read(book,"xl/styles.xml"),"<cellXfs count=\"2\">") >= 0);
        var plan = office_dump::Plan { .. };
        assert(office_dump::collect(book,plan) == "" && plan.mutations[..] == request);
        let unsupported = """[{"operation":"set-cell-format","path":"/Sheet1/B1","format":{"wrapText":true}}]""";
        assert(apply_input(book,unsupported,receipt) == "");
        var rejected = office_dump::Plan { .. };
        assert(office_dump::collect(book,rejected) == office_dump::UNSUPPORTED);
    }
}
