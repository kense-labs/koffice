namespace office_cli;
import path;
const VERSION: const u8[:] = "0.1.0";

fn has_flag(argv: const u8[:][:], flag: const u8[:]) -> bool {
    for i in (argv.len/2) { if argv[2*i] == flag[2..] { return true; } }
    return false;
}

fn flag_val(argv: const u8[:][:], key: const u8[:]) -> const u8[:] {
    for i in (argv.len/2) { if argv[2*i] == key[2..] { return argv[2*i+1]; } }
    return "";
}

fn emit_ok(as_json: bool, human: const u8[:], data_json: const u8[:]) {
    if as_json {
        print("{\"schemaVersion\":1,\"ok\":true,\"data\":", data_json, "}");
    } else {
        print(human);
    }
}

fn emit_err(as_json: bool, code: const u8[:], message: const u8[:], details_json: const u8[:] = "") -> i64 {
    if as_json {
        var msg: u8[>..] = [];
        json::format_string(msg, message);
        var c: u8[>..] = [];
        json::format_string(c, code);
        let key = if details_json.len > 0 { ",\"details\":" } else { "" };
        print("{\"schemaVersion\":1,\"ok\":false,\"error\":{\"code\":", c[..], ",\"message\":", msg[..], key, details_json, "}}");
    } else {
        write_stderr(str("error [", code, "]: ", message, "\n"));
    }
    return 1;
}

fn sha256_hex(data: const u8[:]) -> u8[>..] {
    var st = crypto::sha256_init();
    crypto::sha256_update(st, data);
    let digest = crypto::sha256_final(st);
    var out: u8[>..] = [];
    hex::encode(out, digest[..]);
    return out;
}

const INPUT_TOO_LARGE: const u8[:] = "use.office.file_too_large";
const INPUT_READ_FAILED: const u8[:] = "use.office.file_read_failed";
const TEXT_DOCUMENT_LIMIT: i64 = 134217728;

// Size is checked before opening a regular file, then on the actual stream.
// Read one extra byte so an exact-size file is accepted without truncation.
fn read_input(file: const u8[:], limit: i64, bytes: u8[>..]&) -> const u8[:] {
    if stat_kind(file,true) != 1 { return INPUT_READ_FAILED; }
    if stat_size(file,true) > limit { return INPUT_TOO_LARGE; }
    bytes.clear();
    let opened = with_read_file(file) { read =>
        while bytes.len <= limit {
            let n = read(bytes,min(65536,limit+1-bytes.len));
            if n < 0 { return INPUT_READ_FAILED; }
            if n == 0 { break; }
        }
    };
    if !opened { return INPUT_READ_FAILED; }
    return if bytes.len > limit { INPUT_TOO_LARGE } else { "" };
}

// Aster compares the absolute path components of the two arguments.
// A parent component or a symlink must keep its spelling. The comparison
// key is only used for the receipt and for no-op writes to the same path.
fn edit_in_place(source: const u8[:], dest: const u8[:]) -> bool {
    if source == dest { return true; }
    var host: u8[>..] = [];
    var base: u8[>..] = [];
    if !host_os(host) || !cwd(base) { return false; }
    let windows = host[..] == "windows";
    let left = receipt_components(base[..],source,windows);
    let right = receipt_components(base[..],dest,windows);
    return left[..] == right[..];
}

fn receipt_components(base: const u8[:], file: const u8[:], windows: bool) -> u8[>..] {
    var full: u8[>..] = [];
    if windows && file.len > 0 && path::is_sep(file[0]) {
        if file.len > 1 && path::is_sep(file[1]) { full.push('/'); }
        else if path::has_drive(base) { full.append(base[..2]); }
    } else if !starts_with(file,"/") && !(windows && path::has_drive(file)) {
        full.append(base);
        full.push('/');
    }
    full.append(file);
    if windows {
        for i in full.len { if full[i] == '\\' { full[i] = '/'; } }
    }
    var key: u8[>..] = [];
    if windows && starts_with(full[..],"//") { key.push('/'); }
    for part in split(full[..],'/') {
        if part.len == 0 || part == "." { continue; }
        key.push('/');
        key.append(part);
    }
    return key;
}

fn persist_book(book: const opc::Book&, dest: const u8[:], out_len: i64&, out_sha: u8[>..]&) -> bool {
    var bytes: u8[>..] = [];
    if !opc::save_book(book, bytes) { return false; }
    if !write_file_atomic(dest, bytes[..]) { return false; }
    out_len = bytes.len;
    out_sha.clear();
    out_sha.append(sha256_hex(bytes[..])[..]);
    return true;
}

// Preserve even the original ZIP encoding and metadata on a no-op.
fn persist_edit(book: const opc::Book&, file: const u8[:], dest: const u8[:], original: const u8[:],
                changed: bool, size: i64&, digest: u8[>..]&) -> bool {
    if changed { return persist_book(book,dest,size,digest); }
    if !edit_in_place(file,dest) && !write_file_atomic(dest,original) { return false; }
    size = original.len;
    digest.clear();
    digest.append(sha256_hex(original)[..]);
    return true;
}

fn is_pdf_path(file: const u8[:]) -> bool {
    return formula::lower_ascii(path::ext(file))[..] == ".pdf";
}

fn is_markdown_path(file: const u8[:]) -> bool {
    let ext = formula::lower_ascii(path::ext(file));
    return ext[..] == ".md" || ext[..] == ".markdown";
}

fn save_node_edit(book: const opc::Book&, cmd: const u8[:], op: const u8[:], file: const u8[:],
                       target: const u8[:], path: const u8[:], node: const u8[:], output: const u8[:], as_json: bool,
                       image: const u8[:] = "null") -> i64 {
    let dest = if output.len > 0 { output } else { file };
    var size = 0;
    var digest: u8[>..] = [];
    if !persist_book(book,dest,size,digest) { return emit_err(as_json,"use.office.package_save_failed","Failed to save document"); }
    var data: u8[>..] = [];
    format(data,"{\"operation\":\"",op,"\",\"changed\":true,\"path\":");
    json::format_string(data,path);
    if cmd == "add" {
        format(data,",\"createdImage\":",image,",\"parent\":");
        json::format_string(data,target);
    }
    if cmd != "remove" {
        data.append(",\"node\":");
        data.append(node);
    }
    format(data,",\"kind\":\"",opc::kind_name(opc::detect_kind(book)),"\",\"outputPath\":");
    json::format_string(data,dest);
    format(data,",\"inPlace\":",edit_in_place(file,dest),",\"revision\":{\"archiveBytes\":",size,",\"sha256\":\"",digest[..],"\"}}");
    emit_ok(as_json,str(op," ",path),data[..]);
    return 0;
}
