import std;
import json;
import koffice_collab;

// Yjs v1 sheet-data, client 41. The five typed record entries are independent
// of replica identity and metadata, which are checked by the store adapter.
fn empty_sheet(doc: ycrdt::YDoc&) {
    ycrdt::ydoc_init(doc,43);
    var raw: u8[>..] = [];
    assert(yjs::b64_decode("AQUpACcBH2FzdGVyLm9mZmljZS5zcHJlYWRzaGVldC5zaGVldHMKc2hlZXQtZGF0YQEoACkAAmlkAXcKc2hlZXQtZGF0YScAKQAFY2VsbHMBJwApAAxjZWxsUHJlc2VuY2UBJwApAA5kYXRhUm93TGVuZ3RocwAA",raw));
    assert(ycrdt::ydoc_apply_update_v1(doc,raw[..],true));
}

fn test_collab_empty_spreadsheet_projection() {
    var doc = ycrdt::YDoc { .. };
    empty_sheet(doc);
    var text: u8[>..] = [];
    assert(collab::project_sheet(doc,"aster.office",text) == "");
    assert(text[..] == """{"kind":"spreadsheet","sheets":[{"sheetId":"sheet-data","cells":[]}]}""");
    var total = -1;
    var hits: u8[>..] = [];
    assert(collab::find_sheet(doc,"aster.office","金额",2,hits,total) == "");
    assert(hits[..] == """{"search":"金额","matchCount":0,"truncated":false,"matches":[]}""" && total == 0);
}

fn change_sheet_text(doc: ycrdt::YDoc&, payload: const u8[:]) -> const u8[:] {
    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let node,err = json::parse(payload,nodes,buf);
    assert(err.len == 0);
    return collab::change_sheet(doc,"aster.office",node);
}

fn test_collab_spreadsheet_changes() {
    var doc = ycrdt::YDoc { .. };
    empty_sheet(doc);
    assert(change_sheet_text(doc,"""{"type":"spreadsheet-set-cell","sheetId":"sheet-data","row":1,"column":3,"expectedCell":null,"nextCell":{"v":"🌍金额","m":"🌍金额","ct":{"fa":"0.00","t":"s"}}}""") == "");
    var text: u8[>..] = [];
    assert(collab::project_sheet(doc,"aster.office",text) == "");
    assert(find(text[..],""""cell":{"ct":{"fa":"0.00","t":"s"},"m":"🌍金额","v":"🌍金额"}""") >= 0);
}

fn sheet_view(doc: const ycrdt::YDoc&) -> u8[>..] {
    var text: u8[>..] = [];
    assert(collab::project_sheet(doc,"aster.office",text) == "");
    return text;
}

fn test_collab_spreadsheet_nested_fields_survive_optimistic_merge_and_reopen() {
    var doc = ycrdt::YDoc { .. };
    empty_sheet(doc);
    assert(change_sheet_text(doc,"""{"type":"spreadsheet-set-cell","sheetId":"sheet-data","row":1,"column":0,"nextCell":{"m":"10","v":10,"ct":{"fa":"0.00","t":"n"},"ps":{"value":"保留","left":null},"arr":[true,{"amount":1.23}]}}""") == "");
    assert(change_sheet_text(doc,"""{"type":"spreadsheet-set-cell","sheetId":"sheet-data","row":1,"column":0,"expectedCell":{"v":10.0,"m":"10","ct":{"fa":"0.00"}},"nextCell":{"v":12.5,"m":"12.50","ct":{"fa":"0.000"},"f":"=25/2"}}""") == "");
    let text = sheet_view(doc);
    assert(find(text[..],""""ct":{"fa":"0.000","t":"n"}""") >= 0);
    assert(find(text[..],""""ps":{"left":null,"value":"保留"}""") >= 0);
    assert(find(text[..],""""arr":[true,{"amount":1.23}]""") >= 0);
    assert(find(text[..],"\"f\":\"=25/2\"") >= 0);
    var remote = yjs::StateVector { .. };
    var wire: u8[>..] = [];
    assert(ycrdt::ydoc_encode_update_v1(doc,remote,wire));
    var peer = ycrdt::YDoc { .. };
    ycrdt::ydoc_init(peer,44);
    assert(ycrdt::ydoc_apply_update_v1(peer,wire[..],true));
    assert(sheet_view(peer)[..] == text[..]);
    assert(change_sheet_text(peer,"""{"type":"spreadsheet-set-cell","sheetId":"sheet-data","row":1,"column":0,"expectedCell":{"ct":{"fa":"0.00"}},"nextCell":{"ct":{"fa":"0"}}}""") == collab::MATCH_CONFLICT);
    assert(change_sheet_text(peer,"""{"type":"spreadsheet-delete-cell","sheetId":"sheet-data","row":1,"column":0,"expectedCell":{"v":12.5}}""") == collab::MATCH_CONFLICT);
    assert(sheet_view(peer)[..] == text[..]);
}

