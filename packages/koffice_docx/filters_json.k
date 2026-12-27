// Decode the strict --filter JSON schema. Domain limits and duplicate checks
// apply to the complete set of columns, after the range is known.
namespace ooxml;
import std;
import json;
import text.unicode;

fn append_filter_json(src: const u8[:], filter: AutoFilter&) -> const u8[:] {
    if !unicode::valid_utf8(src) { return FILTER_USAGE; }
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let root,err = json::parse(src,nodes,decoded);
    if err.len > 0 { return FILTER_USAGE; }
    guard root else { return FILTER_USAGE; }
    return append_filter_node(root,filter);
}

fn append_filter_node(root: json::Node&, filter: AutoFilter&) -> const u8[:] {
    match root.val {
        Obj obj => { if obj.count != 2 { return FILTER_USAGE; } },
        _ => { return FILTER_USAGE; },
    }
    let id,ok = json::as_i64(json::member(root,"column"));
    if !ok || id < 0 || id > 4294967295 { return FILTER_USAGE; }
    let criteria = json::member(root,"criteria");
    guard criteria else { return FILTER_USAGE; }
    var fields = 0;
    match criteria.val {
        Obj obj => { fields = obj.count; },
        _ => { return FILTER_USAGE; },
    }
    let kind,typed = json::as_string(json::member(criteria,"type"));
    if !typed || kind.len > 24 { return FILTER_USAGE; }
    var col = FilterColumn { column: id, .. };
    col.kind.append(kind);
    if kind == "values" {
        let values = json::member(criteria,"values");
        guard values else { return FILTER_USAGE; }
        match values.val { Arr => {}, _ => { return FILTER_USAGE; }, }
        if fields == 3 {
            let blanks,present = json::as_bool(json::member(criteria,"includeBlanks"));
            if !present { return FILTER_USAGE; }
            col.blanks = blanks;
        } else if fields != 2 { return FILTER_USAGE; }
        json::each(values) { item =>
            let _,valid = json::as_string(item);
            if !valid { return FILTER_USAGE; }
        }
        json::each(values) { item =>
            let value,_ = json::as_string(item);
            push_filter_value(filter,col,value);
        }
    } else if filter_comparison(kind) {
        let value,present = json::as_string(json::member(criteria,"value"));
        if !present || fields != 2 { return FILTER_USAGE; }
        push_filter_value(filter,col,value);
    } else if kind == "between" || kind == "not-between" {
        let lower,left = json::as_string(json::member(criteria,"lower"));
        let upper,right = json::as_string(json::member(criteria,"upper"));
        if !left || !right || fields != 3 { return FILTER_USAGE; }
        push_filter_value(filter,col,lower);
        push_filter_value(filter,col,upper);
    } else if kind == "top" || kind == "bottom" || kind == "top-percent" || kind == "bottom-percent" {
        let percent = ends_with(kind,"-percent");
        let amount,present = json::as_i64(json::member(criteria,if percent { "percent" } else { "count" }));
        if fields != 2 || !present || amount < 0 || amount > (if percent { 255 } else { 65535 }) { return FILTER_USAGE; }
        col.amount = amount;
    } else if kind == "dynamic" {
        let name,present = json::as_string(json::member(criteria,"kind"));
        if fields != 2 || !present || !filter_dynamic(name,col,false) { return FILTER_USAGE; }
    } else if (kind != "blanks" && kind != "non-blanks") || fields != 1 { return FILTER_USAGE; }
    filter.columns.push(col);
    return "";
}
