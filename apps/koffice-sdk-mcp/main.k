// The host supplies the only file at startup. No request can choose a path,
// impersonate an approver or publish the proposed bytes.
import std;
import os;
import json;
import text.unicode;
import koffice_sdk;

const MAX_REQUEST: i64 = 1114112;
const MAX_SOURCE: i64 = 20971520;

fn tools() -> u8[>..] {
    let text = """{"type":"object","properties":{"action":{"type":"string","const":"type_text"},"text":{"type":"string","minLength":1,"maxLength":16384,"description":"Append text to a DOCX or Markdown document. Up to 16384 UTF-8 bytes."}},"required":["action","text"],"additionalProperties":false}""";
    let cell = """{"type":"object","properties":{"action":{"type":"string","const":"set_cell"},"sheet":{"type":"integer","minimum":0,"maximum":4095,"default":0},"row":{"type":"integer","minimum":0,"maximum":1048575},"col":{"type":"integer","minimum":0,"maximum":16383},"text":{"type":"string","minLength":1,"maxLength":256,"description":"Cell text up to 256 UTF-8 bytes. Sheet, row and column are zero-based."}},"required":["action","row","col","text"],"additionalProperties":false}""";
    let replace = """{"type":"object","properties":{"action":{"type":"string","const":"replace_text"},"find":{"type":"string","minLength":1,"maxLength":16384,"description":"Exact substring in one DOCX body paragraph. Up to 16384 UTF-8 bytes. Zero or multiple matches are rejected."},"text":{"type":"string","minLength":1,"maxLength":16384,"description":"Replacement up to 16384 UTF-8 bytes. Preserves the surrounding runs."}},"required":["action","find","text"],"additionalProperties":false}""";
    let number = """{"type":"object","properties":{"action":{"type":"string","const":"set_number"},"sheet":{"type":"integer","minimum":0,"maximum":4095,"default":0},"row":{"type":"integer","minimum":0,"maximum":1048575},"col":{"type":"integer","minimum":0,"maximum":16383},"number":{"type":"string","minLength":1,"maxLength":256,"description":"Finite decimal number as a string. Sheet, row and column are zero-based."}},"required":["action","row","col","number"],"additionalProperties":false}""";
    let formula = """{"type":"object","properties":{"action":{"type":"string","const":"set_formula"},"sheet":{"type":"integer","minimum":0,"maximum":4095,"default":0},"row":{"type":"integer","minimum":0,"maximum":1048575},"col":{"type":"integer","minimum":0,"maximum":16383},"formula":{"type":"string","minLength":2,"maxLength":256,"pattern":"^=","description":"XLSX formula up to 256 UTF-8 bytes, starting with =. Supports A1 references, arithmetic, comparisons, SUM, MIN, MAX, AVERAGE, COUNT, COUNTA, PRODUCT, IF, IFERROR, ROUND, ROUNDUP, ROUNDDOWN, MOD, POWER, ABS, INT, SQRT and LEN."}},"required":["action","row","col","formula"],"additionalProperties":false}""";
    let slide = """{"type":"object","properties":{"action":{"type":"string","const":"add_slide"},"text":{"type":"string","minLength":1,"maxLength":256,"description":"Slide text up to 256 UTF-8 bytes."}},"required":["action","text"],"additionalProperties":false}""";
    let markdown_cmd = """{"type":"object","properties":{"action":{"type":"string","const":"format_markdown"},"command":{"type":"string","enum":["bold","italic","strike","code","bullet","ordered","task","quote","code_block","paragraph","h1","h2","h3","h4","h5","h6","align-left","align-center","align-right","align-justify","hr","table","link","link-edit","link-remove","image","replace"]},"start":{"type":"integer","minimum":0,"description":"Inclusive UTF-16 offset in Markdown source."},"end":{"type":"integer","minimum":0,"description":"Exclusive UTF-16 offset in Markdown source."},"expected":{"type":"string","maxLength":16384,"description":"Current source selection, up to 16384 UTF-8 bytes."},"argument":{"type":"string","maxLength":16384,"description":"Required for links, images and replacement. Optional code language."},"label":{"type":"string","maxLength":16384,"description":"Optional link label or image alt text."}},"required":["action","command","start","end","expected"],"additionalProperties":false}""";
    let rotate = """{"type":"object","properties":{"action":{"type":"string","const":"rotate_pdf"},"page":{"type":"integer","minimum":0,"maximum":16383,"default":0},"delta":{"type":"integer","enum":[-270,-180,-90,90,180,270]}},"required":["action","delta"],"additionalProperties":false}""";
    return str("""{"tools":[""",
        """{"name":"capabilities","description":"Describe SDK features. This server only stages proposals.","inputSchema":{"type":"object","properties":{},"additionalProperties":false}},""",
        """{"name":"snapshot","description":"Read the current session revision and dirty state.","inputSchema":{"type":"object","properties":{},"additionalProperties":false}},""",
        """{"name":"inspect","description":"Inspect the host document in memory.","inputSchema":{"type":"object","properties":{},"additionalProperties":false}},""",
        """{"name":"query","description":"Locate literal text in the current document.","inputSchema":{"type":"object","properties":{"term":{"type":"string","minLength":1,"maxLength":1024}},"required":["term"],"additionalProperties":false}},""",
        """{"name":"propose","description":"Stage commands for host review. This does not modify the document.","inputSchema":{"type":"object","properties":{"expectedRevision":{"type":"integer","minimum":0},"commands":{"type":"array","minItems":1,"maxItems":32,"items":{"oneOf":[""",
        text,",",markdown_cmd,",",replace,",",cell,",",number,",",formula,",",slide,",",rotate,
        """]}},"ttlMs":{"type":"integer","minimum":1,"maximum":3600000,"default":60000}},"required":["expectedRevision","commands"],"additionalProperties":false}},""",
        """{"name":"preview","description":"Compare a pending proposal with the original document.","inputSchema":{"type":"object","properties":{"proposalId":{"type":"integer","minimum":1}},"required":["proposalId"],"additionalProperties":false}}]}""");
}