fn test_collab_spreadsheet_batch_is_atomic_and_find_counts_cells() {
    var doc = ycrdt::YDoc { .. };
    empty_sheet(doc);
    let batch = """{"type":"spreadsheet-batch-cells","sheetId":"sheet-data","changes":[{"row":100,"column":6,"nextCell":{"v":"金额"}},{"row":2,"column":7,"nextCell":{"v":"金额","m":"别名"}},{"row":2,"column":1,"nextCell":{"m":"🌍金额金额"}}]}""";
    assert(change_sheet_text(doc,batch) == "");
    let initial = sheet_view(doc);
    let before = ycrdt::ydoc_clock(doc,43);
    let fail = """{"type":"spreadsheet-batch-cells","sheetId":"sheet-data","changes":[{"row":2,"column":1,"expectedCell":{"m":"🌍金额金额"},"nextCell":null},{"row":100,"column":6,"nextCell":{"v":"stale"}}]}""";
    assert(change_sheet_text(doc,fail) == collab::MATCH_CONFLICT);
    assert(sheet_view(doc)[..] == initial[..] && ycrdt::ydoc_clock(doc,43) == before && doc.deletes.len == 0);
    var total = 0;
    var hits: u8[>..] = [];
    assert(collab::find_sheet(doc,"aster.office","金额",1,hits,total) == "");
    assert(total == 2 && hits[..] == """{"search":"金额","matchCount":2,"truncated":true,"matches":[{"occurrence":1,"text":"金额","sheetId":"sheet-data","row":2,"column":1,"indexUtf16":2}]}""");
    let remove = """{"type":"spreadsheet-delete-cell","sheetId":"sheet-data","row":2,"column":1,"expectedCell":{"m":"🌍金额金额"}}""";
    assert(change_sheet_text(doc,remove) == "");
    assert(find(sheet_view(doc)[..],"🌍") < 0 && ycrdt::ydoc_clock(doc,43) == before && doc.deletes.len > 0);
    assert(change_sheet_text(doc,remove) == "");
}

fn test_collab_spreadsheet_rejects_unrepresentable_values_and_invalid_ranges() {
    var doc = ycrdt::YDoc { .. };
    empty_sheet(doc);
    let initial = sheet_view(doc);
    let prefix = """{"type":"spreadsheet-set-cell","sheetId":"sheet-data","row":1,"column":0,"nextCell":""";
    let invalid: const u8[:][6] = ["null","1","{\"f\":\"=1\"}","{\"v\":1,\"v\":2}","{\"ct\":{\"constructor\":1}}","{\"v\":9007199254740992}"];
    for value in invalid {
        assert(change_sheet_text(doc,str(prefix,value,"}")[..]) == collab::INVALID_MUTATION);
    }
    assert(change_sheet_text(doc,"""{"type":"spreadsheet-set-cell","sheetId":"sheet-data","row":0,"column":16384,"nextCell":{}}""") == collab::RANGE_INVALID);
    assert(change_sheet_text(doc,"""{"type":"spreadsheet-set-cell","sheetId":"missing","row":0,"column":1,"nextCell":{}}""") == collab::MATCH_CONFLICT);
    assert(change_sheet_text(doc,"""{"type":"spreadsheet-batch-cells","sheetId":"sheet-data","changes":[{"row":0,"column":0,"nextCell":{}},{"row":0,"column":0,"nextCell":{}}]}""") == collab::INVALID_MUTATION);
    assert(sheet_view(doc)[..] == initial[..] && ycrdt::ydoc_clock(doc,43) == 0);
}

