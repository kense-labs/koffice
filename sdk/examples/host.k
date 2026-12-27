import std;
import os;
import koffice_sdk;

fn run() -> i32 {
    var rt = office::OfficeRuntime { .. };
    if office::initialize(rt) <= 0 { return 1; }
    let doc = office::open_bytes(rt,"md","# Notes\n");
    let change = """{"action":"type_text","text":"Reviewed"}""";
    if doc <= 0 || office::execute(rt,doc,0,change) != 1 { return 2; }
    var copy: u8[>..] = [];
    if office::export_bytes(rt,doc,1,copy) != 0 { return 3; }
    write_stdout(copy[..]);
    if office::close(rt,doc,true) != 0 || office::shutdown(rt) != 0 { return 4; }
    return 0;
}

fn main() {
    let rc = run();
    if rc != 0 { exit(rc); }
}
