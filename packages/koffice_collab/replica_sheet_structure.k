// Plan the whole permutation against the original cell snapshot. No move
// may read an intermediate destination written earlier in the transaction.
namespace collab;
import std;
import json;
import .crdt;
import .yjs_v1;
import .session_model;
import .replica;
import .replica_value;
import .markdown_mutation;
import .replica_sheet;
import .replica_sheet_change;
import .replica_sheet_cells;
import .replica_sheet_patch;
import .replica_sheet_tables;
import .replica_sheet_text;

struct SheetMove {
    pos: i64,
    source: i64,
}

root struct SheetLayout {
    destinations: i64[>..] = [],
    moves: SheetMove[>..] = [],
    lengths: i64[>..] = [],
}

fn rearrange_sheet(doc: ycrdt::YDoc&, ns: const u8[:], data: const SheetData&, mutation: json::Node?) -> const u8[:] {
    var plan = SheetLayout { .. };
    let reorder = session_text(mutation,"type") == "spreadsheet-sort-rows";
    let issue = if reorder { plan_row_sort(data,mutation,plan) } else { plan_axis_edit(data,mutation,plan) };
    if issue.len > 0 { return issue; }
    let error = check_layout_records(doc,ns,data,reorder);
    if error.len > 0 { return error; }
    var size = 0;
    for width in plan.lengths { size += width; }
    if size > SHEET_CELLS || plan.lengths.len > yjs::MAX_CLIENT_STRUCTS { return MUTATION_TOO_LARGE; }
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let yes,_ = json::parse("true",nodes,decoded);
    // Each old position may also receive another cell. In that case the
    // incoming cell replaces the old value in one patch, without a clear.
    sort(plan.moves[..]) { a,b => a.pos < b.pos || (a.pos == b.pos && a.source > b.source) }
    for pass in 2 {
        var work = SheetWork { items: doc.items.len, .. };
        for move,i in plan.moves {
            if i > 0 && plan.moves[i-1].pos == move.pos { continue; }
            let problem = move_sheet_cell(doc,data,move,yes,work,pass == 1);
            if problem.len > 0 { return problem; }
        }
    }
    if data.mode == 1 && data.lengths[..] != plan.lengths[..] &&
       !ycrdt::array_replace_numbers(doc,data.rows,plan.lengths[..]) { return MUTATION_TOO_LARGE; }
    return verify_sheet_moves(doc,ns,session_text(mutation,"sheetId"),data,plan);
}

// An overlay can hide a stale materialized value. Check every destination
// after all text and field changes before allowing the staged update to save.
fn verify_sheet_moves(doc: const ycrdt::YDoc&, ns: const u8[:], id: const u8[:],
                      data: const SheetData&, plan: const SheetLayout&) -> const u8[:] {
    var saved = SheetData { .. };
    let index = ycrdt::map_index(doc,ycrdt::named(ns,"spreadsheet.sheets"),id);
    let issue = sheet_data(doc,index,saved);
    if issue.len > 0 { return issue; }
    if data.mode == 1 && saved.lengths[..] != plan.lengths[..] { return SHEET_INVALID; }
    for move,i in plan.moves {
        if i > 0 && plan.moves[i-1].pos == move.pos { continue; }
        let source = move.source;
        let dest = sheet_lookup(saved,move.pos);
        if source < 0 {
            if dest >= 0 { return SHEET_INVALID; }
            continue;
        }
        if dest < 0 || (saved.cells[dest].overlay >= 0) != (data.cells[source].overlay >= 0) { return SHEET_INVALID; }
        let expected = data.bytes[data.cells[source].begin..data.cells[source].end];
        let actual = saved.bytes[saved.cells[dest].begin..saved.cells[dest].end];
        if expected != actual {
            var a: json::Node[>..] = [];
            var b: json::Node[>..] = [];
            var left: u8[>..] = [];
            var right: u8[>..] = [];
            let one,err = json::parse(expected,a,left);
            let two,error = json::parse(actual,b,right);
            if err.len > 0 || error.len > 0 || !json_equal(one,two) { return SHEET_INVALID; }
        }
    }
    return "";
}

