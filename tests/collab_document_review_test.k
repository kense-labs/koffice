import std;
import json;
import koffice_collab;

const NS: const u8[:] = "review";
const COMMENT: const u8[:] = """{"type":"document-comment-create","commentId":"c","paragraphId":"00000001","expectedTextId":"00000002","startUtf16":1,"endUtf16":3,"expectedText":"😀","author":"作者","createdAt":"2024-02-29T02:01:00.000Z","text":"批注"}""";
const SUGGEST: const u8[:] = """{"type":"document-suggestion-create","paragraphId":"00000001","expectedTextId":"00000002","startUtf16":1,"endUtf16":3,"expectedText":"😀","author":"作者","createdAt":"2024-02-29T02:01:00.000Z","replacement":"甲🌟","deletionId":"old","insertionId":"new"}""";
const ACCEPT: const u8[:] = """{"type":"document-suggestion-decide","decision":"accept","decidedBy":"编辑","decidedAt":"2025-01-02T12:01:02.000Z","suggestions":[{"kind":"deletion","id":"old","expectedActorId":"one","expectedAuthor":"作者","expectedCreatedAt":"2024-02-29T02:01:00.000Z","expectedText":"😀"},{"kind":"insertion","id":"new","expectedActorId":"one","expectedAuthor":"作者","expectedCreatedAt":"2024-02-29T02:01:00.000Z","expectedText":"甲🌟"}]}""";

fn init_document(doc: ycrdt::YDoc&) {
    let section,ok = ycrdt::insert_xml_element(doc,ycrdt::named(NS,"document.content"),0,"documentSection");
    assert(ok);
    let p,created = ycrdt::insert_xml_element(doc,section,0,"paragraph");
    assert(created);
    assert(ycrdt::map_string(doc,p,"paragraphId","00000001"));
    assert(ycrdt::map_string(doc,p,"textId","00000002"));
    let text = ycrdt::append_xml_text(doc,p);
    assert(ycrdt::text_splice(doc,text,0,0,"A😀B",true));
}

fn edit(doc: ycrdt::YDoc&, body: const u8[:], mode: i64, actor: const u8[:]) -> const u8[:] {
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let value,err = json::parse(body,nodes,decoded);
    assert(err.len == 0);
    return collab::change_document_review(doc,NS,value,actor,mode);
}

fn test_comment_ownership_marks_and_claims() {
    var doc = ycrdt::YDoc { client_id:51,.. };
    init_document(doc);
    assert(edit(doc,COMMENT,collab::MODE_COMMENT,"one") == "");
    let remove = """{"type":"document-comment-delete","commentId":"c"}""";
    let clock = ycrdt::ydoc_clock(doc,51);
    assert(edit(doc,remove,collab::MODE_COMMENT,"other") == "office.collaboration.permission_denied");
    assert(edit(doc,COMMENT,collab::MODE_EDIT,"other") == "office.collaboration.mutation_identity_conflict");
    assert(ycrdt::ydoc_clock(doc,51) == clock);
    var out: u8[>..] = [];
    assert(collab::project_document(doc,NS,out) == "");
    assert(find(out[..],"\"startUtf16\":1,\"endUtf16\":3") >= 0 && find(out[..],"\"hasReviewMarks\":true") >= 0);
    assert(edit(doc,remove,collab::MODE_EDIT,"other") == "");
    out.clear();
    assert(collab::project_document(doc,NS,out) == "");
    assert(find(out[..],"\"comments\":[]") >= 0 && find(out[..],"\"replaceable\":true") >= 0);
    assert(edit(doc,COMMENT,collab::MODE_COMMENT,"other") == "office.collaboration.mutation_identity_conflict");
}

