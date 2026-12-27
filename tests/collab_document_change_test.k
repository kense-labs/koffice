import std;
import json;
import koffice_collab;

fn write_word(doc: ycrdt::YDoc&, body: const u8[:], report: collab::MutationReport&) -> const u8[:] {
    var nodes: json::Node[>..] = [];
    var pool: u8[>..] = [];
    let item,err = json::parse(body,nodes,pool);
    assert(err.len == 0);
    return collab::change_document(doc,"demo",item,report);
}

fn word_seed(doc: ycrdt::YDoc&, initial: const u8[:]) -> ycrdt::Container {
    let root = ycrdt::named("demo","document.content");
    let section,ok = ycrdt::insert_xml_element(doc,root,0,"documentSection");
    assert(ok && ycrdt::map_string(doc,section,"id","Main"));
    let p,created = ycrdt::insert_xml_element(doc,section,0,"paragraph");
    assert(created && ycrdt::map_string(doc,p,"paragraphId","00000009"));
    assert(ycrdt::map_string(doc,p,"textId","7FFFFFFF"));
    let t = ycrdt::append_xml_text(doc,p);
    assert(ycrdt::text_splice(doc,t,0,0,initial,true));
    return t;
}

fn test_splice_preserves_identity_and_replacement_wraps_once() {
    var doc = ycrdt::YDoc { client_id:701,.. };
    let text = word_seed(doc,"a🌏a");
    var report = collab::MutationReport { .. };
    let split = """{"type":"document-splice","paragraphId":"00000009","textId":"7FFFFFFF","indexUtf16":2,"deleteUtf16":1,"expectedSlice":"a","insert":"?"}""";
    let splice = """{"type":"document-splice","paragraphId":"00000009","textId":"7FFFFFFF","indexUtf16":1,"deleteUtf16":2,"expectedSlice":"🌏","insert":"🌟"}""";
    let clock = ycrdt::ydoc_clock(doc,701);
    assert(write_word(doc,split,report) == collab::RANGE_INVALID && report.length == 4);
    assert(ycrdt::ydoc_clock(doc,701) == clock && doc.deletes.len == 0);
    assert(write_word(doc,splice,report) == "");
    let changed = ycrdt::ydoc_clock(doc,701);
    assert(write_word(doc,splice,report) == collab::MATCH_CONFLICT && ycrdt::ydoc_clock(doc,701) == changed);
    var visible: u8[>..] = [];
    assert(ycrdt::text_read(doc,text,visible) && visible[..] == "a🌟a");
    let stale = """{"type":"document-replace-text","expectedMatches":2,"occurrence":2,"paragraphId":"00000009","textId":"7FFFFFFF","indexUtf16":1,"search":"a","replacement":"b"}""";
    var guard_report = collab::MutationReport { .. };
    assert(write_word(doc,stale,guard_report) == collab::MATCH_CONFLICT);
    assert(guard_report.anchor == 1 && guard_report.observed == 3);
    let all = """{"type":"document-replace-text","expectedMatches":2,"search":"a","replacement":"正"}""";
    assert(write_word(doc,all,report) == "");
    var tree = collab::DocumentTree { .. };
    assert(collab::document_tree(doc,"demo",tree) == "" && tree.paragraphs.len == 1);
    assert(tree.pool[..] == "正🌟正");
    let id = collab::document_id(doc,tree.paragraphs[0].text_id);
    assert(id[..] == "00000001");
}

fn test_structure_rejects_last_block_and_reuses_only_verified_positions() {
    var doc = ycrdt::YDoc { client_id:702,.. };
    word_seed(doc,"开始");
    var report = collab::MutationReport { .. };
    let last = """{"type":"document-delete-paragraph","paragraphId":"00000009","expectedTextId":"7FFFFFFF","expectedText":"开始"}""";
    assert(write_word(doc,last,report) == collab::WORD_STRUCTURE);
    let more = """{"type":"document-insert-paragraph","anchorParagraphId":"00000009","position":"before","paragraphId":"00000010","textId":"0000001F","text":""}""";
    assert(write_word(doc,more,report) == "");
    assert(write_word(doc,more,report) == collab::WORD_IDENTITY);
    let fill = """{"type":"document-replace-paragraph","paragraphId":"00000010","expectedTextId":"0000001F","expectedText":"","replacement":"新文字"}""";
    assert(write_word(doc,fill,report) == "");
    assert(write_word(doc,last,report) == "");
    var data: u8[>..] = [];
    var sv = yjs::StateVector { .. };
    assert(ycrdt::ydoc_encode_update_v1(doc,sv,data));
    assert(find(data[..],"开始") < 0);
    var restored = ycrdt::YDoc { client_id:703,.. };
    assert(ycrdt::ydoc_apply_update_v1(restored,data[..],true));
    var tree = collab::DocumentTree { .. };
    assert(collab::document_tree(restored,"demo",tree) == "");
    assert(tree.pool[..] == "新文字" && tree.paragraphs.len == 1 && tree.paragraphs[0].replaceable);
    let tid = collab::document_id(restored,tree.paragraphs[0].text_id);
    assert(tid[..] == "00000020");
}

fn test_duplicate_identity_and_invalid_xml_boundaries_do_not_write() {
    var doc = ycrdt::YDoc { client_id:706,.. };
    let text = word_seed(doc,"a😀b");
    let clock = ycrdt::ydoc_clock(doc,706);
    assert(!ycrdt::insert_text_format(doc,text,2,"bold","true"));
    assert(!ycrdt::insert_text_format(doc,text,1,"bold","{}x"));
    assert(!ycrdt::insert_text_format(doc,text,6,"bold","null"));
    assert(ycrdt::ydoc_clock(doc,706) == clock);
    assert(ycrdt::insert_text_format(doc,text,1,"bold","true"));
    assert(ycrdt::insert_text_format(doc,text,3,"bold","null"));
    let root = ycrdt::named("demo","document.content");
    let other,ok = ycrdt::insert_xml_element(doc,root,1,"documentSection");
    assert(ok);
    let duplicate,created = ycrdt::insert_xml_element(doc,other,0,"paragraph");
    assert(created && ycrdt::map_string(doc,duplicate,"paragraphId","00000009"));
    var report = collab::MutationReport { .. };
    let command = """{"type":"document-splice","paragraphId":"00000009","textId":"7FFFFFFF","indexUtf16":1,"deleteUtf16":2,"expectedSlice":"😀","insert":"甲"}""";
    assert(write_word(doc,command,report) == collab::WORD_IDENTITY);
    assert(ycrdt::delete_shared_type(doc,other));
    assert(write_word(doc,command,report) == "");
    var tree = collab::DocumentTree { .. };
    assert(collab::document_tree(doc,"demo",tree) == "");
    assert(tree.pool[..] == "a甲b");
}