fn rpc_error(id: const u8[:], code: i64, message: const u8[:]) {
    print("{\"jsonrpc\":\"2.0\",\"id\":",id,",\"error\":{\"code\":",code,",\"message\":\"",message,"\"}}");
}

fn rpc_result(id: const u8[:], payload: const u8[:]) {
    print("{\"jsonrpc\":\"2.0\",\"id\":",id,",\"result\":",payload,"}");
}

fn tool_result(id: const u8[:], payload: const u8[:], failed: bool = false) {
    var encoded: u8[>..] = [];
    json::format_string(encoded,payload);
    rpc_result(id,str("{\"content\":[{\"type\":\"text\",\"text\":",encoded[..],"}],\"isError\":",failed,"}")[..]);
}

fn tool_error(id: const u8[:], status: i64) {
    tool_result(id,str("{\"code\":\"",office::error_message(status),"\"}")[..],true);
}

fn fields(node: json::Node?) -> i64 {
    guard node else { return -1; }
    match node.val {
        Obj obj => { return obj.count; },
        _ => { return -1; },
    }
}

// Extract the exact array bytes for office::propose without treating nested
// names or text inside a command as an envelope member.
fn raw_member(raw: const u8[:], name: const u8[:]) -> const u8[:] {
    var r = json::reader(raw);
    var start = -1;
    var end = -1;
    json::each_member(r) { key =>
        let _ = json::peek(r);
        let at = r.pos;
        json::skip(r);
        if key == name {
            if start >= 0 { return ""; }
            start = at;
            end = r.pos;
        }
    }
    if start < 0 || !json::finish(r) { return ""; }
    return raw[start..end];
}

fn call(rt: office::OfficeRuntime&, session: i64, id: const u8[:], params: json::Node?, line: const u8[:]) {
    let name, named = json::as_string(json::member(params,"name"));
    let input = json::member(params,"arguments");
    let n = if input == null { 0 } else { fields(input) };
    let count = 1 + (if input == null { 0 } else { 1 }) + (if json::member(params,"_meta") == null { 0 } else { 1 });
    if !named || fields(params) != count || n < 0 {
        rpc_error(id,-32602,"Invalid tool parameters");
        return;
    }
    if name == "capabilities" && n == 0 {
        tool_result(id,office::capabilities());
    } else if name == "snapshot" && n == 0 {
        tool_result(id,office::snapshot(rt,session)[..]);
    } else if name == "inspect" && n == 0 {
        tool_result(id,office::inspect(rt,session)[..]);
    } else if name == "query" && n == 1 {
        let term, ok = json::as_string(json::member(input,"term"));
        if !ok { rpc_error(id,-32602,"Expected a query term"); return; }
        let data = office::query(rt,session,term);
        if data.len == 0 { tool_error(id,office::INVALID_ARGUMENT); return; }
        tool_result(id,data[..]);
    } else if name == "propose" {
        let rev, has_rev = json::as_i64(json::member(input,"expectedRevision"));
        let ttl_field = json::member(input,"ttlMs");
        let ttl, has_ttl = json::as_i64(ttl_field);
        let commands = raw_member(raw_member(raw_member(line,"params"),"arguments"),"commands");
        if !has_rev || rev < 0 || commands.len == 0 || commands[0] != '[' ||
           (ttl_field != null && !has_ttl) || n != (if has_ttl { 3 } else { 2 }) {
            rpc_error(id,-32602,"Expected revision, commands and optional ttlMs");
            return;
        }
        let proposal = office::propose(rt,session,rev,"mcp",commands,if has_ttl { ttl } else { 60000 });
        if proposal <= 0 { tool_error(id,proposal); return; }
        tool_result(id,str("{\"proposalId\":",proposal,",\"baseRevision\":",rev,",\"approved\":false}")[..]);
    } else if name == "preview" && n == 1 {
        let proposal, ok = json::as_i64(json::member(input,"proposalId"));
        if !ok || proposal < 1 { rpc_error(id,-32602,"Expected a proposal ID"); return; }
        let data = office::preview(rt,session,proposal);
        if data.len == 0 {
            let status = office::proposal_status(rt,session,proposal);
            tool_error(id,if status < 0 { status } else { office::REJECTED });
            return;
        }
        tool_result(id,data[..]);
    } else {
        rpc_error(id,-32602,"Unknown tool or invalid arguments");
    }
}

