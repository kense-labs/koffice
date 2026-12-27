// The same field declarations drive tools/list and tools/call. Mutations
// are validated by the editor after checking the transport envelope.
namespace office_cli;
import std;
import json;
import koffice_docx;
import koffice_collab;
import .mutation_schema;

struct McpTool {
    name: const u8[:],
    description: const u8[:],
    required: const u8[:] = "",
    strings: const u8[:] = "",
    flags: const u8[:] = "",
    integers: const u8[:] = "",
    nested: const u8[:] = "",
    read_only: bool = false,
    destructive: bool = false,
    idempotent: bool = false,
}

fn declare_mcp_tools(tools: McpTool[>..]&) {
    tools.push(McpTool { name:"office_validate",description:"Validate a local OOXML, Markdown or PDF document.",
                         strings:"file",required:"file",read_only:true,.. });
    tools.push(McpTool { name:"office_create",description:"Create a new .docx, .xlsx or .pptx file and open it for editing.",
                         strings:"session file",required:"session file",.. });
    tools.push(McpTool { name:"office_open",description:"Open an existing OOXML file. Set readOnly to prevent edits and saves.",
                         strings:"session file",flags:"readOnly",required:"session file",idempotent:true,.. });
    tools.push(McpTool { name:"office_list",description:"List open sessions and their unsaved changes.",read_only:true,.. });
    tools.push(McpTool { name:"office_get",description:"Read a semantic node. Omit path for the document root.",
                         strings:"session path",integers:"depth",required:"session",read_only:true,.. });
    tools.push(McpTool { name:"office_query",description:"Select semantic nodes in an open session.",
                         strings:"session selector",integers:"limit",required:"session selector",read_only:true,.. });
    tools.push(McpTool { name:"office_find",description:"Find text under path (default /). Choose literal or regex explicitly.",
                         strings:"session path find mode",integers:"limit",required:"session find mode",read_only:true,.. });
    tools.push(McpTool { name:"office_view",description:"Preview a session. Limit applies to annotated and issues. Screenshot writes a local PNG to a new output path.",
                         strings:"session view issueType output",integers:"limit timeoutMs",required:"session view",.. });
    tools.push(McpTool { name:"office_raw_xml",description:"Inspect one XML part of an open OOXML document.",
                         strings:"session part",required:"session part",read_only:true,.. });
    tools.push(McpTool { name:"office_apply_batch",description:"Apply ordered mutations atomically in memory. Use office_save to persist them.",
                         strings:"session",nested:"mutations",required:"session mutations",.. });
    tools.push(McpTool { name:"office_merge_template",description:"Replace {{key}} tokens from a data object in a separate document. Set overwrite to true to replace an existing output. The template itself cannot be the output.",
                         strings:"session output",flags:"overwrite",nested:"data",required:"session output data",destructive:true,.. });
    tools.push(McpTool { name:"office_save",description:"Omit output to save in place. An explicit output must have the same document type and requires overwrite set to true if it exists. Saving the current file always checks its revision.",
                         strings:"session output",flags:"overwrite",required:"session",destructive:true,.. });
    tools.push(McpTool { name:"office_close",description:"Close the session. Unsaved edits require explicit discard.",
                         strings:"session",flags:"discard",required:"session",destructive:true,idempotent:true,.. });
    tools.push(McpTool { name:"office_collaboration_create",description:"Create a local replica or join from a Yjs v1 update.",
                         strings:"store artifactId kind actorId actorKind operationId mode namespace initialUpdateBase64",
                         integers:"clientId",required:"store artifactId kind actorId operationId",idempotent:true,.. });
    tools.push(McpTool { name:"office_collaboration_inspect",description:"Inspect a replica manifest and state vector.",
                         strings:"store",required:"store",read_only:true,.. });
    tools.push(McpTool { name:"office_collaboration_read",description:"Read replica text or request projection for typed content, addresses and the canonical state vector.",
                         strings:"store",flags:"projection",required:"store",read_only:true,.. });
    tools.push(McpTool { name:"office_collaboration_find",description:"Find literal matches using UTF-16 offsets.",
                         strings:"store find",integers:"limit",required:"store find",read_only:true,.. });
    tools.push(McpTool { name:"office_collaboration_diff",description:"Get a Yjs v1 update relative to a peer state vector.",
                         strings:"store stateVectorBase64",required:"store",read_only:true,.. });
    tools.push(McpTool { name:"office_collaboration_apply",description:"Merge a Yjs v1 update with an optional state vector precondition.",
                         strings:"store operationId actorId mode artifactId kind updateBase64 ifStateVectorBase64",
                         required:"store operationId actorId mode artifactId kind updateBase64",idempotent:true,.. });
    tools.push(McpTool { name:"office_collaboration_mutate",description:"Change replica content using a typed mutation and a unique operation ID.",
                         strings:"store operationId actorId mode artifactId kind ifStateVectorBase64",nested:"mutation",
                         required:"store operationId actorId mode artifactId kind mutation",idempotent:true,.. });
    tools.push(McpTool { name:"office_collaboration_events",description:"Read from a sequence cursor, defaulting to the present. Compacted history returns a reset snapshot.",
                         strings:"store",integers:"afterSequence limit",flags:"includeUpdates",required:"store",read_only:true,.. });
    tools.push(McpTool { name:"office_collaboration_checkpoint",description:"Persist a checkpoint or leave the replica.",
                         strings:"store operationId actorId mode artifactId kind ifStateVectorBase64",flags:"leave",
                         required:"store operationId actorId mode artifactId kind",idempotent:true,.. });
    tools.push(McpTool { name:"office_install_compat",description:"Install or repair the offline native KOffice compatibility provider.",
                         idempotent:true,.. });
}

