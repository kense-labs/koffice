namespace office_cli;
import std;
import os;
import net;
import path;
import json;
import hex;
import http.sse;
import koffice_docx;
import koffice_opc;
import .watch_http;
import .office_input;

root struct WatchPreview {
    kind: i64 = 0,
    version: i64 = 0,
    archive: u8[>..] = [],
    html: u8[>..] = [],
    revision: u8[>..] = [],
    error: u8[>..] = [],
    status: u8[>..] = [],
    event: u8[>..] = [],
}

fn cmd_watch(file_path: const u8[:], argv: const u8[:][:], as_json: bool) -> i64 {
    var port = 0;
    var poll = 250;
    var timeout = 0;
    for i in (argv.len/2) {
        let flag = argv[2*i];
        let n,valid = parse_int(argv[2*i+1]);
        if !valid || starts_with(argv[2*i+1],"-") || (flag == "port" && (n < 0 || n > 65535)) ||
           (flag == "poll-ms" && (n < 50 || n > 10000)) ||
           (flag == "timeout-ms" && (n < 1 || n > 86400000)) {
            return emit_err(as_json,"use.cli.invalid_usage",str("Invalid watch option --",flag));
        }
        if flag == "port" { port = n; }
        if flag == "poll-ms" { poll = n; }
        if flag == "timeout-ms" { timeout = n; }
    }
    var preview = WatchPreview { .. };
    watch_refresh(file_path,preview);
    if preview.error.len > 0 { return emit_err(as_json,preview.error[..],office_input_message(preview.error[..])); }

    var entropy: u8[32] = [0;32];
    if !random_bytes(entropy[..]) { return emit_err(as_json,"use.office.watch_token_failed","Could not generate preview token"); }
    var token: u8[>..] = [];
    hex::encode(token,entropy[..]);
    let listener = net::listen_tcp("127.0.0.1",port as! i32);
    if listener <= 0 { return emit_err(as_json,"use.office.watch_bind_failed","Cannot bind the requested loopback port"); }
    defer net::close(listener);
    let bound = net::local_port(listener);
    if bound <= 0 { return emit_err(as_json,"use.office.watch_bind_failed","Cannot determine the bound loopback port"); }
    let address = str("127.0.0.1:",bound);
    install_cancel_handlers();
    watch_ready(preview,address[..],token[..],path::base(file_path),poll,timeout,as_json);
    if !watch_serve(listener,file_path,address[..],token[..],poll,timeout,preview) {
        return emit_err(as_json,"use.office.watch_server_failed","Cannot accept preview connections");
    }
    return 0;
}

fn watch_ready(preview: const WatchPreview&, address: const u8[:], token: const u8[:], name: const u8[:],
               poll: i64, timeout: i64, as_json: bool) {
    let link = str("http://",address,"/?token=",token);
    var data: u8[>..] = [];
    format(data,"{\"operation\":\"watch\",\"ready\":true,\"server\":{\"url\":\"",link[..],
        "\",\"address\":\"",address,"\",\"documentName\":");
    json::format_string(data,name);
    format(data,",",preview.revision[..],",\"pollIntervalMs\":",poll,"},\"timeoutMs\":");
    if timeout == 0 { data.append("null"); } else { format(data,timeout); }
    data.push('}');
    let label = if preview.kind == opc::KIND_WORD { "Word" } else if preview.kind == opc::KIND_SPREADSHEET { "Spreadsheet" } else { "Presentation" };
    emit_ok(as_json,str("Watch: ",link[..],"\nDocument: ",name," (",label,")\nRefresh interval: ",poll," ms\nPress Ctrl+C to stop."),data[..]);
    flush_stdout();
}