fn test_collab_spreadsheet_dense_shape_and_orphan_overlay() {
    var doc = ycrdt::YDoc { .. };
    empty_sheet(doc);
    var lengths: u8[>..] = [];
    // Client 44 sets cellMode to data and appends two array entries [3,2].
    assert(yjs::b64_decode("AQIsACgAKQAIY2VsbE1vZGUBdwRkYXRhCAApBAJ9A30CAA==",lengths));
    assert(ycrdt::ydoc_apply_update_v1(doc,lengths[..],true));
    let edit = """{"type":"spreadsheet-set-cell","sheetId":"sheet-data","row":1,"column":1,"nextCell":{"v":1}}""";
    assert(change_sheet_text(doc,edit) == "");
    assert(change_sheet_text(doc,"""{"type":"spreadsheet-batch-cells","sheetId":"sheet-data","changes":[{"row":1,"column":2,"nextCell":{"v":2}},{"row":4,"column":8,"nextCell":{"v":3}}]}""") == "");
    var state = collab::SheetData { .. };
    let index = ycrdt::map_index(doc,ycrdt::named("aster.office","spreadsheet.sheets"),"sheet-data");
    assert(collab::sheet_data(doc,index,state) == "");
    assert(state.lengths.len == 5 && state.lengths[1] == 3 && state.lengths[2] == 0 && state.lengths[4] == 9);
    let before = sheet_view(doc);
    assert(change_sheet_text(doc,"""{"type":"spreadsheet-set-cell","sheetId":"sheet-data","row":100000,"column":2,"nextCell":{"v":2}}""") == collab::MUTATION_TOO_LARGE);
    assert(sheet_view(doc)[..] == before[..]);
    var peer = ycrdt::YDoc { .. };
    empty_sheet(peer);
    var overlay: u8[>..] = [];
    assert(yjs::b64_decode("AQIsACcAKQAIY2VsbFRleHQBJwAsAAMwOjACAA==",overlay));
    assert(ycrdt::ydoc_apply_update_v1(peer,overlay[..],true));
    var view: u8[>..] = [];
    assert(collab::project_sheet(peer,"aster.office",view) == collab::SHEET_INVALID && view.len == 0);
    assert(change_sheet_text(peer,edit) == collab::SHEET_INVALID);
}

fn sheet_shape(src: const u8[:]) -> bool {
    var nodes: json::Node[>..] = [];
    var bytes: u8[>..] = [];
    let node,err = json::parse(src,nodes,bytes);
    assert(err.len == 0);
    return collab::sheet_parameters(node);
}

fn test_collab_spreadsheet_rpc_shape_is_distinct_from_cell_validation() {
    assert(sheet_shape("""{"type":"spreadsheet-set-cell","sheetId":"S","row":4294967295,"column":0,"nextCell":null}"""));
    assert(sheet_shape("""{"type":"spreadsheet-delete-cell","sheetId":"S","row":0,"column":0,"expectedCell":3}"""));
    assert(!sheet_shape("""{"type":"spreadsheet-delete-cell","sheetId":"S","row":0,"column":0}"""));
    assert(!sheet_shape("""{"type":"spreadsheet-set-cell","sheetId":"S","row":4294967296,"column":0,"nextCell":{}}"""));
    assert(!sheet_shape("""{"type":"spreadsheet-set-cell","sheetId":"S","row":"1","column":0,"nextCell":{}}"""));
    assert(!sheet_shape("""{"type":"spreadsheet-set-cell","sheetId":"S","row":0,"column":0,"nextCell":{},"extra":1}"""));
    assert(!sheet_shape("""{"type":"spreadsheet-batch-cells","sheetId":"S","changes":[{"row":0,"column":0}]}"""));
    assert(sheet_shape("""{"type":"spreadsheet-batch-cells","sheetId":"S","changes":[{"row":0,"column":0,"nextCell":null}]}"""));
}

