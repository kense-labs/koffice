// One call per process. Credentials never appear in argv or stdout.
import std;
import os;
import net.pg;
import .ledger;

fn run() -> i32 {
    let argv = args();
    if argv.len != 8 {
        write_stderr("usage: ledger-client PORT LOGIN TENANT DOC ACTOR OP_OR_KEY ACTION\n");
        return 2;
    }
    let port, valid = parse_int(argv[1]);
    var password: u8[>..] = [];
    if !valid || port < 1 || port > 65535 || !read_line(password) { return 2; }
    var client = pg::Client { .. };
    let connected = ko_ledger::connect(client,port as i32,argv[2],password[..]);
    for i in password.len { password[i] = 0; }
    if !connected {
        write_stderr("connection failed\n");
        return 3;
    }
    var result: u8[>..] = [];
    let action = argv[7];
    var status = ko_ledger::REJECTED;
    if action == "receipt" || action == "read_review" || action == "read_version" {
        status = ko_ledger::lookup(client,argv[3],argv[4],argv[5],argv[6],action,result);
    } else {
        var payload: u8[>..] = [];
        if read_line(payload) {
            status = ko_ledger::submit(client,argv[3],argv[4],argv[5],argv[6],action,payload[..],result);
        }
    }
    ko_ledger::disconnect(client);
    if status == ko_ledger::SUCCESS {
        write_stdout(result[..]);
        write_stdout("\n");
        return 0;
    }
    if status == ko_ledger::COMMIT_UNKNOWN {
        write_stderr("commit unknown\n");
        return 4;
    }
    if status == ko_ledger::REJECTED {
        write_stderr("request rejected\n");
        return 5;
    }
    write_stderr("database unavailable\n");
    return 3;
}

fn main() {
    let code = run();
    if code != 0 { exit(code); }
}
