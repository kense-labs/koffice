// Table records share the cell-field encoding but have no coordinate
// wrapper. The creation claim outlives both a rename and a deletion.
namespace collab;
import std;
import json;
import .replica_value;
import .containers;
import .crdt;
import .yjs_v1;
import .replica;
import .session_model;
import .markdown_mutation;
import .replica_sheet;
import .replica_sheet_cells;
import .replica_sheet_patch;
import .replica_sheet_text;
import .replica_sheet_table_schema;

root struct SheetTablePlan {
    record: ycrdt::Container = ycrdt::Container { .. },
    tables: ycrdt::Container = ycrdt::Container { .. },
    order: ycrdt::Container = ycrdt::Container { .. },
    live: ycrdt::Container = ycrdt::Container { .. },
    claim: u8[>..] = [],
}

fn change_sheet_table(doc: ycrdt::YDoc&, ns: const u8[:], mutation: json::Node?) -> const u8[:] {
    let action = session_text(mutation,"type");
    let sheet = session_text(mutation,"sheetId");
    let create = action == "spreadsheet-create-table";
    let remove = action == "spreadsheet-delete-table";
    let spec = sheet_table_spec(mutation);
    let id = if create { session_text(spec,"id") } else { session_text(mutation,"tableId") };
    let expected = json::member(mutation,"expectedTable");
    if !valid_sheet_table(spec,id) || (!create && !remove && !valid_sheet_table(expected,id)) { return INVALID_MUTATION; }
    var plan = SheetTablePlan { .. };
    let error = plan_sheet_table(doc,ns,sheet,id,create,remove,spec,expected,plan);
    if error.len > 0 { return error; }
    if create && plan.live.client >= 0 { return ""; }
    if !create && plan.live.client < 0 { return MATCH_CONFLICT; }
    if remove {
        if !ycrdt::map_delete(doc,plan.tables,id) { return SHEET_INVALID; }
        if plan.order.client >= 0 && !ycrdt::array_remove_string(doc,plan.order,id) { return SHEET_INVALID; }
        return "";
    }
    let claims = ycrdt::named(ns,"spreadsheet.record-claims");
    if create {
        if !table_claim(doc,claims,sheet,id,spec,plan.claim) { return INVALID_MUTATION; }
        let tables,ok = require_sheet_child(doc,plan.record,"tables",1);
        if !ok { return SHEET_INVALID; }
        let order,valid = require_sheet_child(doc,plan.record,"tableOrder",0);
        if !valid { return SHEET_INVALID; }
        let live,added = ycrdt::map_type(doc,tables,id,1);
        if !added { return SHEET_INVALID; }
        plan.live = live;
        plan.order = order;
    }
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let yes,_ = json::parse("true",nodes,decoded);
    var path: u8[>..] = [];
    var work = SheetWork { items: doc.items.len, .. };
    let issue = sheet_patch(doc,plan.live,-1,path,expected,spec,expected,yes,work,true);
    if issue.len > 0 { return issue; }
    if create {
        if !ycrdt::array_push(doc,plan.order,id) { return SHEET_INVALID; }
        if plan.claim.len > 0 && !ycrdt::array_push(doc,claims,plan.claim[..]) { return SHEET_INVALID; }
    }
    return "";
}

fn table_claim(doc: const ycrdt::YDoc&, claims: ycrdt::Container, sheet: const u8[:],
               id: const u8[:], spec: json::Node?, out: u8[>..]&) -> bool {
    var fingerprint: u8[>..] = [];
    table_fingerprint(spec,fingerprint);
    var claimed = false;
    for it in doc.items {
        if it.deleted || !ycrdt::belongs(it,claims) { continue; }
        var nodes: json::Node[>..] = [];
        var buf: u8[>..] = [];
        let node,err = json::parse(sheet_string(doc,it),nodes,buf);
        if it.has_sub || err.len > 0 { return false; }
        if session_text(node,"kind") != "table" || session_text(node,"id") != id || session_text(node,"parentId") != sheet { continue; }
        if session_text(node,"fingerprint") != fingerprint[..] { return false; }
        claimed = true;
    }
    if !claimed {
        out.append("{\"fingerprint\":"); json::format_string(out,fingerprint[..]);
        out.append(",\"id\":"); json::format_string(out,id);
        out.append(",\"kind\":\"table\",\"parentId\":"); json::format_string(out,sheet);
        out.push('}');
    }
    return true;
}

