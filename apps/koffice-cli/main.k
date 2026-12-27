import std;
import koffice_cli;

fn main() {
    let argv = args();
    let rc = office_cli::dispatch(argv[1..]);
    if rc != 0 { exit(rc as i32); }
}
