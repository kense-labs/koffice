import std;
import json;
import koffice_collab;

fn any_roundtrip(src: const u8[:], expected: const u8[:]) {
    var nodes: json::Node[>..] = [];
    var buffer: u8[>..] = [];
    let root,err = json::parse(src,nodes,buffer);
    assert(err.len == 0);
    var wire: u8[>..] = [];
    wire.push(10);
    assert(yjs::write_any(root,wire));
    assert(wire[1..] == expected);
    wire.push(42);
    var out: u8[>..] = [];
    out.push(32);
    var pos = 1;
    assert(yjs::read_any(wire[..],pos,out));
    assert(pos == wire.len-1 && wire[pos] == 42 && out[0] == 32);
    assert(out[1..] == src);
}

fn test_yjs_any_json_vectors() {
    // Real Any payloads from Aster's edited and batched spreadsheet updates.
    let small: u8[5] = [124,65,72,0,0];
    let full: u8[9] = [123,63,243,174,20,122,225,71,174];
    let signed: u8[3] = [125,251,1];
    let array: u8[11] = [117,4,125,1,120,126,119,3,97,98,99];
    any_roundtrip("12.5",small[..]);
    any_roundtrip("1.23",full[..]);
    any_roundtrip("-123",signed[..]);
    any_roundtrip("[1,true,null,\"abc\"]",array[..]);
}

// lib0@0.2.117 encoding.writeAny output. A key can be reused in another map.
fn test_yjs_any_nested_maps_and_numbers() {
    let nested: u8[43] = [118,3,6,230,160,183,229,188,143,117,2,118,2,1,97,119,6,9,10,240,159,140,159,
        1,98,124,65,72,0,0,121,1,110,125,251,1,1,115,119,3,65,0,66];
    let pair: u8[18] = [118,2,1,97,118,1,1,98,125,1,1,99,118,1,1,98,125,2];
    let large: u8[9] = [123,126,55,228,60,136,0,117,156];
    let tiny: u8[9] = [123,0,0,0,0,0,0,0,1];
    let limits: u8[20] = [117,2,125,191,255,255,255,255,255,255,31,125,255,255,255,255,255,255,255,31];
    let boundaries: u8[16] = [117,5,125,0,125,63,125,128,1,125,192,1,125,192,128,1];
    let signed_zero: u8[2] = [125,64];
    any_roundtrip("{\"样式\":[{\"a\":\"\\t\\n🌟\",\"b\":12.5},false],\"n\":-123,\"s\":\"A\\u0000B\"}",nested[..]);
    any_roundtrip("{\"a\":{\"b\":1},\"c\":{\"b\":2}}",pair[..]);
    any_roundtrip("1e300",large[..]);
    any_roundtrip("5e-324",tiny[..]);
    any_roundtrip("[9007199254740991,-9007199254740991]",limits[..]);
    any_roundtrip("[0,63,64,-64,-8192]",boundaries[..]);
    any_roundtrip("-0.0",signed_zero[..]);
}

fn reject_any_bytes(raw: const u8[:]) {
    var out = str("prefix");
    var pos = 0;
    assert(!yjs::read_any(raw,pos,out));
    assert(out[..] == "prefix" && pos == 0);
}

fn reject_any_json(input: const u8[:]) {
    var nodes: json::Node[>..] = [];
    var scratch: u8[>..] = [];
    let root,err = json::parse(input,nodes,scratch);
    assert(err.len == 0);
    var out = str("prefix");
    assert(!yjs::write_any(root,out));
    assert(out[..] == "prefix");
}

fn test_yjs_any_reject_lossy_or_partial_values() {
    let nested: u8[11] = [118,1,1,97,117,1,124,65,72,0,0];
    for i in nested.len { reject_any_bytes(nested[..i]); }
    let nan: u8[5] = [124,127,192,0,0];
    let inf: u8[9] = [123,255,240,0,0,0,0,0,0];
    let invalid: u8[5] = [119,3,237,160,128];
    let key: u8[5] = [118,1,1,255,126];
    let duplicate: u8[8] = [118,2,1,97,120,1,97,121];
    let overflow: u8[9] = [125,128,128,128,128,128,128,128,32];
    let broken: u8[5] = [117,255,255,255,7];
    reject_any_bytes(nan[..]);
    reject_any_bytes(inf[..]);
    reject_any_bytes(invalid[..]);
    reject_any_bytes(key[..]);
    reject_any_bytes(duplicate[..]);
    reject_any_bytes(overflow[..]);
    reject_any_bytes(broken[..]);
    for tag in [116,122,127] {
        let unknown: u8[1] = [tag as u8];
        reject_any_bytes(unknown[..]);
    }
    assert(!yjs::any_string_fits("\x01",5) && yjs::any_string_fits("\x01",6));
    assert(yjs::any_string_fits("q\n",3) && !yjs::any_string_fits("q\n",2));
    reject_any_json("[9007199254740992]");
    reject_any_json("{\"a\":0,\"\\u0061\":1}");
    var wire: u8[>..] = [];
    var input: u8[>..] = [];
    for _ in 65 { wire.push(117); wire.push(1); input.push('['); }
    wire.push(126);
    input.append("null");
    for _ in 65 { input.push(']'); }
    reject_any_bytes(wire[..]);
    reject_any_json(input[..]);
}