// A structural edit may require address rewrites outside the edited sheet.
// Refuse dependent records until they can be updated in the same transaction.
fn check_layout_records(doc: const ycrdt::YDoc&, ns: const u8[:], data: const SheetData&, reorder: bool) -> const u8[:] {
    if !reorder && table_active_children(doc,ycrdt::named(ns,"spreadsheet.named-ranges")) { return INVALID_MUTATION; }
    var sheets: i64[>..] = [];
    if !ordered_sheets(doc,ns,sheets) { return SHEET_INVALID; }
    if sheets.len*doc.items.len > MAX_MESSAGE { return MUTATION_TOO_LARGE; }
    for index in sheets {
        let record = ycrdt::child(doc.items[index]);
        let target = record.client == data.record.client && record.clock == data.record.clock;
        if reorder && !target { continue; }
        for key in split("config tables pivotTables charts formulaMetadata",' ') {
            let idx = ycrdt::map_index(doc,record,key);
            if idx >= 0 && (!sheet_type(doc,idx,1) || table_active_children(doc,ycrdt::child(doc.items[idx]))) {
                return INVALID_MUTATION;
            }
        }
        if !reorder {
            if target {
                if table_dependencies(doc,data) { return INVALID_MUTATION; }
            } else {
                var other = SheetData { .. };
                let error = sheet_data(doc,index,other);
                if error.len > 0 { return error; }
                if table_dependencies(doc,other) { return INVALID_MUTATION; }
            }
        }
    }
    return "";
}

fn plan_axis_edit(data: const SheetData&, mutation: json::Node?, plan: SheetLayout&) -> const u8[:] {
    let kind = session_text(mutation,"type");
    let rows = ends_with(kind,"-rows");
    let insert = starts_with(kind,"spreadsheet-insert-");
    let limit = if rows { SHEET_ROWS } else { SHEET_COLS };
    let at = uint_field(mutation,"at",0);
    let count = uint_field(mutation,"count",0);
    if count < 1 || count > 1024 || at >= limit { return INVALID_MUTATION; }
    if at+count > limit { return MUTATION_TOO_LARGE; }
    let stride = if rows { SHEET_COLS } else { 1 };
    for cell,i in data.cells {
        let coord = if rows { cell.pos/SHEET_COLS } else { cell.pos%SHEET_COLS };
        if coord < at { continue; }
        if insert && coord+count >= limit { return MUTATION_TOO_LARGE; }
        plan.moves.push(SheetMove { pos: cell.pos, source: -1 });
        if !insert && coord < at+count { continue; }
        let next = if insert { cell.pos+count*stride } else { cell.pos-count*stride };
        plan.moves.push(SheetMove { pos: next, source: i });
    }
    if data.mode != 1 { return ""; }
    if rows && insert {
        if max(at,data.lengths.len)+count > yjs::MAX_CLIENT_STRUCTS { return MUTATION_TOO_LARGE; }
        plan.lengths.append(data.lengths[..min(at,data.lengths.len)]);
        plan.lengths.resize(at+count,0);
        if at < data.lengths.len { plan.lengths.append(data.lengths[at..]); }
    } else {
        for width,i in data.lengths {
            if rows {
                if i < at || i >= at+count { plan.lengths.push(width); }
            } else if width <= at { plan.lengths.push(width); }
            else if insert {
                if width+count > SHEET_COLS { return MUTATION_TOO_LARGE; }
                plan.lengths.push(width+count);
            } else { plan.lengths.push(max(at,width-count)); }
        }
    }
    return "";
}

fn plan_row_sort(data: const SheetData&, mutation: json::Node?, plan: SheetLayout&) -> const u8[:] {
    let row = uint_field(mutation,"row",0);
    let column = uint_field(mutation,"column",0);
    let height = uint_field(mutation,"rowCount",0);
    let width = uint_field(mutation,"columnCount",0);
    if height == 0 || height > 1024 || width == 0 || width > 256 ||
       height*width > 4096 || row+height > SHEET_ROWS || column+width > SHEET_COLS { return INVALID_MUTATION; }
    let order = json::member(mutation,"sourceRows");
    let expected = json::member(mutation,"expectedCells");
    guard order else { return INVALID_MUTATION; }
    guard expected else { return INVALID_MUTATION; }
    plan.destinations.resize(height,-1);
    var destination = 0;
    json::each(order) { source =>
        let idx,valid = json::as_i64(source);
        if !valid || idx < 0 || idx >= height || plan.destinations[idx] >= 0 { return INVALID_MUTATION; }
        plan.destinations[idx] = destination;
        destination++;
    }
    if destination != height { return INVALID_MUTATION; }
    match expected.val {
        Arr a => { if a.count != height*width { return INVALID_MUTATION; } },
        _ => { return INVALID_MUTATION; },
    }
    var offset = 0;
    var work = SheetWork { items: 0, .. };
    var stale = false;
    json::each(expected) { value =>
        let cell = sheet_optional(value);
        if cell && !valid_sheet_cell(cell,work) { return INVALID_MUTATION; }
        let idx = sheet_lookup(data,(row+offset/width)*SHEET_COLS+column+offset%width);
        if idx < 0 {
            if cell { stale = true; }
        } else {
            var nodes: json::Node[>..] = [];
            var decoded: u8[>..] = [];
            let live,err = json::parse(data.bytes[data.cells[idx].begin..data.cells[idx].end],nodes,decoded);
            if err.len > 0 || !valid_sheet_cell(live,work) { return SHEET_INVALID; }
            if !json_equal(cell,live) { stale = true; }
        }
        offset++;
    }
    if stale { return MATCH_CONFLICT; }
    if data.mode == 1 {
        if row+height > yjs::MAX_CLIENT_STRUCTS { return MUTATION_TOO_LARGE; }
        plan.lengths.append(data.lengths[..]);
        if row+height > plan.lengths.len { plan.lengths.resize(row+height,0); }
        for i in height { plan.lengths[row+i] = 0; }
    }
    for cell,i in data.cells {
        let r = cell.pos/SHEET_COLS;
        let c = cell.pos%SHEET_COLS;
        if r < row || r >= row+height { continue; }
        var next = r;
        if c >= column && c < column+width { next = row+plan.destinations[r-row]; }
        if r != next {
            plan.moves.push(SheetMove { pos: cell.pos, source: -1 });
            plan.moves.push(SheetMove { pos: next*SHEET_COLS+c, source: i });
        }
        if data.mode == 1 && plan.lengths[next] <= c { plan.lengths[next] = c+1; }
    }
    return "";
}