fn test_collab_spreadsheet_splice_unicode_and_plain_value_replacement() {
    var doc = ycrdt::YDoc { .. };
    empty_sheet(doc);
    let write = """{"type":"spreadsheet-set-cell","sheetId":"sheet-data","row":3,"column":1,"nextCell":{"v":"🌍数据数据","ps":{"value":"保留"}}}""";
    assert(change_sheet_text(doc,write) == "");
    let initial = sheet_view(doc);
    let prefix = """{"type":"spreadsheet-splice","sheetId":"sheet-data","row":3,"column":1,"deleteUtf16":2,"insert":"新数据",""";
    assert(change_sheet_text(doc,str(prefix,"\"indexUtf16\":1,\"expectedSlice\":\"数据\"}")[..]) == collab::RANGE_INVALID);
    assert(change_sheet_text(doc,str(prefix,"\"indexUtf16\":2,\"expectedSlice\":\"值\"}")[..]) == collab::INVALID_MUTATION);
    assert(change_sheet_text(doc,str(prefix,"\"indexUtf16\":2,\"expectedSlice\":\"金额\"}")[..]) == collab::MATCH_CONFLICT);
    assert(sheet_view(doc)[..] == initial[..]);
    assert(change_sheet_text(doc,str(prefix,"\"indexUtf16\":2,\"expectedSlice\":\"数据\"}")[..]) == "");
    let first = sheet_view(doc);
    assert(find(first[..],"🌍新数据数据") >= 0 && find(first[..],"保留") >= 0);
    assert(change_sheet_text(doc,"""{"type":"spreadsheet-splice","sheetId":"sheet-data","row":3,"column":1,"indexUtf16":5,"deleteUtf16":2,"expectedSlice":"数据","insert":"!"}""") == "");
    assert(find(sheet_view(doc)[..],"🌍新数据!") >= 0);
    assert(change_sheet_text(doc,"""{"type":"spreadsheet-set-cell","sheetId":"sheet-data","row":3,"column":1,"expectedCell":{"v":"🌍新数据!","m":"🌍新数据!"},"nextCell":{"v":"新值","m":"新值"}}""") == "");
    assert(find(sheet_view(doc)[..],"新值") >= 0);
    assert(change_sheet_text(doc,"""{"type":"spreadsheet-set-cell","sheetId":"sheet-data","row":3,"column":1,"expectedCell":{"v":"新值","m":"新值"},"nextCell":{"v":12,"m":"12"}}""") == "");
    let final = sheet_view(doc);
    assert(find(final[..],"新值") < 0 && find(final[..],"保留") >= 0);
    assert(change_sheet_text(doc,str(prefix,"\"indexUtf16\":0,\"expectedSlice\":\"12\"}")[..]) == collab::MATCH_CONFLICT);
}

fn table_fixture(name: const u8[:], style: const u8[:]) -> u8[>..] {
    return str("""{"id":"table-sales","name":""",name,
               ""","range":{"row":[1,4],"column":[2,3]},"columns":[{"name":"金额"},{"name":"Qty"}],"filters":[],"headerRow":true,"totalsRow":false,"style":""",
               style,""","showFirstColumn":false,"showLastColumn":false,"showRowStripes":false,"showColumnStripes":false}""");
}

fn test_collab_spreadsheet_table_lifecycle_claims_and_conflicts() {
    var doc = ycrdt::YDoc { .. };
    empty_sheet(doc);
    let style = """{"family":"none"}""";
    let a = table_fixture("\"Sales\"",style);
    let b = table_fixture("\"销售\"",style);
    let create = str("""{"type":"spreadsheet-create-table","sheetId":"sheet-data","table":""",a[..],"}");
    let update = str("""{"type":"spreadsheet-update-table","sheetId":"sheet-data","tableId":"table-sales","expectedTable":""",a[..],",\"nextTable\":",b[..],"}");
    let remove = str("""{"type":"spreadsheet-delete-table","sheetId":"sheet-data","tableId":"table-sales","expectedTable":""",b[..],"}");
    assert(change_sheet_text(doc,create[..]) == "");
    let count = doc.items.len;
    assert(change_sheet_text(doc,create[..]) == "" && doc.items.len == count);
    assert(change_sheet_text(doc,remove[..]) == collab::MATCH_CONFLICT);
    assert(change_sheet_text(doc,update[..]) == "");
    assert(change_sheet_text(doc,update[..]) == collab::MATCH_CONFLICT);
    assert(change_sheet_text(doc,remove[..]) == "");
    let different = str("""{"type":"spreadsheet-create-table","sheetId":"sheet-data","table":""",b[..],"}");
    assert(change_sheet_text(doc,different[..]) == collab::INVALID_MUTATION);
    assert(change_sheet_text(doc,create[..]) == "");
    let table_map = ycrdt::map_index(doc,ycrdt::child(doc.items[0]),"tables");
    assert(table_map >= 0);
    let record = ycrdt::map_index(doc,ycrdt::child(doc.items[table_map]),"table-sales");
    assert(record >= 0);
    var payload: u8[>..] = [];
    assert(collab::table_flat_record(doc,ycrdt::child(doc.items[record]),payload));
    assert(find(payload[..],"Sales") >= 0 && find(payload[..],"金额") >= 0);
}

