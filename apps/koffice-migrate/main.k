// Offline, final files only. The source and any existing destination are
// immutable. Publish an entirely verified batch by renaming a private staging
// subtree under an exclusively created destination.
import std;
import os;
import path;
import json;
import crypto;
import hex;
import text.unicode;
import koffice_sdk;
import koffice_session;

const LIMIT: i64 = 4096;
const MAX_DEPTH: i64 = 32;

struct Item {
    off: i64 = 0,
    len: i64 = 0,
    bytes: i64 = 0,
    kind: u8[..8] = "",
    sha: u8[..64] = "",
    reason: u8[..48] = "",
}

root struct Batch {
    paths: u8[>..] = [],
    rows: Item[>..] = [],
    seen: i64 = 0,
    files: i64 = 0,
    blocked: i64 = 0,
}

fn digest(data: const u8[:]) -> u8[>..] {
    let bytes = crypto::sha256(data);
    var out: u8[>..] = [];
    hex::encode(out,bytes[..]);
    return out;
}

fn safe_name(name: const u8[:]) -> bool {
    if name.len == 0 || name.len > 255 || name == "." || name == ".." ||
       ends_with(name,".") || ends_with(name," ") || !unicode::valid_utf8(name) { return false; }
    for b in name { if b < 32 || b == 127 || b == '/' || b == '\\' || b == ':' { return false; } }
    return true;
}

fn record(b: Batch&, relative: const u8[:], value: Item, reason: const u8[:]) {
    var row = value;
    row.off = b.paths.len;
    row.len = relative.len;
    b.paths.append(relative);
    if reason.len != 0 {
        row.reason.append(reason);
        b.blocked++;
    }
    b.rows.push(row);
}

fn content_check(kind: const u8[:], data: const u8[:]) -> const u8[:] {
    var rt = office::OfficeRuntime { .. };
    if office::initialize(rt) <= 0 { return "runtime_unavailable"; }
    defer office::shutdown(rt);
    let input = office::open_bytes(rt,kind,data,true);
    if input < 1 { return "sdk_rejected"; }
    var copy: u8[>..] = [];
    let before = office::inspect(rt,input);
    if before.len == 0 || office::export_bytes(rt,input,0,copy) != office::OK ||
       office::close(rt,input) != office::OK || copy[..] != data { return "export_mismatch"; }
    let output = office::open_bytes(rt,kind,copy[..],true);
    if output <= 0 || before[..] != office::inspect(rt,output)[..] ||
       office::close(rt,output) != office::OK { return "reopen_mismatch"; }
    return "";
}

fn exclusive_dir(dir: const u8[:]) -> bool {
    return os_detail::make_dir_exclusive(dir) && chmod(dir,448) && stat_kind(dir,false) == 2;
}

fn process_file(file: const u8[:], dest: const u8[:], check: bool, item: Item&) -> const u8[:] {
    let kind = session_engine::format_kind(file);
    item.kind.append(kind);
    item.bytes = stat_size(file,false);
    if item.bytes < 0 { return "read_failed"; }
    if item.bytes > session_engine::MAX_INPUT { return "size_limit"; }
    var data: u8[>..] = [];
    if !read_file(file,data) || data.len != item.bytes || stat_kind(file,false) != 1 { return "read_failed"; }
    item.sha.append(digest(data[..])[..]);
    if kind.len == 0 { return "unsupported_format"; }
    if check {
        let failure = content_check(kind,data[..]);
        if failure.len > 0 { return failure; }
    }
    if dest.len > 0 {
        if stat_kind(dest,false) != 0 { return "path_collision"; }
        if !write_file_atomic(dest,data[..]) || !chmod(dest,384) || !sync_file(dest) { return "write_failed"; }
    }
    return "";
}

