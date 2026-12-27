namespace collab;
import std;
import json;
import .replica_value;

fn scene_canonical(node: json::Node?, out: u8[>..]&) -> bool {
    return json_canonical(node,out);
}