fn test_collab_spreadsheet_table_rejects_styles_and_formula_dependencies() {
    var doc = ycrdt::YDoc { .. };
    empty_sheet(doc);
    let mode = """{"family":"none"}""";
    let table = table_fixture("\"Sales\"",mode);
    let styled = table_fixture("\"Sales\"","""{"family":"medium","number":2}""");
    let bad_name = table_fixture("\"A1\"",mode);
    let prefix = """{"type":"spreadsheet-create-table","sheetId":"sheet-data","table":""";
    assert(change_sheet_text(doc,str(prefix,styled[..],"}")[..]) == collab::INVALID_MUTATION);
    assert(change_sheet_text(doc,str(prefix,bad_name[..],"}")[..]) == collab::INVALID_MUTATION);
    assert(change_sheet_text(doc,str(prefix,table[..],"}")[..]) == "");
    assert(change_sheet_text(doc,"""{"type":"spreadsheet-set-cell","sheetId":"sheet-data","row":0,"column":0,"nextCell":{"v":0,"m":"0","f":"=SUM(Sales[金额])"}}""") == "");
    let before = doc.items.len;
    let remove = str("""{"type":"spreadsheet-delete-table","sheetId":"sheet-data","tableId":"table-sales","expectedTable":""",table[..],"}");
    assert(change_sheet_text(doc,remove[..]) == collab::INVALID_MUTATION);
    assert(doc.items.len == before && doc.deletes.len == 0);
    assert(find(sheet_view(doc)[..],"=SUM(Sales[金额])") >= 0);
}

fn test_collab_spreadsheet_shift_sort_and_optimistic_guards() {
    var doc = ycrdt::YDoc { .. };
    empty_sheet(doc);
    assert(change_sheet_text(doc,"""{"type":"spreadsheet-batch-cells","sheetId":"sheet-data","changes":[{"row":1,"column":0,"nextCell":{"v":"A","ct":{"t":"s"}}},{"row":2,"column":0,"nextCell":{"v":2}},{"row":2,"column":4,"nextCell":{"v":3}}]}""") == "");
    let before = sheet_view(doc);
    assert(change_sheet_text(doc,"""{"type":"spreadsheet-insert-rows","sheetId":"sheet-data","at":1,"count":1}""") == "");
    let shifted = sheet_view(doc);
    assert(find(shifted[..],""""row":2,"column":0,"cell":{"ct":{"t":"s"},"v":"A"}""") >= 0);
    assert(find(shifted[..],""""row":3,"column":0,"cell":{"v":2}""") >= 0);
    assert(change_sheet_text(doc,"""{"type":"spreadsheet-delete-rows","sheetId":"sheet-data","at":1,"count":1}""") == "");
    assert(sheet_view(doc)[..] == before[..]);
    let sort_rows = """{"type":"spreadsheet-sort-rows","sheetId":"sheet-data","row":1,"column":0,"rowCount":2,"columnCount":2,"sourceRows":[1,0],"expectedCells":[{"v":"A","ct":{"t":"s"}},null,{"v":2},null]}""";
    assert(change_sheet_text(doc,sort_rows) == "");
    let after = sheet_view(doc);
    assert(find(after[..],""""row":1,"column":0,"cell":{"v":2}""") >= 0);
    assert(find(after[..],""""row":2,"column":4,"cell":{"v":3}""") >= 0);
    assert(change_sheet_text(doc,sort_rows) == collab::MATCH_CONFLICT);
    assert(change_sheet_text(doc,"""{"type":"spreadsheet-sort-rows","sheetId":"sheet-data","row":1,"column":0,"rowCount":2,"columnCount":1,"sourceRows":[1,1],"expectedCells":[null,null]}""") == collab::INVALID_MUTATION);
    assert(change_sheet_text(doc,"""{"type":"spreadsheet-insert-columns","sheetId":"sheet-data","at":16383,"count":2}""") == collab::MUTATION_TOO_LARGE);
    assert(sheet_view(doc)[..] == after[..]);
}

