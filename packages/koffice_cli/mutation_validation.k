// Interpret only the schema constructs emitted by mutation_schema. The
// caller owns both parse trees and reuses one description for the batch.
namespace mutation_schema;
import std;
import json;

fn valid(op: json::Node&, mcp: bool, schema: json::Node&) -> bool {
    let defs = json::member(schema,"definitions");
    guard defs else { return false; }
    let action,_ = json::as_string(json::member(op,"operation"));
    if action.len == 0 { return false; }
    return conforms(op,json::member(defs,"OfficeMutation"),defs,mcp && action == "replace-placeholder");
}

recursive fn conforms(value: json::Node&, spec: json::Node?, defs: json::Node&, aliases: bool) -> bool {
    guard spec else { return false; }
    let ref_name,link = json::as_string(json::member(spec,"$ref"));
    if link {
        let prefix = "#/definitions/";
        if !starts_with(ref_name,prefix) { return false; }
        return conforms(value,json::member(defs,ref_name[prefix.len..]),defs,false);
    }
    let options = json::member(spec,"oneOf");
    if options {
        // Every variant emitted by variant() has a distinct discriminator.
        json::each(options) { option =>
            let props = json::member(option,"properties");
            guard props else { return false; }
            json::each(props) { field =>
                let tag,found = json::as_string(json::member(field,"const"));
                if found {
                    let actual,ok = json::as_string(json::member(value,field.key));
                    if !ok { return false; }
                    if tag == actual { return conforms(value,option,defs,aliases); }
                }
            }
        }
        return false;
    }
    let kind,_ = json::as_string(json::member(spec,"type"));
    if kind == "integer" {
        let n,ok = json::as_i64(value);
        let lo,lower = json::as_i64(json::member(spec,"minimum"));
        let hi,upper = json::as_i64(json::member(spec,"maximum"));
        return ok && (!lower || n >= lo) && (!upper || n <= hi);
    }
    if kind == "boolean" {
        let _,ok = json::as_bool(value);
        return ok;
    }
    if kind == "string" {
        let text,ok = json::as_string(value);
        if !ok { return false; }
        let literal,fixed = json::as_string(json::member(spec,"const"));
        if fixed { return text == literal; }
        let choices = json::member(spec,"enum");
        guard choices else { return true; }
        json::each(choices) { choice =>
            let s,found = json::as_string(choice);
            if found && s == text { return true; }
        }
        return false;
    }
    if kind == "array" {
        match value.val { Arr => {}, _ => { return false; }, }
        let items = json::member(spec,"items");
        json::each(value) { element =>
            if !conforms(element,items,defs,false) { return false; }
        }
        return true;
    }
    if kind != "object" { return false; }
    match value.val { Obj obj => { if obj.count > 63 { return false; } }, _ => { return false; }, }
    let properties = json::member(spec,"properties");
    guard properties else { return false; }
    var seen = 0;
    var replaced = false;
    json::each(value) { member =>
        let alias = aliases && (member.key == "value" || member.key == "with");
        let key = if alias { "replace" } else { member.key };
        var index = 0;
        var matched = false;
        json::each(properties) { field =>
            if key == field.key {
                let mask = 1 << index;
                if (seen & mask) != 0 || !conforms(member,field,defs,false) { return false; }
                seen |= mask;
                if key == "replace" { replaced = true; }
                matched = true;
            }
            index++;
        }
        if !matched { return false; }
    }
    let required = json::member(spec,"required");
    if required {
        json::each(required) { item =>
            let key,_ = json::as_string(item);
            if !(aliases && key == "replace" && replaced) && !json::member(value,key) { return false; }
        }
    }
    return true;
}