// Compare archive bytes before parsing. File timestamps in the K runtime have
// second resolution and can miss atomic saves with the same byte length.
fn watch_load(file_path: const u8[:], preview: WatchPreview&) -> const u8[:] {
    var raw: u8[>..] = [];
    let issue = office_read(file_path,raw,preview.version > 0);
    if issue.len > 0 { return issue; }
    if preview.version > 0 && raw[..] == preview.archive[..] { return ""; }
    var book = opc::Book { .. };
    let invalid = office_open(file_path,raw[..],book);
    if invalid.len > 0 { return invalid; }
    let kind = opc::detect_kind(book);
    if preview.version > 0 && kind != preview.kind { return "use.office.watch_kind_changed"; }
    var html: u8[>..] = [];
    var metadata: u8[>..] = [];
    let error = ooxml::render_document(book,"html",file_path,html,metadata);
    if error.len > 0 { return error; }
    preview.version++;
    preview.kind = kind;
    preview.archive.clear();
    preview.archive.append(raw[..]);
    preview.html.clear();
    preview.html.append(html[..]);
    preview.revision.clear();
    format(preview.revision,"\"version\":",preview.version,",\"kind\":\"",opc::kind_name(kind),
        "\",\"revision\":{\"archiveBytes\":",raw.len,",\"sha256\":\"",sha256_hex(raw[..])[..],
        "\"},\"renderSha256\":\"",sha256_hex(html[..])[..],"\"");
    return "";
}

fn watch_refresh(file_path: const u8[:], preview: WatchPreview&) -> bool {
    let previous = preview.version;
    let error = watch_load(file_path,preview);
    if previous == preview.version && preview.error[..] == error { return false; }
    preview.error.clear();
    preview.error.append(error);
    if preview.version == 0 { return false; }
    preview.status.clear();
    format(preview.status,"{\"healthy\":",error.len == 0,",",preview.revision[..]);
    if error.len > 0 {
        format(preview.status,",\"error\":{\"code\":\"",error,"\",\"message\":");
        json::format_string(preview.status,str(office_input_message(error),". Showing the last valid preview."));
        preview.status.push('}');
    }
    preview.status.push('}');
    preview.event.clear();
    sse::format_event(if error.len == 0 { "snapshot" } else { "render-error" },
        preview.status[..],str(preview.version)[..],-1,preview.event);
    return true;
}

fn watch_serve(listener: i64, file_path: const u8[:], address: const u8[:], token: const u8[:],
               poll: i64, timeout: i64, preview: WatchPreview&) -> bool {
    var streams: i64[32] = [0;32];
    let start = clock_ns()/1000000;
    let stop = if timeout > 0 { start+timeout } else { 9223372036854775807 };
    var next_poll = start+poll;
    var keepalive = start+15000;
    var retry = poll;
    var ok = true;
    while !is_cancelled() {
        let now = clock_ns()/1000000;
        if now >= stop { break; }
        var changed = false;
        if now >= next_poll {
            changed = watch_refresh(file_path,preview);
            if preview.error.len == 0 { retry = poll; }
            next_poll = clock_ns()/1000000+retry;
            if preview.error.len > 0 { retry = min(5000,retry*2); }
        }
        for i in streams.len {
            let fd = streams[i];
            if fd == 0 { continue; }
            if net::poll_read(fd,0) != 0 || (changed && !net::write_all(fd,preview.event[..])) ||
               (!changed && now >= keepalive && !net::write_all(fd,": keep-alive\n\n")) {
                net::close(fd);
                streams[i] = 0;
            }
        }
        if now >= keepalive { keepalive = now+15000; }
        let remaining = min(next_poll,stop)-clock_ns()/1000000;
        if remaining <= 0 { continue; }
        let client = net::accept(listener,min(100,remaining) as! i32);
        if client < 0 { ok = is_cancelled(); break; }
        if client == 0 { continue; }
        var slot = -1;
        for i in streams.len { if streams[i] == 0 { slot = i; break; } }
        if watch_request(client,address,token,preview,slot >= 0,stop) {
            streams[slot] = client;
        } else { net::close(client); }
    }
    for fd in streams { if fd > 0 { net::close(fd); } }
    return ok;
}
