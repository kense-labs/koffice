import std;
import json;
import koffice_cli;
import koffice_docx;
import koffice_opc;
import koffice_xml;

const PART: const u8[:] = "word/document.xml";
const RUNS: const u8[:] = """<d:r><d:rPr><d:i/></d:rPr><d:t>ABC</d:t></d:r><d:r><d:rPr><d:b/></d:rPr><d:t>DEF</d:t></d:r><d:r><d:t>GHI</d:t></d:r>""";

fn paragraph(book: opc::Book&, inside: const u8[:]) {
    assert(office_dump::blank(opc::KIND_WORD,book));
    let src = str("<d:document xmlns:d=\"",markup::WORD_NS,"\" xmlns:x=\"urn:vendor\"><d:body>",
                  "<d:p><d:pPr><d:keepNext/></d:pPr>",inside,"</d:p><d:sectPr/></d:body></d:document>");
    assert(opc::set_part(book,PART,src[..]));
}

fn test_replacement_discards_stale_run_paths_after_reopen() {
    var book = opc::Book { .. };
    paragraph(book,RUNS);
    var node: u8[>..] = [];
    assert(ooxml_edit::set_word_text(book,"/body/p[1]","PQR",node) == "");
    var bytes: u8[>..] = [];
    var next = opc::Book { .. };
    assert(opc::save_book(book,bytes) && opc::open(bytes[..],next));
    let saved = str(opc::read(next,PART));
    assert(find(saved[..],"<d:pPr><d:keepNext/></d:pPr><d:r><d:t") > 0);
    assert(find(saved[..],"PQR</d:t></d:r></d:p>") > 0 && find(saved[..],"<d:rPr>") < 0);
    assert(ooxml::get_node_json(next,"/body/p[1]",2,node) && find(node[..],"\"childCount\":1") > 0);
    assert(!ooxml::get_node_json(next,"/body/p[1]/r[2]",0,node));
    assert(ooxml_edit::set_word_text(next,"/body/p[1]/r[2]","wrong",node) == "use.office.node_not_found");
    assert(opc::read(next,PART) == saved[..]);
}

fn test_batch_does_not_commit_when_second_edit_addresses_discarded_run() {
    var book = opc::Book { .. };
    paragraph(book,RUNS);
    let before = office_dump::fingerprint(book);
    let source = """[{"operation":"set-text","path":"/body/p[1]","text":"PQR"},{"operation":"set-text","path":"/body/p[1]/r[2]","text":"wrong"}]""";
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let ops,issue = json::parse(source,nodes,decoded);
    assert(issue.len == 0);
    var receipt = office_batch::Result { .. };
    assert(office_batch::apply(book,ops,source.len,receipt,true) == "use.office.node_not_found");
    assert(receipt.applied == 0 && find(receipt.details[..],"\"index\":1") >= 0);
    assert(office_dump::fingerprint(book)[..] == before[..]);
}

fn test_marked_paragraph_preserves_ranges_and_reference_only_runs() {
    var book = opc::Book { .. };
    let inside = str("<d:bookmarkStart d:id=\"1\"/>",RUNS,"<d:bookmarkEnd d:id=\"1\"/><d:r><d:commentReference d:id=\"2\"/></d:r>");
    paragraph(book,inside[..]);
    var node: u8[>..] = [];
    assert(ooxml_edit::set_word_text(book,"/body/p[1]","new",node) == "");
    let saved = opc::read(book,PART);
    assert(find(saved,"<d:bookmarkStart d:id=\"1\"/><d:r><d:rPr><d:i/></d:rPr>") > 0);
    assert(find(saved,"new</d:t></d:r><d:bookmarkEnd d:id=\"1\"/><d:r><d:commentReference d:id=\"2\"/>") > 0);
    assert(!ooxml::get_node_json(book,"/body/p[1]/r[2]",0,node));
}

fn refuse_loss(object: const u8[:]) {
    var book = opc::Book { .. };
    let inside = str(RUNS,object);
    paragraph(book,inside[..]);
    let before = str(opc::read(book,PART));
    var node: u8[>..] = [];
    assert(ooxml_edit::set_word_text(book,"/body/p[1]","wrong",node) == "use.office.mutation_type_unsupported");
    assert(opc::read(book,PART) == before[..]);
}

fn test_discarding_runs_refuses_rich_and_unknown_content() {
    refuse_loss("<d:r><d:drawing/></d:r>");
    refuse_loss("<d:r><d:fldChar d:fldCharType=\"begin\"/></d:r>");
    refuse_loss("<d:hyperlink d:anchor=\"here\"><d:r><d:t>Go</d:t></d:r></d:hyperlink>");
    refuse_loss("<d:r><x:t>metadata</x:t></d:r>");
    refuse_loss("<d:r><d:rPr><d:rPrChange/></d:rPr><d:t>revision</d:t></d:r>");
}

fn test_paragraph_style_uses_direct_word_children_and_preserves_style_id_after_set() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_WORD,book));
    let src = str("<d:document xmlns:d=\"",markup::WORD_NS,"\" xmlns:x=\"urn:vendor\"><d:body>",
        "<d:p><d:pPr><x:pStyle x:val=\"wrong\"/><d:pStyle d:val=\"Team &amp; News\"/><d:jc d:val=\"center\"/>",
        "<d:pPrChange><d:pPr><d:pStyle d:val=\"old\"/></d:pPr></d:pPrChange></d:pPr>",RUNS,"</d:p>",
        "<d:p><x:pPr><d:pStyle d:val=\"none\"/></x:pPr><d:r><d:t>other</d:t></d:r></d:p>",
        "<d:sectPr/></d:body></d:document>");
    assert(opc::set_part(book,PART,src[..]));
    var node: u8[>..] = [];
    assert(ooxml::get_node_json(book,"/body/p[1]",0,node));
    assert(find(node[..],"\"style\":\"Team & News\"") > 0 && find(node[..],"\"alignment\":\"center\"") > 0);
    assert(ooxml_edit::set_word_text(book,"/body/p[1]","after",node) == "");
    assert(find(node[..],"\"style\":\"Team & News\"") > 0 && find(node[..],"\"alignment\":\"center\"") > 0);
    assert(ooxml::get_node_json(book,"/body/p[2]",0,node) && find(node[..],"\"style\"") < 0);
}
