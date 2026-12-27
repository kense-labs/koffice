import std;
import json;
import koffice_collab;

fn test_presentation_claim_json() {
    let raw = "{\"z\":1.0,\"🌟\":12.5,\"\":true,\"a\":[null,1e-7,1e-6,1e20,1e21,-0.0]}";
    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let node,err = json::parse(raw,nodes,buf);
    assert(err.len == 0);
    var out: u8[>..] = [];
    assert(collab::scene_canonical(node,out));
    assert(out[..] == "{\"a\":[null,1e-7,0.000001,100000000000000000000,1e+21,0],\"z\":1,\"🌟\":12.5,\"\":true}");
}
