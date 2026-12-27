import std;
import json;
import koffice_collab;

fn edit_document_setting(doc: ycrdt::YDoc&, src: const u8[:]) -> const u8[:] {
    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let node,err = json::parse(src,nodes,buf);
    assert(err.len == 0);
    return collab::change_document_setting(doc,"custom",node);
}

fn test_document_settings_independent_entries() {
    var doc = ycrdt::YDoc { .. };
    let options = ycrdt::named("custom","document.options");
    ycrdt::ydoc_map_set(doc,options.name[..],"commentsPresent",120,"",1);
    let color = "{\"type\":\"document-set-page-color\",\"pageColor\":\"\"}";
    let disabled = "{\"type\":\"document-set-track-changes\",\"trackChanges\":false}";
    let reset = "{\"type\":\"document-clear-track-changes\"}";
    assert(edit_document_setting(doc,color) == "");
    assert(edit_document_setting(doc,disabled) == "");
    let clock = ycrdt::ydoc_clock(doc,doc.client_id);
    assert(edit_document_setting(doc,disabled) == "" && edit_document_setting(doc,color) == "");
    assert(ycrdt::ydoc_clock(doc,doc.client_id) == clock && doc.deletes.len == 0);
    let state = ycrdt::map_index(doc,options,"trackChanges");
    assert(state >= 0 && doc.items[state].any_kind == 121);
    assert(edit_document_setting(doc,reset) == "" && edit_document_setting(doc,reset) == "");
    assert(doc.deletes.len == 1 && ycrdt::map_index(doc,options,"trackChanges") == -1);
    assert(ycrdt::map_index(doc,options,"commentsPresent") >= 0 && ycrdt::map_index(doc,options,"pageColor") >= 0);
    assert(edit_document_setting(doc,"{\"type\":\"document-clear-page-color\"}") == "");
    assert(ycrdt::map_index(doc,options,"pageColor") == -1 && ycrdt::deleted_clocks(doc) == 2 && ycrdt::map_index(doc,options,"trackChanges") == -1);
}

fn test_document_settings_refuse_overwrite_of_invalid_state() {
    var doc = ycrdt::YDoc { .. };
    ycrdt::ydoc_map_set(doc,"custom.document.options","pageColor",120,"",1);
    ycrdt::ydoc_map_set(doc,"custom.document.options","trackChanges",119,"true",0);
    let invalid = "office.collaboration.content_invalid";
    assert(edit_document_setting(doc,"{\"type\":\"document-set-page-color\",\"pageColor\":\"#fff\"}") == invalid);
    assert(edit_document_setting(doc,"{\"type\":\"document-clear-track-changes\"}") == invalid);
    assert(edit_document_setting(doc,"{\"type\":\"document-set-page-color\",\"pageColor\":null}") == collab::INVALID_MUTATION);
    assert(edit_document_setting(doc,"{\"type\":\"document-set-track-changes\",\"trackChanges\":1}") == collab::INVALID_MUTATION);
    assert(edit_document_setting(doc,"{\"type\":\"document-clear-track-changes\",\"trackChanges\":false}") == collab::INVALID_MUTATION);
    assert(doc.items.len == 2 && doc.deletes.len == 0);
}
