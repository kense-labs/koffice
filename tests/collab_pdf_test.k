import std;
import json;
import koffice_collab;

const NS: const u8[:] = "pdf-test";

fn source(doc: ycrdt::YDoc&) {
    let sha = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
    ycrdt::bootstrap_canonical(doc,NS,"demo","pdf","");
    ycrdt::ydoc_map_set(doc,"pdf-test.pdf.source","sha256",119,sha,0);
    ycrdt::ydoc_map_set(doc,"pdf-test.pdf.source","pageCount",125,"",3);
    ycrdt::ydoc_map_set(doc,"pdf-test.pdf.source","byteLength",125,"",4096);
    let identity = str("{\"byteLength\":4096,\"pageCount\":3,\"sha256\":\"",sha,"\"}");
    assert(ycrdt::array_push(doc,ycrdt::named(NS,"pdf.source-identities"),identity[..]));
}

fn change(doc: ycrdt::YDoc&, raw: const u8[:]) -> const u8[:] {
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let root,err = json::parse(raw,nodes,decoded);
    assert(err.len == 0);
    return collab::change_pdf(doc,NS,root,"editor");
}

fn test_pdf_field_spans_history_and_delivery() {
    var doc = ycrdt::YDoc { client_id: 42, .. };
    source(doc);
    let seed = """{"type":"pdf-set-form-value","fieldId":"Name","expectedValue":"","value":"甲🌟Ada Ada"}""";
    assert(change(doc,seed) == "");
    var out: u8[>..] = [];
    var total = 0;
    assert(collab::find_pdf(doc,NS,"Ada",1,out,total) == "");
    assert(total == 1);
    assert(out[..] == """{"search":"Ada","matchCount":1,"truncated":false,"matches":[{"occurrence":1,"text":"Ada","fieldId":"Name","indexUtf16":3}]}""");
    let prior = doc.items.len;
    assert(change(doc,seed) == "office.collaboration.mutation_match_conflict");
    assert(change(doc,"""{"type":"pdf-set-form-value","fieldId":"Name","expectedValue":"甲🌟Ada Ada","value":"乙","search":"Ada","indexUtf16":2}""") == "office.collaboration.mutation_match_conflict");
    assert(change(doc,"""{"type":"pdf-set-form-value","fieldId":"Name","expectedValue":"甲🌟Ada Ada","value":"乙","indexUtf16":3}""") == "office.collaboration.mutation_invalid");
    assert(change(doc,"""{"type":"pdf-set-form-value","fieldId":"Name","expectedValue":"甲🌟Ada Ada","value":"甲🌟Ada Ada"}""") == "");
    assert(doc.items.len == prior);
    assert(change(doc,"""{"type":"pdf-set-form-value","fieldId":"Name","expectedValue":"甲🌟Ada Ada","value":"乙","search":"Ada","indexUtf16":3}""") == "");
    var wire: u8[>..] = [];
    let empty = yjs::StateVector { .. };
    assert(ycrdt::ydoc_encode_update_v1(doc,empty,wire));
    var replica = ycrdt::YDoc { client_id: 43, .. };
    assert(ycrdt::ydoc_apply_update_v1(replica,wire[..],true));
    var content: u8[>..] = [];
    assert(collab::project_pdf(replica,NS,content) == "");
    assert(content[..] == """{"kind":"pdf","pageCount":3,"formFields":[{"fieldId":"Name","value":"甲🌟乙 Ada"}],"annotations":[]}""");
}

fn test_pdf_record_identity_integrity() {
    var doc = ycrdt::YDoc { client_id: 42, .. };
    var content: u8[>..] = [];
    assert(collab::project_pdf(doc,NS,content) == "office.collaboration.content_invalid");
    source(doc);
    assert(change(doc,"""{"type":"pdf-set-form-value","fieldId":"　left","value":"","expectedValue":""}""") == "office.collaboration.mutation_invalid");
    assert(change(doc,"""{"type":"pdf-set-form-value","fieldId":"missing-base","value":"v"}""") == "office.collaboration.mutation_invalid");
    assert(change(doc,"""{"type":"pdf-set-form-value","fieldId":"A","value":"x","expectedValue":""}""") == "");
    assert(ycrdt::map_delete(doc,ycrdt::named(NS,"pdf.form-values.presence"),"A"));
    assert(collab::project_pdf(doc,NS,content) == "office.collaboration.content_invalid");
    assert(content.len == 0);
    assert(change(doc,"""{"type":"pdf-set-form-value","fieldId":"A","expectedValue":"x","value":"y"}""") == "office.collaboration.content_invalid");
}

