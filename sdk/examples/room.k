// room <kind> <seed> <port> <expected-actor> <host> <ca.der>
// Set KOFFICE_ROOM_TOKEN in this process. Send one line for each pull,
// export or submit. Lines contain the revision, operation ID and JSON
// separated by tabs. The commands "pull" and "export" take no arguments.
import std;
import os;
import json;
import koffice_collab;
import koffice_surface;
import koffice_sdk;

fn report(ws: const koffice_workspace::DesktopWorkspace&, result: i64, bytes: const u8[:]) {
    var data: u8[>..] = [];
    if bytes.len > 0 { yjs::b64_encode(bytes,data); }
    var error: u8[>..] = [];
    json::format_string(error,ws.last_error[..]);
    print("{\"status\":",result,",\"revision\":",ws.session.revision,",\"role\":\"",room::role_name(ws.session.role),
          "\",\"online\":",ws.session.online,",\"error\":",error[..],",\"data\":\"",data[..],"\"}");
}

fn run() -> i32 {
    let argv = args();
    if argv.len != 7 { return 2; }
    let port, ok = parse_int(argv[3]);
    var seed: u8[>..] = [];
    if !ok || port < 1 || port > 65535 || !read_file(argv[2],seed) { return 2; }
    var ws = koffice_workspace::DesktopWorkspace { .. };
    let joined = office::room_connect(ws,argv[1],seed[..],port as! i32,argv[4],argv[5],argv[6]);
    report(ws,joined,"");
    if joined < 0 { return 1; }
    defer office::room_close(ws);
    var line: u8[>..] = [];
    while read_line(line) {
        let raw = trim(line[..]);
        if raw == "pull" {
            let status = office::room_pull(ws);
            report(ws,status,"");
        } else if raw == "export" {
            var data: u8[>..] = [];
            let status = office::room_export(ws,ws.session.revision,data);
            report(ws,status,data[..]);
        } else {
            let a = find(raw,"\t");
            if a < 1 { return 2; }
            let b = find(raw[a+1..],"\t");
            let rev, valid = parse_int(raw[..a]);
            if !valid || b < 1 { return 2; }
            let status = office::room_submit(ws,rev,raw[a+1..a+1+b],raw[a+2+b..]);
            report(ws,status,"");
        }
        line.clear();
    }
    return 0;
}

fn main() {
    let rc = run();
    if rc != 0 { exit(rc); }
}