fn dispatch(rt: office::OfficeRuntime&, session: i64, line: const u8[:]) {
    var nodes: json::Node[>..] = [];
    var buffer: u8[>..] = [];
    if !unicode::valid_utf8(line) { rpc_error("null",-32700,"Parse error"); return; }
    let req, err = json::parse(line,nodes,buffer);
    if err.len > 0 { rpc_error("null",-32700,"Parse error"); return; }
    let protocol, _ = json::as_string(json::member(req,"jsonrpc"));
    let method, _ = json::as_string(json::member(req,"method"));
    if protocol != "2.0" || method.len == 0 { rpc_error("null",-32600,"Invalid request"); return; }
    let token = json::member(req,"id");
    guard token else { return; } // Notifications never call tools.
    var id: u8[>..] = [];
    match token.val {
        Int v => { format(id,v.v); },
        Str v => { json::format_string(id,v.s); },
        _ => { rpc_error("null",-32600,"Invalid request ID"); return; },
    }
    let params = json::member(req,"params");
    if fields(req) != (if params == null { 3 } else { 4 }) {
        rpc_error(id[..],-32600,"Invalid request fields");
    } else if method == "initialize" {
        let hello = str("""{"protocolVersion":"2024-11-05","capabilities":{"tools":{}},"serverInfo":{"name":"koffice-sdk-mcp","version":""", "\"",office::sdk_version(),"\"}}");
        rpc_result(id[..],hello[..]);
    } else if method == "ping" {
        rpc_result(id[..],"{}");
    } else if method == "tools/list" {
        rpc_result(id[..],tools()[..]);
    } else if method == "tools/call" {
        call(rt,session,id[..],params,line);
    } else {
        rpc_error(id[..],-32601,"Method not found");
    }
}

fn serve(rt: office::OfficeRuntime&, session: i64) {
    var chunk: u8[>..] = [];
    var line: u8[>..] = [];
    var overflow = false;
    loop {
        chunk.clear();
        // read_stdin waits for the requested count on a live pipe. A
        // single buffered byte lets us bound memory and reply before EOF.
        if !read_stdin(chunk,1) { break; }
        if chunk[0] == '\n' {
            if overflow { rpc_error("null",-32600,"Request too large"); }
            else if line.len > 0 { dispatch(rt,session,line[..]); }
            flush_stdout();
            line.clear();
            overflow = false;
        } else if line.len < MAX_REQUEST {
            line.push(chunk[0]);
        } else { overflow = true; }
    }
    if overflow { rpc_error("null",-32600,"Request too large"); }
    else if line.len > 0 { dispatch(rt,session,line[..]); }
}

fn main() {
    let argv = args();
    if argv.len != 5 || !((argv[1] == "--kind" && argv[3] == "--file") ||
                          (argv[1] == "--file" && argv[3] == "--kind")) {
        write_stderr("Usage: koffice-sdk-mcp --kind docx|xlsx|pptx|md|pdf --file <document>\n");
        exit(2);
    }
    let kind = if argv[1] == "--kind" { argv[2] } else { argv[4] };
    let path = if argv[1] == "--file" { argv[2] } else { argv[4] };
    let size = stat_size(path,true);
    var bytes: u8[>..] = [];
    if size < 0 || size > MAX_SOURCE || !read_file(path,bytes) || bytes.len != size {
        write_stderr("Cannot read host document\n");
        exit(2);
    }
    var rt = office::OfficeRuntime { .. };
    if office::initialize(rt) <= 0 { exit(2); }
    let session = office::open_bytes(rt,kind,bytes[..]);
    if session <= 0 { write_stderr("Invalid host document\n"); exit(2); }
    serve(rt,session);
    office::close(rt,session,true);
    office::shutdown(rt);
}
