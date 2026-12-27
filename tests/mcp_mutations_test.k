import std;
import json;
import koffice_cli;

fn check_batch_item(input: const u8[:], mcp: bool, expected: bool) {
    var spec: u8[>..] = [];
    mutation_schema::describe(mcp,spec);
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let schema,issue = json::parse(spec[..],nodes,decoded);
    assert(issue.len == 0);
    guard schema else { assert(false); return; }
    var payload: json::Node[>..] = [];
    var decoded_input: u8[>..] = [];
    let value,error = json::parse(input,payload,decoded_input);
    assert(error.len == 0);
    guard value else { assert(false); return; }
    assert(mutation_schema::valid(value,mcp,schema) == expected);
}

fn test_mcp_nested_batch_validation() {
    check_batch_item("""{"operation":"set-cell-value","path":"/Sheet1/A1","value":{"type":"boolean","value":true}}""",true,true);
    check_batch_item("""{"operation":"set-cell-value","path":"/Sheet1/A1","value":{"type":"boolean","value":1}}""",true,false);
    check_batch_item("""{"operation":"set-cell-value","path":"/Sheet1/A1","value":{"type":"text"}}""",true,false);
    check_batch_item("""{"operation":"set-cell-value","path":"/Sheet1/A1","value":{"type":"formula","value":"0","expression":"SUM(A1)"}}""",true,false);
    check_batch_item("""{"operation":"set-cell-value","path":"/Sheet1/A1","value":{"type":"text","value":"0","value":"1"}}""",true,false);
    check_batch_item("""{"operation":"set-text-format","path":"/body/p[1]","format":{"alignment":"bad"}}""",false,false);
    check_batch_item("""{"operation":"set-text-format","path":"/body/p[1]","format":{"textColor":{"red":256,"green":0,"blue":0}}}""",false,false);
    check_batch_item("""{"operation":"move","path":"/body/p[1]","position":{"kind":"index","index":0,"path":"x"}}""",false,false);
    check_batch_item("""{"operation":"sort-spreadsheet-range","path":"/Sheet1/A1:B3","sort":{"keys":[{"column":"A","direction":"descending"}]}}""",false,true);
    check_batch_item("""{"operation":"sort-spreadsheet-range","path":"/Sheet1/A1:B3","sort":{"keys":[{"column":"A","direction":"desc"}]}}""",false,false);
}

fn test_mcp_batch_distinct_transport_fields() {
    let alias = """{"operation":"replace-placeholder","key":"k","with":"ok"}""";
    check_batch_item(alias,true,true);
    check_batch_item(alias,false,false);
    check_batch_item("""{"operation":"replace-placeholder","key":"k","value":"ok","replace":"also"}""",true,false);
    let image = """{"operation":"add-image","parent":"/body","image":{"dataBase64":"MA=="}}""";
    check_batch_item(image,true,true);
    check_batch_item(image,false,false);
    let cli_image = """{"operation":"add-image","parent":"/body","image":{"format":"png","data":"MA=="}}""";
    check_batch_item(cli_image,false,true);
    check_batch_item(cli_image,true,false);
}
