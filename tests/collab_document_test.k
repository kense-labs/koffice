import std;
import koffice_collab;

fn append_item(d: ycrdt::YDoc&, parent: i64, tag: i64, kind: i64, key: const u8[:], value: const u8[:]) -> i64 {
    let clock = d.items.len;
    var it = ycrdt::YItem { client:42,clock:clock,tag:tag,type_kind:kind,any_kind:119,val_off:d.val_pool.len,val_len:value.len,.. };
    if parent < 0 { it.parent_name.append("test.document.content"); }
    else { it.parent_client = 42; it.parent_clock = parent; }
    if key.len > 0 {
        it.parent_sub.append(key);
        it.has_sub = tag == yjs::TAG_ANY;
    }
    d.val_pool.append(value);
    d.items.push(it);
    return clock;
}

fn element(d: ycrdt::YDoc&, parent: i64, name: const u8[:]) -> i64 {
    return append_item(d,parent,yjs::TAG_TYPE,3,"",name);
}

fn paragraph(d: ycrdt::YDoc&, parent: i64) -> i64 {
    let p = element(d,parent,"paragraph");
    append_item(d,p,yjs::TAG_ANY,-1,"paragraphId"," 0000000a ");
    append_item(d,p,yjs::TAG_ANY,-1,"textId","0000000b");
    return p;
}

fn test_nested_paragraphs_and_unicode_search() {
    var d = ycrdt::YDoc { .. };
    let section = element(d,-1,"documentSection");
    let cell = element(d,section,"tableCell");
    let p = paragraph(d,cell);
    let next = element(d,section,"heading");
    let t = append_item(d,p,yjs::TAG_TYPE,6,"","");
    append_item(d,t,yjs::TAG_STRING,-1,"","😀甲");
    append_item(d,t,yjs::TAG_FORMAT,-1,"bold","true");
    let other = append_item(d,next,yjs::TAG_TYPE,6,"","");
    append_item(d,other,yjs::TAG_STRING,-1,"","标题");
    append_item(d,t,yjs::TAG_STRING,-1,"","乙甲乙");
    let dead = append_item(d,t,yjs::TAG_STRING,-1,"","旧");
    d.items[dead].deleted = true;
    var content: u8[>..] = [];
    assert(collab::project_document(d,"test",content) == "");
    assert(find(content[..],"""{"kind":"document","plainText":"😀甲乙甲乙\n标题","paragraphs":[""") == 0);
    assert(find(content[..],""""paragraphId":"0000000A","textId":"0000000B","containerPath":["documentSection","tableCell"]""") >= 0);
    assert(find(content[..],""""endUtf16":6,"replaceable":true""") >= 0);
    var out: u8[>..] = [];
    var total = 0;
    assert(collab::find_document(d,"test","甲乙",1,out,total) == "");
    assert(total == 2);
    assert(out[..] == """{"search":"甲乙","matchCount":2,"truncated":true,"matches":[{"occurrence":1,"text":"甲乙","paragraphId":" 0000000a ","textId":"0000000b","indexUtf16":2}]}""");
}

fn test_text_node_boundaries_and_ambiguous_ids() {
    var d = ycrdt::YDoc { .. };
    let p = paragraph(d,-1);
    let a = append_item(d,p,yjs::TAG_TYPE,6,"","");
    append_item(d,a,yjs::TAG_STRING,-1,"","hi");
    element(d,p,"hardBreak");
    let b = append_item(d,p,yjs::TAG_TYPE,6,"","");
    append_item(d,b,yjs::TAG_STRING,-1,"","world");
    append_item(d,b,yjs::TAG_EMBED,-1,"","{}");
    var out: u8[>..] = [];
    var total = 0;
    assert(collab::find_document(d,"test","hiworld",1,out,total) == "");
    assert(total == 0);
    var tree = collab::DocumentTree { .. };
    assert(collab::document_tree(d,"test",tree) == "");
    assert(collab::document_paragraph(d,tree,"0000000A") == 0);
    assert(tree.paragraphs[0].count == 2 && !tree.paragraphs[0].replaceable && tree.paragraphs[0].objects);
    assert(!tree.texts[0].embedded && tree.texts[1].embedded);
    paragraph(d,-1);
    assert(collab::document_tree(d,"test",tree) == "");
    assert(collab::document_paragraph(d,tree,"0000000A") == -2);
    assert(collab::document_paragraph(d,tree,"0000000B") == -1);
}

fn test_partial_or_invalid_ids_fail_projection() {
    var d = ycrdt::YDoc { .. };
    var content: u8[>..] = [];
    assert(collab::project_document(d,"test",content) == "office.collaboration.content_invalid");
    let p = element(d,-1,"paragraph");
    append_item(d,p,yjs::TAG_ANY,-1,"paragraphId","00000001");
    assert(collab::project_document(d,"test",content) == "office.collaboration.content_invalid");
    append_item(d,p,yjs::TAG_ANY,-1,"textId","80000000");
    assert(collab::project_document(d,"test",content) == "office.collaboration.content_invalid");
    assert(content.len == 0);
}