fn table_flat_record(doc: const ycrdt::YDoc&, live: ycrdt::Container, out: u8[>..]&) -> bool {
    var paths: u8[>..] = [];
    var fields: SheetLeaf[>..] = [];
    for it,i in doc.items {
        if it.deleted || !ycrdt::belongs(it,live) { continue; }
        if !it.has_sub || it.tag != yjs::TAG_ANY { return false; }
        let key = sheet_key(doc,i);
        if !sheet_flat_leaf(key,key,-1,i,paths,fields) { return false; }
    }
    sort(fields[..]) { a,b => compare(paths[a.begin..a.end],paths[b.begin..b.end]) < 0 }
    var cursor = 0;
    return sheet_object(doc,fields[..],paths[..],cursor,"",out) && cursor == fields.len && out.len <= MAX_MESSAGE;
}

fn table_names_conflict(spec: json::Node?, live: json::Node?) -> bool {
    for field in split("name displayName",' ') {
        let name = table_fold(session_text(spec,field));
        if name.len == 0 { continue; }
        if name[..] == table_fold(session_text(live,"name"))[..] ||
           name[..] == table_fold(session_text(live,"displayName"))[..] { return true; }
    }
    return false;
}

fn table_active_children(doc: const ycrdt::YDoc&, parent: ycrdt::Container) -> bool {
    for it in doc.items {
        if !it.deleted && ycrdt::belongs(it,parent) { return true; }
    }
    return false;
}

// Renames and removals can touch formulas on other sheets. Until those
// rewrites are supported, refuse them rather than preserving stale links.
fn table_dependencies(doc: const ycrdt::YDoc&, data: const SheetData&) -> bool {
    for field in split("charts formulaMetadata",' ') {
        let idx = ycrdt::map_index(doc,data.record,field);
        if idx >= 0 && (!sheet_type(doc,idx,1) || table_active_children(doc,ycrdt::child(doc.items[idx]))) { return true; }
    }
    for cell in data.cells {
        var nodes: json::Node[>..] = [];
        var buf: u8[>..] = [];
        let node,err = json::parse(data.bytes[cell.begin..cell.end],nodes,buf);
        if err.len > 0 || json::member(node,"f") { return true; }
    }
    return false;
}

fn plan_sheet_table(doc: const ycrdt::YDoc&, ns: const u8[:], sheet: const u8[:], id: const u8[:],
                    create: bool, remove: bool, spec: json::Node?, expected: json::Node?, plan: SheetTablePlan&) -> const u8[:] {
    if table_active_children(doc,ycrdt::named(ns,"spreadsheet.named-ranges")) { return INVALID_MUTATION; }
    var sheets: i64[>..] = [];
    if !ordered_sheets(doc,ns,sheets) { return SHEET_INVALID; }
    if sheets.len*doc.items.len > MAX_MESSAGE { return MUTATION_TOO_LARGE; }
    for idx in sheets {
        let target = sheet_key(doc,idx) == sheet;
        var data = SheetData { .. };
        let issue = sheet_data(doc,idx,data);
        if issue.len > 0 { return issue; }
        if !create && table_dependencies(doc,data) { return INVALID_MUTATION; }
        let tables = ycrdt::map_index(doc,data.record,"tables");
        let order = ycrdt::map_index(doc,data.record,"tableOrder");
        if target { plan.record = data.record; }
        if order >= 0 && (!sheet_type(doc,order,0) || tables < 0) { return SHEET_INVALID; }
        if tables < 0 { continue; }
        if !sheet_type(doc,tables,1) { return SHEET_INVALID; }
        let parent = ycrdt::child(doc.items[tables]);
        if target {
            plan.tables = parent;
            if order >= 0 { plan.order = ycrdt::child(doc.items[order]); }
        }
        var found = false;
        for it,i in doc.items {
            if it.deleted || !ycrdt::belongs(it,parent) { continue; }
            if !it.has_sub || !sheet_type(doc,i,1) { return SHEET_INVALID; }
            // The native writer currently admits one live table per sheet.
            if found { return INVALID_MUTATION; }
            found = true;
            let other = sheet_key(doc,i);
            let live = ycrdt::child(it);
            var raw: u8[>..] = [];
            if !table_flat_record(doc,live,raw) { return SHEET_INVALID; }
            var nodes: json::Node[>..] = [];
            var decoded: u8[>..] = [];
            let current,err = json::parse(raw[..],nodes,decoded);
            if err.len > 0 || !valid_sheet_table(current,other) { return INVALID_MUTATION; }
            if target {
                if other != id { return if create { INVALID_MUTATION } else { MATCH_CONFLICT }; }
                if create {
                    if !json_equal(spec,current) { return INVALID_MUTATION; }
                } else if !json_equal(expected,current) { return MATCH_CONFLICT; }
                plan.live = live;
            } else if !remove && table_names_conflict(spec,current) { return INVALID_MUTATION; }
        }
    }
    if plan.record.client < 0 { return MATCH_CONFLICT; }
    return "";
}