fn mcp_values(tool: const u8[:], key: const u8[:]) -> const u8[:] {
    if key == "view" { return "text annotated outline stats issues html svg screenshot"; }
    if key == "issueType" {
        return "format content structure missing_alt_text broken_part_ref formula_not_evaluated formula_ref_missing_sheet formula_eval_error low_contrast";
    }
    if key == "mode" { return if tool == "office_find" { mutation_schema::MATCH_MODES } else { collab::ACCESS_MODES }; }
    if key == "kind" { return collab::ARTIFACT_KINDS; }
    if key == "actorKind" { return "human agent system"; }
    return "";
}

// The native transport deserializes optional strings and integers as
// Option<T>. Defaulted booleans are booleans even when they are optional.
fn mcp_nullable(tool: McpTool, key: const u8[:]) -> bool {
    if key.len == 0 { return false; }
    for name in split(tool.required,' ') { if name == key { return false; } }
    for name in split(tool.strings,' ') { if name == key { return true; } }
    for name in split(tool.integers,' ') { if name == key { return true; } }
    return false;
}

// Remove null options only at the arguments boundary. A repeated key must
// remain an error even when one of its values is null. Nested mutation data
// and raw request bytes retain their original meaning.
fn mcp_omit_nulls(tool: McpTool, args: json::Node?) -> bool {
    guard args else { return true; }
    var count = 0;
    match args.val { Obj obj => { count = obj.count; }, _ => { return false; }, }
    if count > 63 { return false; }
    var previous: json::Node? = null;
    var field = args.first;
    while field {
        var omit = false;
        match field.val { Null => { omit = mcp_nullable(tool,field.key); }, _ => {}, }
        if omit {
            var other = args.first;
            var seen = 0;
            while other {
                if other.key == field.key { seen++; }
                other .= other.next;
            }
            if seen > 1 { return false; }
            if previous { previous.next .= field.next; } else { args.first .= field.next; }
            count--;
        } else { previous .= field; }
        field .= field.next;
    }
    args.val = json::Value.Obj { count: count };
    return true;
}

