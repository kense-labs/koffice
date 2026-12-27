// MCP distinguishes JSON deserialization errors from domain errors. For
// example, nextCell must be present but any JSON value deserializes.
namespace collab;
import std;
import json;
import .session_model;
import .replica_sheet_table_schema;

fn sheet_u32(node: json::Node?, key: const u8[:]) -> bool {
    let value,ok = json::as_i64(json::member(node,key));
    return ok && value >= 0 && value <= 4294967295;
}

fn sheet_parameters(mutation: json::Node?) -> bool {
    let kind = session_text(mutation,"type");
    let _,sheet = json::as_string(json::member(mutation,"sheetId"));
    if !sheet { return false; }
    if kind == "spreadsheet-insert-rows" || kind == "spreadsheet-delete-rows" ||
       kind == "spreadsheet-insert-columns" || kind == "spreadsheet-delete-columns" {
        return session_members(mutation,"type sheetId at count") && sheet_u32(mutation,"at") && sheet_u32(mutation,"count");
    }
    if kind == "spreadsheet-sort-rows" {
        if !session_members(mutation,"type sheetId row column rowCount columnCount sourceRows expectedCells") ||
           !sheet_u32(mutation,"row") || !sheet_u32(mutation,"column") ||
           !sheet_u32(mutation,"rowCount") || !sheet_u32(mutation,"columnCount") { return false; }
        let rows = json::member(mutation,"sourceRows");
        let cells = json::member(mutation,"expectedCells");
        guard rows else { return false; }
        guard cells else { return false; }
        match rows.val { Arr => {}, _ => { return false; }, }
        match cells.val { Arr => {}, _ => { return false; }, }
        json::each(rows) { item =>
            let value,ok = json::as_i64(item);
            if !ok || value < 0 || value > 4294967295 { return false; }
        }
        return true;
    }
    if kind == "spreadsheet-create-table" {
        if !json::member(mutation,"table") { return false; }
        return session_members(mutation,"type sheetId table");
    }
    if kind == "spreadsheet-update-table" || kind == "spreadsheet-delete-table" {
        let _,id = json::as_string(json::member(mutation,"tableId"));
        if !id || !json::member(mutation,"expectedTable") { return false; }
        if kind == "spreadsheet-delete-table" { return session_members(mutation,"type sheetId tableId expectedTable"); }
        if !json::member(mutation,"nextTable") { return false; }
        return session_members(mutation,"type sheetId tableId expectedTable nextTable");
    }
    if kind == "spreadsheet-batch-cells" {
        if !session_members(mutation,"type sheetId changes") { return false; }
        let changes = json::member(mutation,"changes");
        guard changes else { return false; }
        match changes.val { Arr => {}, _ => { return false; }, }
        json::each(changes) { item =>
            if !session_members(item,"row column expectedCell nextCell") || !sheet_u32(item,"row") ||
               !sheet_u32(item,"column") || !json::member(item,"nextCell") { return false; }
        }
        return true;
    }
    if !sheet_u32(mutation,"row") || !sheet_u32(mutation,"column") { return false; }
    if kind == "spreadsheet-set-cell" {
        if !json::member(mutation,"nextCell") { return false; }
        return session_members(mutation,"type sheetId row column expectedCell nextCell");
    }
    if kind == "spreadsheet-delete-cell" {
        if !json::member(mutation,"expectedCell") { return false; }
        return session_members(mutation,"type sheetId row column expectedCell");
    }
    if kind == "spreadsheet-splice" {
        let _,expected = json::as_string(json::member(mutation,"expectedSlice"));
        let _,insert = json::as_string(json::member(mutation,"insert"));
        return expected && insert && sheet_u32(mutation,"indexUtf16") && sheet_u32(mutation,"deleteUtf16") &&
               session_members(mutation,"type sheetId row column indexUtf16 deleteUtf16 expectedSlice insert");
    }
    return false;
}
