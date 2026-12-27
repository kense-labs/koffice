// Document settings are independent Y.Map entries. In particular clearing
// the tracking override is distinct from setting an explicit false value.
namespace collab;
import std;
import json;
import .crdt;
import .containers;
import .yjs_v1;
import .session_model;
import .markdown_mutation;

fn document_setting(action: const u8[:]) -> bool {
    return action == "document-set-page-color" || action == "document-clear-page-color" ||
           action == "document-set-track-changes" || action == "document-clear-track-changes";
}

fn document_setting_parameters(mutation: json::Node?) -> bool {
    let action = session_text(mutation,"type");
    if action == "document-set-page-color" {
        let _,ok = json::as_string(json::member(mutation,"pageColor"));
        return ok && session_members(mutation,"type pageColor");
    }
    if action == "document-set-track-changes" {
        let _,ok = json::as_bool(json::member(mutation,"trackChanges"));
        return ok && session_members(mutation,"type trackChanges");
    }
    return document_setting(action) && session_members(mutation,"type");
}

fn change_document_setting(doc: ycrdt::YDoc&, ns: const u8[:], mutation: json::Node?) -> const u8[:] {
    if !document_setting_parameters(mutation) { return INVALID_MUTATION; }
    let action = session_text(mutation,"type");
    let color = action == "document-set-page-color" || action == "document-clear-page-color";
    let key = if color { "pageColor" } else { "trackChanges" };
    let options = ycrdt::named(ns,"document.options");
    let current = ycrdt::map_index(doc,options,key);
    let value = json::member(mutation,key);
    if current >= 0 {
        let it = doc.items[current];
        if it.tag != yjs::TAG_ANY { return "office.collaboration.content_invalid"; }
        if color {
            if it.any_kind != 119 { return "office.collaboration.content_invalid"; }
            if value && doc.val_pool[it.val_off..it.val_off+it.val_len] == session_text(mutation,key) { return ""; }
        } else {
            if it.any_kind != 120 && it.any_kind != 121 { return "office.collaboration.content_invalid"; }
            let next,ok = json::as_bool(value);
            if ok && next == (it.any_kind == 120) { return ""; }
        }
    }
    if !value {
        return if ycrdt::map_delete(doc,options,key) { "" } else { "office.collaboration.content_invalid" };
    }
    return if ycrdt::map_json(doc,options,key,value) { "" } else { INVALID_MUTATION };
}