fn test_pdf_source_conflict_rejects_find() {
    var doc = ycrdt::YDoc { client_id: 42, .. };
    source(doc);
    var out: u8[>..] = [];
    var total = 0;
    assert(collab::find_pdf(doc,NS,"",1,out,total) == "office.collaboration.mutation_invalid");
    assert(collab::find_pdf(doc,NS,"x",0,out,total) == "office.collaboration.find_limit_invalid");
    ycrdt::ydoc_map_set(doc,"pdf-test.pdf.source","pageCount",125,"",4);
    assert(collab::find_pdf(doc,NS,"x",1,out,total) == "office.collaboration.content_invalid");
    assert(out.len == 0);
}

fn valid_parameters(raw: const u8[:]) -> bool {
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let root,err = json::parse(raw,nodes,decoded);
    return err.len == 0 && collab::pdf_parameters(root);
}

fn test_pdf_mcp_parameters_distinguish_structure_and_values() {
    assert(valid_parameters("""{"type":"pdf-set-form-value","fieldId":"a","expectedValue":"","value":"","search":null,"indexUtf16":null}"""));
    assert(valid_parameters("""{"type":"pdf-set-form-value","fieldId":" bad","expectedValue":"","value":"v","indexUtf16":4294967295}"""));
    assert(!valid_parameters("""{"type":"pdf-set-form-value","fieldId":"a","value":"v"}"""));
    assert(!valid_parameters("""{"type":"pdf-set-form-value","fieldId":"a","expectedValue":"","value":1}"""));
    assert(!valid_parameters("""{"type":"pdf-set-form-value","fieldId":"a","expectedValue":"","value":"","extra":true}"""));
    assert(!valid_parameters("""{"type":"pdf-set-form-value","fieldId":"a","expectedValue":"","value":"","search":false}"""));
    assert(!valid_parameters("""{"type":"pdf-set-form-value","fieldId":"a","expectedValue":"","value":"","indexUtf16":4294967296}"""));
    assert(!valid_parameters("""{"type":"pdf-set-form-value","fieldId":"a","expectedValue":"","value":"","indexUtf16":-1}"""));
}

fn test_annotation_creation_nested_patch_and_tombstone() {
    var doc = ycrdt::YDoc { client_id: 81,.. };
    source(doc);
    let note = """{"id":"N","pageIndex":1,"type":3,"contents":"🌟Ada","rect":{"x":1.23,"y":2},"empty":{},"items":[true,null]}""";
    let create = str("""{"type":"pdf-create-annotation","annotationId":"N","pageIndex":1,"annotation":""",note,"}");
    assert(change(doc,create[..]) == "");
    let clock = ycrdt::ydoc_clock(doc,81);
    assert(change(doc,create[..]) == "" && ycrdt::ydoc_clock(doc,81) == clock);
    let prefix = str("""{"type":"pdf-update-annotation","annotationId":"N","expectedAnnotation":""",note,",\"nextAnnotation\":");
    let x = """{"id":"N","pageIndex":1,"type":3,"contents":"🌟Ada","rect":{"x":5,"y":2},"empty":{},"items":[true,null]}""";
    let y = """{"id":"N","pageIndex":1,"type":3,"contents":"乙","rect":{"x":1.23,"y":6},"empty":[1,2]}""";
    let first = str(prefix[..],x,"}");
    let second = str(prefix[..],y,""" ,"search":"Ada","indexUtf16":2}""");
    assert(change(doc,first[..]) == "");
    assert(change(doc,second[..]) == "");
    var content: u8[>..] = [];
    assert(collab::project_pdf(doc,NS,content) == "");
    assert(find(content[..],"\"x\":5") >= 0 && find(content[..],"\"y\":6") >= 0);
    assert(find(content[..],"🌟乙") >= 0 && find(content[..],"\"items\"") < 0);
    assert(find(content[..],"\"empty\":[1,2]") >= 0);
    assert(change(doc,second[..]) == collab::MATCH_CONFLICT);
    let remove = """{"type":"pdf-delete-annotation","annotationId":"N","expectedSource":"created","expectedPageIndex":1,"expectedType":3}""";
    assert(change(doc,remove) == "");
    let end = ycrdt::ydoc_clock(doc,81);
    assert(change(doc,remove) == "" && change(doc,create[..]) == "");
    assert(ycrdt::ydoc_clock(doc,81) == end);
    content.clear();
    assert(collab::project_pdf(doc,NS,content) == "" && find(content[..],"\"annotations\":[]") >= 0);
}

