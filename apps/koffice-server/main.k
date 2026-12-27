// Single-machine preview service. No window, event loop or GUI input.
// One process owns one journal. --status only validates a disk snapshot.
import std;
import os;
import path;
import koffice_collab;
import koffice_surface;
import koffice_session;

fn target(file: const u8[:]) -> u8[>..] {
    var dir: u8[>..] = [];
    if file.len == 0 || ends_with(file,"/") || !realpath(path::dir(file),dir) { return []; }
    return str(dir[..],"/",path::base(file));
}

fn run() -> i32 {
    let argv = args();
    if argv.len == 2 && argv[1] == "--version" {
        print("{\"ok\":true,\"app\":\"koffice-server\",\"channel\":\"preview\",\"protocol\":\"KOfficeRoom1\",\"singleWriter\":true}");
        return 0;
    }
    if argv.len == 2 && argv[1] == "--help" {
        print("koffice-server --init-room-tls NEW_DIR --room-host HOST");
        print("koffice-server --open SOURCE --serve-room JOURNAL --members ACL [--controlled] [--room-port PORT] [--port-file NEW_FILE] [--room-bind IPv4] [--room-tls DIR]");
        print("koffice-server --status --open SOURCE --serve-room JOURNAL --members ACL [--controlled]");
        print("Single-machine preview. ACL must have mode 0600. Use TLS outside 127.0.0.1.");
        return 0;
    }
    var source: u8[>..] = [];
    var journal: u8[>..] = [];
    var members: u8[>..] = [];
    var port_file: u8[>..] = [];
    var bind: u8[>..] = [];
    var identity: u8[>..] = [];
    var provision: u8[>..] = [];
    var host: u8[>..] = [];
    var port: i32 = -1;
    var status = false;
    var controlled = false;
    var i = 1;
    while i < argv.len {
        let option = argv[i];
        if option == "--controlled" && !controlled {
            controlled = true;
            i++;
            continue;
        }
        if option == "--status" && !status {
            status = true;
            i++;
            continue;
        }
        if i+1 >= argv.len || argv[i+1].len == 0 || starts_with(argv[i+1],"--") { return 2; }
        let value = argv[i+1];
        if option == "--open" && source.len == 0 { source.append(value); }
        else if option == "--serve-room" && journal.len == 0 { journal.append(value); }
        else if option == "--members" && members.len == 0 { members.append(value); }
        else if option == "--port-file" && port_file.len == 0 { port_file.append(value); }
        else if option == "--room-bind" && bind.len == 0 { bind.append(value); }
        else if option == "--room-tls" && identity.len == 0 { identity.append(value); }
        else if option == "--init-room-tls" && provision.len == 0 { provision.append(value); }
        else if option == "--room-host" && host.len == 0 { host.append(value); }
        else if option == "--room-port" && port < 0 {
            if value.len > 5 { return 2; }
            for b in value { if b < '0' || b > '9' { return 2; } }
            let n, valid = parse_int(value);
            if !valid || n < 0 || n > 65535 { return 2; }
            port = n as i32;
        } else { return 2; }
        i += 2;
    }
    if provision.len > 0 || host.len > 0 {
        if argv.len != 5 || provision.len == 0 || host.len == 0 { return 2; }
        if !room_transport::provision(provision[..],host[..]) { return 1; }
        print("{\"ok\":true,\"authority\":\"ca.der\",\"channel\":\"preview\"}");
        return 0;
    }
    if session_engine::format_kind(source[..]).len == 0 || journal.len == 0 || members.len == 0 { return 2; }
    if status && argv.len != (if controlled { 9 } else { 8 }) { return 2; }
    if controlled && !status && identity.len == 0 { return 2; }
    if !status && port <= 0 && port_file.len == 0 { return 2; }
    if bind.len == 0 { bind.append("127.0.0.1"); }
    if bind[..] != "127.0.0.1" && identity.len == 0 { return 2; }
    if stat_kind(source[..],false) != 1 || stat_size(source[..],false) > room_transport::SOURCE_LIMIT ||
        !room_host::private_members(members[..]) { return 1; }
    let kind = stat_kind(journal[..],false);
    if kind != 0 && kind != 1 { return 1; }
    let destination = target(journal[..]);
    if destination.len == 0 || destination[..] == target(source[..])[..] ||
        destination[..] == target(members[..])[..] { return 2; }
    if status {
        var snapshot = room_host::Host { private_acl: true, controlled: controlled, .. };
        if !room_host::init(snapshot,source[..],journal[..],members[..],true) { return 1; }
        print("{\"ok\":true,\"mode\":\"journal\",\"revision\":",snapshot.events.len,",\"singleWriter\":true}");
        return 0;
    }
    if port_file.len > 0 {
        let ready = target(port_file[..]);
        if ready.len == 0 || destination[..] == ready[..] || stat_kind(port_file[..],false) != 0 { return 2; }
    }
    if port < 0 { port = 0; }
    if !room_host::serve(source[..],journal[..],members[..],port_file[..],port,bind[..],identity[..],true,controlled) { return 1; }
    return 0;
}

fn main() {
    let code = run();
    if code == 2 { write_stderr("{\"ok\":false,\"error\":\"invalid_configuration\"}\n"); }
    if code == 1 { write_stderr("{\"ok\":false,\"error\":\"room_unavailable\"}\n"); }
    if code != 0 { exit(code); }
}