fn test_collab_spreadsheet_dense_layout() {
    var doc = ycrdt::YDoc { .. };
    empty_sheet(doc);
    var lengths: u8[>..] = [];
    assert(yjs::b64_decode("AQIsACgAKQAIY2VsbE1vZGUBdwRkYXRhCAApBAJ9A30CAA==",lengths));
    assert(ycrdt::ydoc_apply_update_v1(doc,lengths[..],true));
    assert(change_sheet_text(doc,"""{"type":"spreadsheet-set-cell","sheetId":"sheet-data","row":1,"column":1,"nextCell":{"v":10}}""") == "");
    assert(change_sheet_text(doc,"""{"type":"spreadsheet-insert-rows","sheetId":"sheet-data","at":1,"count":1}""") == "");
    assert(change_sheet_text(doc,"""{"type":"spreadsheet-insert-columns","sheetId":"sheet-data","at":1,"count":3}""") == "");
    var state = collab::SheetData { .. };
    let index = ycrdt::map_index(doc,ycrdt::named("aster.office","spreadsheet.sheets"),"sheet-data");
    assert(collab::sheet_data(doc,index,state) == "");
    assert(state.lengths.len == 3 && state.lengths[0] == 6 && state.lengths[1] == 0 && state.lengths[2] == 5);
    assert(change_sheet_text(doc,"""{"type":"spreadsheet-sort-rows","sheetId":"sheet-data","row":1,"column":4,"rowCount":2,"columnCount":1,"sourceRows":[1,0],"expectedCells":[null,{"v":10}]}""") == "");
    assert(change_sheet_text(doc,"""{"type":"spreadsheet-delete-columns","sheetId":"sheet-data","at":2,"count":1}""") == "");
    var after = collab::SheetData { .. };
    assert(collab::sheet_data(doc,ycrdt::map_index(doc,ycrdt::named("aster.office","spreadsheet.sheets"),"sheet-data"),after) == "");
    assert(after.lengths.len == 3 && after.lengths[0] == 5 && after.lengths[1] == 4 && after.lengths[2] == 0);
    assert(after.cells.len == 1 && after.cells[0].pos == collab::SHEET_COLS+3);
}

fn test_collab_spreadsheet_axis_moves_text_and_guards_dependencies() {
    var doc = ycrdt::YDoc { .. };
    empty_sheet(doc);
    assert(change_sheet_text(doc,"""{"type":"spreadsheet-set-cell","sheetId":"sheet-data","row":1,"column":0,"nextCell":{"v":"A"}}""") == "");
    assert(change_sheet_text(doc,"""{"type":"spreadsheet-splice","sheetId":"sheet-data","row":1,"column":0,"indexUtf16":0,"deleteUtf16":1,"expectedSlice":"A","insert":"🌍"}""") == "");
    let shift = """{"type":"spreadsheet-insert-columns","sheetId":"sheet-data","at":0,"count":2}""";
    assert(change_sheet_text(doc,shift) == "");
    assert(change_sheet_text(doc,"""{"type":"spreadsheet-splice","sheetId":"sheet-data","row":1,"column":2,"indexUtf16":2,"deleteUtf16":0,"expectedSlice":"","insert":"B"}""") == "");
    let view = sheet_view(doc);
    assert(find(view[..],""""row":1,"column":2,"cell":{"m":"🌍B","v":"🌍B"}""") >= 0);
    assert(change_sheet_text(doc,"""{"type":"spreadsheet-set-cell","sheetId":"sheet-data","row":1,"column":1,"nextCell":{"f":"=C2","v":"🌍B","m":"🌍B"}}""") == "");
    let before = sheet_view(doc);
    assert(change_sheet_text(doc,shift) == collab::INVALID_MUTATION);
    assert(sheet_view(doc)[..] == before[..]);
}