fn mcp_number_schema(tool: const u8[:], key: const u8[:], nullable: bool, out: u8[>..]&) {
    out.append(if nullable { "{\"type\":[\"integer\",\"null\"]" } else { "{\"type\":\"integer\"" });
    if key == "limit" {
        let events = tool == "office_collaboration_events";
        let search = tool == "office_find" || tool == "office_collaboration_find";
        let maximum = if events { 256 } else if search { 200 } else { 1000 };
        let fallback = if events { 64 } else if search { 50 } else { 200 };
        format(out,",\"minimum\":1,\"maximum\":",maximum,",\"default\":",fallback,"}");
    } else if key == "depth" { out.append(",\"minimum\":0,\"maximum\":64,\"default\":1}"); }
    else if key == "timeoutMs" { out.append(",\"minimum\":1,\"maximum\":120000}"); }
    else if key == "clientId" { format(out,",\"minimum\":1,\"maximum\":",yjs::MAX_CLIENT_ID,"}"); }
    else { out.append(",\"minimum\":0}"); }
}

fn mcp_tools_list_json(tools: const McpTool[:], out: u8[>..]&) {
    out.push('[');
    for tool,i in tools {
        if i > 0 { out.push(','); }
        format(out,"{\"name\":\"",tool.name,"\",\"description\":");
        json::format_string(out,tool.description);
        out.append(",\"inputSchema\":{\"type\":\"object\",\"properties\":{");
        let groups: const u8[:][4] = [tool.strings,tool.flags,tool.integers,tool.nested];
        for keys,g in groups {
            for key in split(keys,' ') {
                if key.len == 0 { continue; }
                mutation_schema::comma(out);
                format(out,"\"",key,"\":");
                let choices = mcp_values(tool.name,key);
                let nullable = mcp_nullable(tool,key);
                if choices.len > 0 {
                    if nullable { out.append("{\"anyOf\":["); }
                    mutation_schema::values(out,choices);
                    if nullable { out.append(",{\"type\":\"null\"}]}"); }
                }
                else if key == "session" { out.append("{\"type\":\"string\",\"pattern\":\"^[A-Za-z0-9_-]+$\",\"maxLength\":128}"); }
                else if g == 0 && nullable { out.append("{\"type\":[\"string\",\"null\"]}"); }
                else if g == 0 { out.append("{\"type\":\"string\"}"); }
                else if g == 1 { out.append("{\"type\":\"boolean\",\"default\":false}"); }
                else if g == 2 { mcp_number_schema(tool.name,key,nullable,out); }
                else if key == "mutations" {
                    out.push('{');
                    mutation_schema::array_fields(out);
                    out.push('}');
                } else if key == "mutation" { mutation_schema::replica(out); }
                else { out.append("{\"type\":\"object\"}"); }
            }
        }
        out.push('}');
        if tool.required.len > 0 {
            out.append(",\"additionalProperties\":false,\"required\":[");
            for key in split(tool.required,' ') {
                mutation_schema::comma(out);
                json::format_string(out,key);
            }
            out.push(']');
        }
        if tool.name == "office_apply_batch" { mutation_schema::definitions(true,out); }
        format(out,"},\"annotations\":{\"readOnlyHint\":",tool.read_only,",\"destructiveHint\":",tool.destructive,
               ",\"idempotentHint\":",tool.read_only || tool.idempotent,",\"openWorldHint\":false}}");
    }
    out.push(']');
}

fn mcp_valid_args(tool: McpTool, args: json::Node?) -> bool {
    guard args else { return tool.required.len == 0; }
    if !office_dump::object(args,tool.strings,tool.flags,tool.integers,tool.nested) { return false; }
    for key in split(tool.required,' ') {
        if key.len > 0 && !json::member(args,key) { return false; }
    }
    json::each(args) { field =>
        match field.val {
            Int n => { if n.v < 0 { return false; } },
            Arr => { if field.key != "mutations" { return false; } },
            Obj => { if field.key == "mutations" { return false; } },
            Str value => {
                if contains(value.s,0) { return false; }
                let choices = mcp_values(tool.name,field.key);
                if choices.len > 0 {
                    var allowed = false;
                    for option in split(choices,' ') { if value.s == option { allowed = true; break; } }
                    if !allowed { return false; }
                }
            },
            _ => {},
        }
    }
    return true;
}