// list_dir is sorted bytewise. Do not silently skip inaccessible directories,
// symlinks, non-regular entries, excessive depth or oversized batches.
fn scan_dir(b: Batch&, dir: const u8[:], prefix: const u8[:], check: bool) {
    var names: u8[>..] = [];
    var depth = 0;
    for c in prefix { if c == '/' { depth++; } }
    if depth > MAX_DEPTH || stat_kind(dir,false) != 2 || !list_dir(dir,names) {
        record(b,prefix,Item { .. },if depth > MAX_DEPTH { "depth_limit" } else { "directory_unreadable" });
        return;
    }
    var start = 0;
    while start < names.len {
        if b.seen >= LIMIT {
            if b.seen == LIMIT { record(b,prefix,Item { .. },"batch_limit"); b.seen++; }
            return;
        }
        b.seen++;
        let n = find(names[start..],"\n");
        if n < 0 { record(b,prefix,Item { .. },"invalid_directory_entry"); return; }
        let name = names[start..start+n];
        start += n+1;
        if !safe_name(name) {
            record(b,prefix,Item { .. },"unsafe_name");
            continue;
        }
        let relative = str(prefix,name);
        let file = str(dir,"/",name);
        let kind = stat_kind(file[..],false);
        if kind == 2 {
            let sub = str(relative[..],"/");
            record(b,sub[..],Item { kind: "dir", .. },"");
        } else if kind == 1 {
            b.files++;
            var item = Item { .. };
            let reason = process_file(file[..],"",check,item);
            record(b,relative[..],item,reason);
        } else {
            record(b,relative[..],Item { .. },if kind == 3 { "symlink" } else { "non_regular" });
        }
    }
}

fn collect(b: Batch&, dir: const u8[:], check: bool) {
    scan_dir(b,dir,"",check);
    var n = 0;
    while n < b.rows.len && b.seen <= LIMIT {
        let row = b.rows[n];
        n++;
        if row.kind[..] != "dir" { continue; }
        let relative = str(b.paths[row.off..row.off+row.len]);
        let path = str(dir,"/",relative[..relative.len-1]);
        scan_dir(b,path[..],relative[..],check);
    }
}

fn inventory(b: const Batch&) -> u8[>..] {
    var data = str("{\"schema\":1,\"scope\":\"final-files\",\"files\":",b.files,
                   ",\"blocked\":",b.blocked,",\"items\":[");
    for item,i in b.rows {
        if i > 0 { data.push(','); }
        data.append("{\"path\":");
        json::format_string(data,b.paths[item.off..item.off+item.len]);
        format(data,",\"kind\":\"",item.kind[..],"\",\"bytes\":",item.bytes,
               ",\"sha256\":\"",item.sha[..],"\",\"reason\":\"",item.reason[..],"\"}");
    }
    data.append("]}");
    return data;
}

fn report(action: const u8[:], status: const u8[:], error: const u8[:], src: const u8[:],
        observed: const u8[:] = "null", delta: const u8[:] = "null") -> i32 {
    let ok = error.len == 0;
    print("{\"ok\":",ok,",\"action\":\"",action,"\",\"status\":\"",status,"\",\"reason\":\"",error,
          "\",\"batchSha256\":\"",digest(src)[..],"\",\"source\":",src,",\"observed\":",observed,",\"delta\":",delta,"}");
    return if ok { 0 } else { 1 };
}

fn lookup(b: const Batch&, relative: const u8[:]) -> i64 {
    for item,n in b.rows {
        if relative == b.paths[item.off..item.off+item.len] { return n; }
    }
    return -1;
}

// Run only on a mismatched destination. The source inventory and its digest
// stay immutable. The observation now identifies missing, extra and changed files.
fn differences(original: const Batch&, files: Batch&) {
    for row,i in files.rows {
        if row.reason.len > 0 { continue; }
        let n = lookup(original,files.paths[row.off..row.off+row.len]);
        if n < 0 {
            files.rows[i].reason.append("unexpected_entry");
            files.blocked++;
        } else if original.rows[n].sha[..] != row.sha[..] || original.rows[n].bytes != row.bytes {
            files.rows[i].reason.append("digest_mismatch");
            files.blocked++;
        }
    }
    for row in original.rows {
        let name = original.paths[row.off..row.off+row.len];
        if lookup(files,name) < 0 { record(files,name,Item { kind: row.kind, .. },"missing_entry"); }
    }
}

fn verify(folder: const u8[:], original: const Batch&, expected: const u8[:], actual: u8[>..]&) -> const u8[:] {
    let payload = str(folder,"/files");
    let manifest = str(folder,"/manifest.json");
    var names: u8[>..] = [];
    if stat_kind(folder,false) != 2 || !list_dir(folder,names) ||
       names[..] != "files\nmanifest.json\n" || stat_kind(payload[..],false) != 2 ||
       stat_kind(manifest[..],false) != 1 { return "incomplete_batch"; }
    var files = Batch { .. };
    collect(files,payload[..],true);
    actual.clear();
    actual.append(inventory(files)[..]);
    if actual[..] != expected {
        let invalid = files.blocked > 0;
        differences(original,files);
        actual.clear();
        actual.append(inventory(files)[..]);
        return if invalid { "destination_invalid" } else { "content_mismatch" };
    }
    var receipt: u8[>..] = [];
    if stat_size(manifest[..],false) != expected.len || !read_file(manifest[..],receipt) ||
       receipt[..] != expected { return "manifest_mismatch"; }
    return "";
}