fn test_suggestion_atomic_accept_and_reload() {
    var doc = ycrdt::YDoc { client_id:61,.. };
    init_document(doc);
    assert(edit(doc,SUGGEST,collab::MODE_EDIT,"one") == "office.collaboration.mutation_forbidden");
    assert(edit(doc,SUGGEST,collab::MODE_SUGGEST,"one") == "");
    var live: u8[>..] = [];
    assert(collab::project_document(doc,NS,live) == "");
    assert(find(live[..],"\"plainText\":\"A😀甲🌟B\"") >= 0);
    let i = find(ACCEPT,"甲🌟");
    let stale = str(ACCEPT[..i],"失效",ACCEPT[i+"甲🌟".len..]);
    let before = ycrdt::ydoc_clock(doc,61);
    assert(edit(doc,stale[..],collab::MODE_EDIT,"two") == "office.collaboration.mutation_match_conflict");
    assert(ycrdt::ydoc_clock(doc,61) == before && doc.deletes.len == 0);
    assert(edit(doc,ACCEPT,collab::MODE_EDIT,"two") == "");
    let updated = ycrdt::ydoc_clock(doc,61);
    assert(edit(doc,ACCEPT,collab::MODE_EDIT,"two") == "");
    assert(ycrdt::ydoc_clock(doc,61) == updated);
    var wire: u8[>..] = [];
    let empty = yjs::StateVector { .. };
    assert(ycrdt::ydoc_encode_update_v1(doc,empty,wire));
    var peer = ycrdt::YDoc { client_id:62,.. };
    assert(ycrdt::ydoc_apply_update_v1(peer,wire[..],true));
    var after: u8[>..] = [];
    assert(collab::project_document(peer,NS,after) == "");
    assert(find(after[..],"\"plainText\":\"A甲🌟B\"") >= 0 && find(after[..],"\"textId\":\"00000003\"") >= 0);
    assert(find(after[..],"\"suggestions\":[]") >= 0 && find(after[..],"\"id\":\"deletion:old\"") >= 0);
}

fn test_review_dates_and_legacy_contract() {
    assert(collab::review_timestamp("2024-02-29T03:04:05.000Z"));
    assert(!collab::review_timestamp("2100-02-29T03:04:05.000Z"));
    assert(!collab::review_timestamp("2024-03-01T24:00:00.000Z"));
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let item,err = json::parse("""{"type":"document-comment-create","text":"旧版"}""",nodes,decoded);
    assert(err.len == 0 && collab::legacy_document_review(item));
    assert(!collab::document_review_parameters(item));
}

fn test_adjacent_suggestions_preserve_the_next_mark() {
    var doc = ycrdt::YDoc { client_id:71,.. };
    init_document(doc);
    assert(edit(doc,SUGGEST,collab::MODE_SUGGEST,"one") == "");
    let extra = """{"type":"document-suggestion-create","paragraphId":"00000001","expectedTextId":"00000002","startUtf16":3,"endUtf16":3,"expectedText":"","author":"作者","createdAt":"2024-02-29T02:01:00.000Z","replacement":"Z","insertionId":"adjacent"}""";
    assert(edit(doc,extra,collab::MODE_SUGGEST,"two") == "");
    var out: u8[>..] = [];
    assert(collab::project_document(doc,NS,out) == "");
    assert(find(out[..],"\"plainText\":\"A😀Z甲🌟B\"") >= 0);
    assert(find(out[..],"\"id\":\"adjacent\"") >= 0 && find(out[..],"\"id\":\"new\"") >= 0);
    assert(edit(doc,ACCEPT,collab::MODE_EDIT,"two") == "");
    out.clear();
    assert(collab::project_document(doc,NS,out) == "");
    assert(find(out[..],"\"plainText\":\"AZ甲🌟B\"") >= 0);
    assert(find(out[..],"\"id\":\"adjacent\"") >= 0 && find(out[..],"\"text\":\"Z\"") >= 0);
}

fn test_space_is_valid_tracked_text() {
    var doc = ycrdt::YDoc { client_id:72,.. };
    init_document(doc);
    let insert = """{"type":"document-suggestion-create","paragraphId":"00000001","expectedTextId":"00000002","startUtf16":1,"endUtf16":1,"expectedText":"","author":"作者","createdAt":"2024-02-29T02:01:00.000Z","replacement":" ","insertionId":"space"}""";
    let accept = """{"type":"document-suggestion-decide","decision":"accept","decidedBy":"编辑","decidedAt":"2025-01-02T12:01:02.000Z","suggestions":[{"kind":"insertion","id":"space","expectedActorId":"one","expectedAuthor":"作者","expectedCreatedAt":"2024-02-29T02:01:00.000Z","expectedText":" "}]}""";
    assert(edit(doc,insert,collab::MODE_SUGGEST,"one") == "");
    assert(edit(doc,accept,collab::MODE_EDIT,"two") == "");
    var out: u8[>..] = [];
    assert(collab::project_document(doc,NS,out) == "");
    assert(find(out[..],"\"plainText\":\"A 😀B\"") >= 0);
}