fn test_annotation_validation_no_partial_write() {
    var doc = ycrdt::YDoc { client_id: 83,.. };
    source(doc);
    let clock = ycrdt::ydoc_clock(doc,83);
    assert(change(doc,"""{"type":"pdf-create-annotation","annotationId":"N","pageIndex":3,"annotation":{"id":"N","pageIndex":3,"type":3}}""") == collab::RANGE_INVALID);
    assert(change(doc,"""{"type":"pdf-create-annotation","annotationId":"N","pageIndex":1,"annotation":{"id":"N","pageIndex":1,"type":18}}""") == collab::INVALID_MUTATION);
    assert(change(doc,"""{"type":"pdf-create-annotation","annotationId":"N","pageIndex":1,"annotation":{"id":"N","pageIndex":1,"type":3,"extra":{"":1}}}""") == collab::INVALID_MUTATION);
    assert(ycrdt::ydoc_clock(doc,83) == clock);
}

fn test_pdf_review_source_page_range_and_claims() {
    var doc = ycrdt::YDoc { client_id: 91, .. };
    source(doc);
    let reorder = """{"type":"pdf-propose-page-reorder","pageOperationId":"A","pageOrder":[2,0,1],"proposedAt":"2024-02-29T00:01:03.001Z"}""";
    let deletion = """{"type":"pdf-propose-page-deletion","pageOperationId":"B","pageIndices":[0,1],"proposedAt":"2024-02-29T00:01:03.001Z"}""";
    let decide = """{"type":"pdf-decide-review","decisionId":"D","targetKind":"page-operation","targetId":"A","decision":"approve","createdAt":"2024-02-29T00:01:03.002Z"}""";
    assert(change(doc,decide) == collab::MATCH_CONFLICT);
    assert(change(doc,reorder) == "" && change(doc,deletion) == "");
    assert(change(doc,decide) == "");
    let clock = ycrdt::ydoc_clock(doc,91);
    assert(change(doc,decide) == "" && change(doc,reorder) == "");
    assert(change(doc,"""{"type":"pdf-decide-review","decisionId":"E","targetKind":"page-operation","targetId":"A","decision":"reject","createdAt":"2024-02-29T00:01:03.003Z"}""") == collab::MATCH_CONFLICT);
    assert(change(doc,"""{"type":"pdf-propose-page-deletion","pageOperationId":"X","pageIndices":[0,1,2],"proposedAt":"2024-02-29T00:01:03.001Z"}""") == collab::RANGE_INVALID);
    assert(change(doc,"""{"type":"pdf-propose-page-reorder","pageOperationId":"X","pageOrder":[1,1,0],"proposedAt":"2024-02-29T00:01:03.001Z"}""") == collab::INVALID_MUTATION);
    assert(ycrdt::ydoc_clock(doc,91) == clock);
    var content: u8[>..] = [];
    assert(collab::project_pdf(doc,NS,content) == "");
    assert(content[..] == """{"kind":"pdf","pageCount":3,"formFields":[],"annotations":[]}""");
    let key = """["A","[\"value\",\"proposedBy\"]"]""";
    ycrdt::ydoc_map_set(doc,"pdf-test.pdf.page-operations.fields",key,119,"other",0);
    assert(change(doc,reorder) == collab::PDF_INVALID);
}