fn contained(parent: const u8[:], child: const u8[:]) -> bool {
    return parent == "/" || child == parent || starts_with(child,str(parent,"/")[..]);
}

fn destination(source: const u8[:], requested: const u8[:]) -> u8[>..] {
    if requested.len == 0 || ends_with(requested,"/") || contains(requested,'\\') ||
       !safe_name(path::base(requested)) { return []; }
    var parent: u8[>..] = [];
    if !realpath(path::dir(requested),parent) || stat_kind(parent[..],false) != 2 { return []; }
    var folder = str(parent[..],if parent[..] == "/" { "" } else { "/" },path::base(requested));
    let existing = stat_kind(folder[..],false);
    if existing != 0 {
        folder.clear();
        if existing != 2 || !realpath(requested,folder) { return []; }
    }
    if contained(source,folder[..]) || contained(folder[..],source) { return []; }
    return folder;
}

// A previous receipt alone is never trusted. Rebuild the inventory from the
// payload, validate every document and compare both receipts to the host pin.
fn sealed(root: const u8[:], pin: const u8[:], b: Batch&) -> bool {
    var names: u8[>..] = [];
    let ready = str(root,"/ready");
    if stat_kind(root,false) != 2 || !list_dir(root,names) || names[..] != "ready\n" ||
       stat_kind(ready[..],false) != 2 { return false; }
    names.clear();
    let manifest = str(ready[..],"/manifest.json");
    if !list_dir(ready[..],names) || names[..] != "files\nmanifest.json\n" ||
       stat_kind(manifest[..],false) != 1 { return false; }
    collect(b,str(ready[..],"/files")[..],true);
    if b.blocked > 0 || b.files == 0 { return false; }
    let expected = inventory(b);
    var receipt: u8[>..] = [];
    return digest(expected[..])[..] == pin && stat_size(manifest[..],false) == expected.len &&
           read_file(manifest[..],receipt) && receipt[..] == expected[..];
}

fn same(a: Item, b: Item) -> bool {
    return a.kind[..] == b.kind[..] && a.sha[..] == b.sha[..] && a.bytes == b.bytes;
}

fn delta_items(before: const Batch&, after: const Batch&, pin: const u8[:]) -> u8[>..] {
    var out = str("{\"baseSha256\":\"",pin,"\",\"items\":[");
    var count = 0;
    for row in after.rows {
        let name = after.paths[row.off..row.off+row.len];
        let i = lookup(before,name);
        if count > 0 { out.push(','); }
        count++;
        out.append("{\"path\":");
        json::format_string(out,name);
        let op = if i < 0 { "added" } else if same(row,before.rows[i]) { "unchanged" } else { "modified" };
        format(out,",\"change\":\"",op,"\"}");
    }
    for row in before.rows {
        let name = before.paths[row.off..row.off+row.len];
        if lookup(after,name) >= 0 { continue; }
        if count > 0 { out.push(','); }
        count++;
        out.append("{\"path\":");
        json::format_string(out,name);
        out.append(",\"change\":\"removed\"}");
    }
    out.append("]}");
    return out;
}

// Recovery only reads a strict subset of the frozen source. Never resume in
// place, promote an incomplete directory, clean it, or overwrite any entry.
fn interrupted(root: const u8[:], expected: const Batch&, partial: Batch&) -> bool {
    var names: u8[>..] = [];
    let stage = str(root,"/.pending");
    if stat_kind(root,false) != 2 || !list_dir(root,names) || names[..] != ".pending\n" ||
       stat_kind(stage[..],false) != 2 { return false; }
    names.clear();
    if !list_dir(stage[..],names) { return false; }
    if names[..] == "files\nmanifest.json\n" {
        let manifest = str(stage[..],"/manifest.json");
        let receipt = inventory(expected);
        var data: u8[>..] = [];
        if stat_kind(manifest[..],false) != 1 || stat_size(manifest[..],false) != receipt.len ||
           !read_file(manifest[..],data) || data[..] != receipt[..] { return false; }
    } else if names[..] != "files\n" { return false; }
    collect(partial,str(stage[..],"/files")[..],true);
    if partial.blocked > 0 { return false; }
    for row in partial.rows {
        let i = lookup(expected,partial.paths[row.off..row.off+row.len]);
        if i < 0 || !same(expected.rows[i],row) { return false; }
    }
    return true;
}