fn move_sheet_cell(doc: ycrdt::YDoc&, data: const SheetData&, move: SheetMove, yes: json::Node?,
                   work: SheetWork&, write: bool) -> const u8[:] {
    let idx = sheet_lookup(data,move.pos);
    let source = move.source;
    let delete_text = idx >= 0 && data.cells[idx].overlay >= 0;
    let create_text = source >= 0 && data.cells[source].overlay >= 0;
    var old_nodes: json::Node[>..] = [];
    var new_nodes: json::Node[>..] = [];
    var old_buf: u8[>..] = [];
    var new_buf: u8[>..] = [];
    let prior = if idx < 0 { "null" } else { data.bytes[data.cells[idx].begin..data.cells[idx].end] };
    let next = if source < 0 { "null" } else { data.bytes[data.cells[source].begin..data.cells[source].end] };
    let current,err = json::parse(prior,old_nodes,old_buf);
    let incoming,issue = json::parse(next,new_nodes,new_buf);
    if err.len > 0 || issue.len > 0 { return SHEET_INVALID; }
    let before = sheet_optional(current);
    let after = sheet_optional(incoming);
    if !write {
        if json::member(before,"mc") || json::member(after,"mc") { return INVALID_MUTATION; }
        if (before && !valid_sheet_cell(before,work)) || (after && !valid_sheet_cell(after,work)) { return SHEET_INVALID; }
    }
    let error = apply_sheet_move(doc,data.fields,move.pos,before,after,yes,work,write);
    if error.len > 0 { return error; }
    if delete_text || create_text {
        if !write {
            if delete_text && !reserve_sheet_write(work,0) { return MUTATION_TOO_LARGE; }
            if create_text && (!reserve_sheet_write(work,0) || !reserve_sheet_write(work,0)) { return MUTATION_TOO_LARGE; }
        } else {
            let key = str(move.pos/SHEET_COLS,":",move.pos%SHEET_COLS);
            if delete_text && !ycrdt::map_delete(doc,data.texts,key[..]) { return SHEET_INVALID; }
            if create_text {
                // Read the effective string from the snapshot, even if its
                // former Y.Text has already been replaced by another move.
                let plain,valid = sheet_plain(after);
                let target,created = ycrdt::map_type(doc,data.texts,key[..],2);
                if !valid || !created || !ycrdt::text_splice(doc,target,0,0,plain) { return SHEET_INVALID; }
            }
        }
    }
    if idx >= 0 && source >= 0 { return ""; }
    if !write {
        if !reserve_sheet_write(work,0) { return MUTATION_TOO_LARGE; }
    } else {
        let key = str(move.pos/SHEET_COLS,":",move.pos%SHEET_COLS);
        if source < 0 {
            if !ycrdt::map_delete(doc,data.presence,key[..]) { return SHEET_INVALID; }
        } else if !ycrdt::map_json(doc,data.presence,key[..],yes) { return MUTATION_TOO_LARGE; }
    }
    return "";
}

fn apply_sheet_move(doc: ycrdt::YDoc&, fields: ycrdt::Container, pos: i64, before: json::Node?,
                    after: json::Node?, yes: json::Node?, work: SheetWork&, write: bool) -> const u8[:] {
    var path: u8[>..] = [];
    return sheet_patch(doc,fields,pos,path,before,after,before,yes,work,write);
}
