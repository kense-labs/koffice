// Legacy unversioned requests and the original MCP server used short action
// names and flat replacements. Normalize their wire shape before invoking
// the same typed transaction used by versioned files.
namespace office_cli;
import std;
import json;
import koffice_docx;
import koffice_opc;
import .batch;

fn batch_legacy_action(op: json::Node&) -> const u8[:], const u8[:] {
    let key = if json::member(op,"operation") { "operation" } else if json::member(op,"type") { "type" } else { "command" };
    let cmd = office_dump::string(op,key);
    if cmd == "addParagraph" || (cmd == "add-paragraph" && (key != "operation" || !json::member(op,"parent"))) {
        return "add-paragraph",key;
    }
    if cmd == "addSlide" || (cmd == "add-slide" && (key != "operation" || !json::member(op,"parent") || !json::member(op,"title"))) {
        return "add-slide",key;
    }
    if cmd == "setNumber" || cmd == "set-number" { return "set-cell-value",key; }
    if cmd == "setText" || (cmd == "set-text" && key != "operation") { return "set-text",key; }
    if cmd == "replaceText" || (cmd == "replace-text" && !json::member(op,"replacement")) { return "replace-text",key; }
    if cmd == "removeNode" || (cmd == "remove" && key != "operation") { return "remove",key; }
    if cmd == "swapNodes" || (cmd == "swap" && key != "operation") { return "swap",key; }
    return "","";
}

fn normalize_batch_op(op: json::Node&, cmd: const u8[:], key: const u8[:], out: u8[>..]&) -> bool {
    format(out,"{\"operation\":\"",cmd,"\"");
    if cmd == "set-cell-value" {
        // Exactly three distinct fields: discriminator, path and value.
        match op.val { Obj obj => { if obj.count != 3 { return false; } }, _ => { return false; }, }
        let target,ok = json::as_string(json::member(op,"path"));
        if !ok { return false; }
        let value = json::member(op,"value");
        guard value else { return false; }
        var number: u8[>..] = [];
        match value.val {
            Int v => { format(number,v.v); },
            Num v => { json::format_number(number,v.v); },
            Str v => { number.append(v.s); },
            _ => { return false; },
        }
        office_dump::field(out,"path",target);
        out.append(",\"value\":{\"type\":\"number\",\"value\":");
        json::format_string(out,number[..]);
        out.push('}');
    } else if cmd == "replace-text" {
        if !office_dump::object(op,str(key," path find replace")[..]) ||
           !json::member(op,"find") || !json::member(op,"replace") { return false; }
        let target = office_dump::string(op,"path");
        office_dump::field(out,"path",if target.len > 0 { target } else { "/" });
        out.append(",\"replacement\":{\"mode\":\"literal\"");
        office_dump::field(out,"find",office_dump::string(op,"find"));
        office_dump::field(out,"replace",office_dump::string(op,"replace"));
        out.push('}');
    } else {
        let allowed = if cmd == "add-paragraph" { " parent text" } else if cmd == "add-slide" { " parent title" }
                      else if cmd == "set-text" { " path text" } else if cmd == "remove" { " path" } else { " path with" };
        if !office_dump::object(op,str(key,allowed)[..]) { return false; }
        json::each(op) { field =>
            if field.key != key { office_dump::field(out,field.key,office_dump::string(op,field.key)); }
        }
        if cmd == "add-slide" {
            if !json::member(op,"parent") { office_dump::field(out,"parent","/"); }
            if !json::member(op,"title") { office_dump::field(out,"title",""); }
        } else if cmd == "add-paragraph" && !json::member(op,"parent") {
            office_dump::field(out,"parent","/body");
        }
    }
    out.push('}');
    return true;
}

fn apply_compatible_batch(book: opc::Book&, ops: json::Node?, raw: const u8[:], result: office_batch::Result&, mcp: bool) -> const u8[:] {
    guard ops else { return office_dump::INVALID; }
    let count = office_dump::array_size(ops);
    if raw.len == 0 || count < 0 { return office_dump::INVALID; }
    if raw.len > office_dump::MAX_BYTES || count > 4096 { return office_batch::apply(book,ops,raw.len,result,mcp); }
    var legacy = false;
    json::each(ops) { op =>
        let cmd,_ = batch_legacy_action(op);
        if cmd.len > 0 { legacy = true; }
    }
    result.legacy = legacy;
    if !legacy { return office_batch::apply(book,ops,raw.len,result,mcp); }

    // Preserve canonical members byte for byte in a mixed request.
    var reader = json::reader(raw);
    var item = ops.first;
    var normalized = str("[");
    var index = 0;
    json::each_element(reader) {
        guard item else { return office_dump::INVALID; }
        let start = reader.pos;
        json::skip(reader);
        if index > 0 { normalized.push(','); }
        let cmd,key = batch_legacy_action(item);
        if cmd.len == 0 { normalized.append(raw[start..reader.pos]); }
        else if !normalize_batch_op(item,cmd,key,normalized) { return office_batch::failure(result,index,cmd,office_dump::INVALID); }
        if normalized.len > office_dump::MAX_BYTES { return "use.office.batch_input_too_large"; }
        item .= item.next;
        index++;
    }
    if !json::finish(reader) || index != count { return office_dump::INVALID; }
    normalized.push(']');
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let parsed,issue = json::parse(normalized[..],nodes,decoded);
    if issue.len > 0 { return office_dump::INVALID; }
    return office_batch::apply(book,parsed,max(raw.len,normalized.len),result,mcp);
}