// Unchanged files are read from the checked batch, never hard-linked. Deleted
// paths disappear only from the new snapshot. The older batch remains usable.
fn materialize(source: const u8[:], original: const Batch&, files: const u8[:],
        reuse_dir: const u8[:], reuse: const Batch&) -> const u8[:] {
    for row in original.rows {
        let name = original.paths[row.off..row.off+row.len];
        if row.kind[..] == "dir" {
            if !exclusive_dir(str(files,"/",name[..name.len-1])[..]) { return "directory_collision"; }
            continue;
        }
        let i = lookup(reuse,name);
        let base = if i >= 0 && same(row,reuse.rows[i]) { reuse_dir } else { source };
        let file = str(base,"/",name);
        let dest = str(files,"/",name);
        var item = Item { .. };
        if stat_kind(file[..],false) != 1 || process_file(file[..],dest[..],false,item).len > 0 {
            return "copy_failed";
        }
        if !same(row,item) { return "source_changed"; }
    }
    return "";
}

fn install(source: const u8[:], dest: const u8[:], original: const Batch&, expected: const u8[:],
        actual: u8[>..]&, reuse_dir: const u8[:], reuse: const Batch&,
        guard_root: const u8[:] = "", pin: const u8[:] = "", previous: const u8[:] = "") -> const u8[:] {
    if !exclusive_dir(dest) { return "destination_unavailable"; }
    let stage = str(dest,"/.pending");
    let files = str(stage[..],"/files");
    if !exclusive_dir(stage[..]) || !exclusive_dir(files[..]) { return "staging_failed"; }
    let copied = materialize(source,original,files[..],reuse_dir,reuse);
    if copied.len != 0 { return copied; }
    let manifest = str(stage[..],"/manifest.json");
    if stat_kind(manifest[..],false) != 0 || !write_file_atomic(manifest[..],expected) ||
       !chmod(manifest[..],384) || !sync_file(manifest[..]) { return "manifest_failed"; }
    let failed = verify(stage[..],original,expected,actual);
    if failed.len > 0 { return failed; }
    var current = Batch { .. };
    collect(current,source,false);
    if inventory(current)[..] != expected { return "source_changed"; }
    if guard_root.len > 0 {
        var observed = Batch { .. };
        if !sealed(guard_root,pin,observed) { return "guard_changed"; }
    }
    if previous.len > 0 {
        var old = Batch { .. };
        if !sealed(previous,digest(expected)[..],old) { return "base_changed"; }
    }
    let ready = str(dest,"/ready");
    if stat_kind(ready[..],false) != 0 || !rename_file(stage[..],ready[..]) { return "publish_failed"; }
    return "";
}

fn update_batch(root: const u8[:]) -> i32 {
    let argv = args();
    let action = argv[1];
    let compare = action == "compare";
    let rollback = action == "rollback";
    let recovery = action == "recover";
    let peer = destination(root,argv[3]);
    if peer.len == 0 { return report(action,"blocked","unsafe_batch","null"); }
    var original = Batch { .. };
    var source = str(root);
    if rollback {
        if !sealed(root,argv[6],original) { return report(action,"blocked","base_changed","null"); }
        source.append("/ready/files");
    } else {
        collect(original,root,true);
    }
    let expected = inventory(original);
    if original.blocked > 0 { return report(action,"blocked","source_invalid",expected[..]); }
    if original.files == 0 { return report(action,"blocked","empty_batch",expected[..]); }
    if !rollback && !compare && argv[argv.len-1] != digest(expected[..])[..] {
        return report(action,"blocked","source_changed",expected[..]);
    }
    var previous = Batch { .. };
    var actual = str("null");
    var delta = str("null");
    var inputs: u8[>..] = [];
    var pinned: u8[>..] = [];
    var protected_path: u8[>..] = [];
    var old: u8[>..] = [];
    if recovery {
        if !interrupted(peer[..],original,previous) {
            return report(action,"blocked","invalid_pending",expected[..]);
        }
        format(inputs,peer[..],"/.pending/files");
    } else {
        pinned.append(if compare { argv[5] } else if rollback { argv[8] } else { argv[6] });
        if !sealed(peer[..],pinned[..],previous) {
            return report(action,"blocked",if rollback { "current_changed" } else { "base_changed" },expected[..]);
        }
        delta = delta_items(previous,original,pinned[..]);
        if compare {
            return report(action,"compared","",expected[..],inventory(previous)[..],delta[..]);
        }
        protected_path.append(peer[..]);
        if rollback { old.append(root); }
        format(inputs,peer[..],"/ready/files");
    }
    let target = destination(root,argv[4]);
    if target.len == 0 || contained(peer[..],target[..]) || contained(target[..],peer[..]) {
        return report(action,"blocked","unsafe_destination",expected[..]);
    }
    if stat_kind(target[..],false) != 0 {
        return report(action,"blocked","destination_occupied",expected[..]);
    }
    let reason = install(source[..],target[..],original,expected[..],actual,inputs[..],previous,
                         protected_path[..],pinned[..],old[..]);
    let status = if reason.len > 0 { "blocked" } else if rollback { "rollback_ready" }
                 else if recovery { "recovered" } else { "incremented" };
    return report(action,status,reason,expected[..],actual[..],delta[..]);
}

