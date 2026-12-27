namespace collab;
import std;
import json;
import .crdt;
import .yjs_v1;
import .replica;
import .session_model;
import .markdown_mutation;
import .replica_sheet;
import .replica_sheet_cells;
import .replica_sheet_patch;
import .replica_sheet_parameters;
import .replica_sheet_text;
import .replica_sheet_tables;
import .replica_sheet_structure;

fn sheet_optional(node: json::Node?) -> json::Node? {
    guard node else { return null; }
    match node.val { Null => { return null; }, _ => { return node; }, }
}

fn sheet_lookup(data: const SheetData&, pos: i64) -> i64 {
    var lo = 0;
    var hi = data.cells.len;
    while lo < hi {
        let mid = (lo+hi)/2;
        if data.cells[mid].pos < pos { lo = mid+1; }
        else { hi = mid; }
    }
    if lo == data.cells.len || data.cells[lo].pos != pos { return -1; }
    return lo;
}

fn sheet_change_pos(node: json::Node?) -> i64,const u8[:] {
    let row,valid = json::as_i64(json::member(node,"row"));
    let col,ok = json::as_i64(json::member(node,"column"));
    if !valid || !ok || row < 0 || col < 0 { return -1,INVALID_MUTATION; }
    if !sheet_coordinate(row,col) { return -1,RANGE_INVALID; }
    return row*SHEET_COLS+col,"";
}

fn change_sheet(doc: ycrdt::YDoc&, ns: const u8[:], mutation: json::Node?) -> const u8[:] {
    if !sheet_parameters(mutation) { return INVALID_MUTATION; }
    let kind = session_text(mutation,"type");
    let id = session_text(mutation,"sheetId");
    if !record_identifier(id,256) { return INVALID_MUTATION; }
    if ends_with(kind,"-table") { return change_sheet_table(doc,ns,mutation); }
    let batch = kind == "spreadsheet-batch-cells";
    let remove = kind == "spreadsheet-delete-cell";
    let changes = json::member(mutation,"changes");
    if batch {
        guard changes else { return INVALID_MUTATION; }
        match changes.val {
            Arr a => { if a.count == 0 || a.count > 4096 { return INVALID_MUTATION; } },
            _ => { return INVALID_MUTATION; },
        }
    }

    let index = ycrdt::map_index(doc,ycrdt::named(ns,"spreadsheet.sheets"),id);
    if index < 0 { return MATCH_CONFLICT; }
    var data = SheetData { .. };
    let issue = sheet_data(doc,index,data);
    if issue.len > 0 { return issue; }
    let structural = ends_with(kind,"-rows") || ends_with(kind,"-columns");
    if structural { return rearrange_sheet(doc,ns,data,mutation); }
    if kind == "spreadsheet-splice" {
        let result = splice_sheet(doc,data,mutation);
        if result.len > 0 { return result; }
        var verified = SheetData { .. };
        return sheet_data(doc,ycrdt::map_index(doc,ycrdt::named(ns,"spreadsheet.sheets"),id),verified);
    }
    var slots: i64[>..] = [];
    if batch {
        guard changes else { return INVALID_MUTATION; }
        json::each(changes) { c =>
            let pos,error = sheet_change_pos(c);
            if error.len > 0 { return error; }
            slots.push(pos);
        }
        sort(slots[..]) { a,b => a < b }
        for p,i in slots { if i > 0 && slots[i-1] == p { return INVALID_MUTATION; } }
    }

    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let literals,_ = json::parse("{\"yes\":true,\"mode\":\"celldata\"}",nodes,buf);
    let yes = json::member(literals,"yes");
    // Validate the complete batch before changing the caller's staged document.
    for pass in 2 {
        var populated = data.cells.len;
        var work = SheetWork { items: doc.items.len, .. };
        let write = pass == 1;
        if batch {
            guard changes else { return INVALID_MUTATION; }
            json::each(changes) { c =>
                let error = sheet_change_one(doc,data,c,true,false,yes,populated,work,write);
                if error.len > 0 { return error; }
            }
        } else {
            let error = sheet_change_one(doc,data,mutation,false,remove,yes,populated,work,write);
            if error.len > 0 { return error; }
        }
        if populated > SHEET_CELLS { return INVALID_MUTATION; }
        if data.extended {
            if !write {
                var count = 0;
                for width in data.lengths { count += width; }
                if count > SHEET_CELLS { return INVALID_MUTATION; }
            } else if !ycrdt::array_replace_numbers(doc,data.rows,data.lengths[..]) { return MUTATION_TOO_LARGE; }
        }
        if write && data.mode == 0 && populated > 0 &&
           !ycrdt::map_json(doc,data.record,"cellMode",json::member(literals,"mode")) { return INVALID_MUTATION; }
    }
    // Re-read the new map after merging, before the caller persists it.
    // Concurrent, disjoint changes can jointly exceed the serialized limit.
    var checked = SheetData { .. };
    return sheet_data(doc,ycrdt::map_index(doc,ycrdt::named(ns,"spreadsheet.sheets"),id),checked);
}

