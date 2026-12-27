// The presigned capability is the first line of stdin. Never log it.
import std;
import os;
import .objects;

fn run() -> i32 {
    let argv = args();
    if argv.len != 8 && argv.len != 9 { return 1; }
    let port, valid = parse_int(argv[2]);
    let size, ok = parse_int(argv[7]);
    if !valid || !ok || size < 1 || size > ko_objects::MAX_BYTES { return 1; }
    var link: u8[>..] = [];
    if !read_line(link) || link.len == 0 || link.len > 2048 { return 1; }
    var out: u8[>..] = [];
    var status = ko_objects::BAD_TARGET;
    if argv[1] == "put" && argv.len == 8 {
        var data: u8[>..] = [];
        if !read_stdin(data,size+1) || data.len != size { return 1; }
        status = ko_objects::upload(port,argv[3],argv[4],argv[5],link[..],argv[6],data[..],out);
    } else if argv[1] == "get" && argv.len == 9 {
        status = ko_objects::download(port,argv[3],argv[4],argv[5],link[..],argv[6],argv[8],size,out);
    }
    if status != ko_objects::OK { return (-status) as i32; }
    write_stdout(out[..]);
    return 0;
}

fn main() {
    let code = run();
    if code != 0 { exit(code); }
}