fn run() -> i32 {
    let argv = args();
    if argv.len == 2 && argv[1] == "--version" {
        print("{\"ok\":true,\"app\":\"koffice-migrate\",\"schema\":1,\"scope\":\"final-files\"}");
        return 0;
    }
    if argv.len < 3 { return 2; }
    let action = argv[1];
    let scan = action == "scan";
    let pin = action == "import" && argv.len == 6 && argv[4] == "--expect";
    let update = action == "compare" || action == "increment" || action == "rollback" || action == "recover";
    if action == "compare" {
        if argv.len != 6 || argv[4] != "--base" { return 2; }
    } else if action == "recover" {
        if argv.len != 7 || argv[5] != "--expect" { return 2; }
    } else if update {
        if argv.len != 9 || argv[5] != "--base" || argv[7] != "--expect" { return 2; }
    } else if scan {
        if argv.len != 3 { return 2; }
    } else if (action != "dry-run" && action != "import" && action != "verify") ||
              (!pin && argv.len != 4) { return 2; }
    var source: u8[>..] = [];
    var end = argv[2].len;
    while end > 0 && argv[2][end-1] == '/' { end--; }
    if end == 0 || stat_kind(argv[2][..end],false) != 2 || !realpath(argv[2],source) || source[..] == "/" {
        return report(action,"blocked","invalid_source","null");
    }
    if update { return update_batch(source[..]); }
    var b = Batch { .. };
    collect(b,source[..],!scan);
    let expected = inventory(b);
    if b.blocked > 0 { return report(action,"blocked","source_invalid",expected[..]); }
    if b.files == 0 { return report(action,"blocked","empty_batch",expected[..]); }
    if scan { return report(action,"scanned","",expected[..]); }
    if pin && argv[5] != digest(expected[..])[..] { return report(action,"blocked","source_changed",expected[..]); }
    let target = destination(source[..],argv[3]);
    if target.len == 0 { return report(action,"blocked","unsafe_destination",expected[..]); }
    var actual = str("null");
    if stat_kind(target[..],false) != 0 {
        var names: u8[>..] = [];
        if !list_dir(target[..],names) || names[..] != "ready\n" {
            return report(action,"blocked","destination_occupied",expected[..]);
        }
        let reason = verify(str(target[..],"/ready")[..],b,expected[..],actual);
        if reason.len > 0 { return report(action,"blocked",reason,expected[..],actual[..]); }
        return report(action,if action == "verify" { "verified" } else { "unchanged" },"",expected[..],actual[..]);
    }
    if action == "verify" { return report(action,"blocked","destination_missing",expected[..]); }
    if action == "dry-run" { return report(action,"ready_to_import","",expected[..]); }
    let empty = Batch { .. };
    let reason = install(source[..],target[..],b,expected[..],actual,"",empty);
    return report(action,if reason.len > 0 { "blocked" } else { "imported" },reason,expected[..],actual[..]);
}

fn main() {
    let rc = run();
    if rc == 2 { print("{\"ok\":false,\"status\":\"blocked\",\"reason\":\"invalid_arguments\"}"); }
    if rc != 0 { exit(rc); }
}