fn sheet_change_one(doc: ycrdt::YDoc&, data: SheetData&, change: json::Node?, batch: bool, remove: bool,
                    yes: json::Node?, populated: i64&, work: SheetWork&, write: bool) -> const u8[:] {
    let pos,error = sheet_change_pos(change);
    if error.len > 0 { return error; }
    let before = sheet_optional(json::member(change,"expectedCell"));
    let after = sheet_optional(json::member(change,"nextCell"));
    if !after && (!before || (!batch && !remove)) { return INVALID_MUTATION; }
    if !write {
        if before && !valid_sheet_cell(before,work) { return INVALID_MUTATION; }
        if after {
            if !valid_sheet_cell(after,work) { return INVALID_MUTATION; }
            if json::member(after,"f") && (!json::member(after,"v") || !json::member(after,"m")) {
                return INVALID_MUTATION;
            }
        }
    }
    let idx = sheet_lookup(data,pos);
    if idx < 0 {
        if !after { return ""; }
        if before { return MATCH_CONFLICT; }
        if !write && data.mode == 1 {
            let row = pos/SHEET_COLS;
            let width = pos%SHEET_COLS+1;
            if row >= data.lengths.len || width > data.lengths[row] {
                if row >= yjs::MAX_CLIENT_STRUCTS { return MUTATION_TOO_LARGE; }
                if row >= data.lengths.len { data.lengths.resize(row+1,0); }
                data.lengths[row] = width;
                data.extended = true;
            }
        }
        populated++;
    } else {
        if !before { return MATCH_CONFLICT; }
        if !after { populated--; }
    }

    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let raw = if idx >= 0 { data.bytes[data.cells[idx].begin..data.cells[idx].end] } else { "null" };
    let parsed,err = json::parse(raw,nodes,buf);
    if err.len > 0 { return SHEET_INVALID; }
    let current = sheet_optional(parsed);
    if !write && current && !valid_sheet_cell(current,work) { return SHEET_INVALID; }
    var path: u8[>..] = [];
    let issue = sheet_patch(doc,data.fields,pos,path,before,after,current,yes,work,write);
    if issue.len > 0 { return issue; }
    if !write && (idx < 0 || !after) && !reserve_sheet_write(work,0) { return MUTATION_TOO_LARGE; }
    if write {
        let key = str(pos/SHEET_COLS,":",pos%SHEET_COLS);
        if idx >= 0 && data.cells[idx].overlay >= 0 {
            let text_issue = reconcile_sheet_text(doc,data.texts,key[..],before,after,current);
            if text_issue.len > 0 { return text_issue; }
        }
        if idx < 0 && !ycrdt::map_json(doc,data.presence,key[..],yes) { return INVALID_MUTATION; }
        if !after && !ycrdt::map_delete(doc,data.presence,key[..]) { return SHEET_INVALID; }
    }
    return "";
}
