// A pending save is never replayed into a document on open. The host can
// extract a verified copy, leaving the original and its history untouched.
namespace save_recovery;
import std;
import os;
import net;
import path;
import crypto;
import hex;

const LIMIT: i64 = 134217728;
const HEADER: i64 = 132;

fn digest_matches(data: const u8[:], expected: const u8[:]) -> bool {
    let hash = crypto::sha256(data);
    return hash[..] == expected;
}

fn location(file: const u8[:]) -> u8[>..] {
    var resolved: u8[>..] = [];
    if !realpath(file,resolved) { return []; }
    return resolved;
}

fn directory(file: const u8[:]) -> u8[>..] {
    let key = crypto::sha256(file);
    var name: u8[>..] = [];
    hex::encode(name,key[..]);
    return str(path::dir(file),"/.koffice-save-",name[..]);
}

// As for room journals, an exclusive loopback binding is released by the
// kernel on process death. A port collision rejects the save conservatively.
fn claim(file: const u8[:]) -> i64 {
    let hash = crypto::sha256(file);
    let n = (hash[0] as i64) * 256 + hash[1];
    return net::bind_udp("127.0.0.1",(16000 + n % 32000) as i32);
}

fn private_dir(dir: const u8[:]) -> bool {
    return stat_kind(dir,false) == 2 && (stat_mode(dir,false) & 511) == 448;
}

fn unchanged(file: const u8[:], base: const u8[:]) -> bool {
    if stat_kind(file,false) != 1 || stat_size(file,false) > LIMIT { return false; }
    var bytes: u8[>..] = [];
    return read_file(file,bytes) && digest_matches(bytes[..],base);
}

// Never traverse a recovery link or recursively remove an unknown tree.
fn cleanup(dir: const u8[:]) -> bool {
    if !private_dir(dir) { return false; }
    let payload = str(dir,"/pending");
    let info = str(dir,"/receipt");
    let a = stat_kind(payload[..],false);
    let b = stat_kind(info[..],false);
    if (a != 0 && a != 1) || (b != 0 && b != 1) { return false; }
    if a == 1 && !delete_file(payload[..]) { return false; }
    if b == 1 && !delete_file(info[..]) { return false; }
    return delete_dir(dir);
}

// The receipt binds the canonical destination, observed base and complete
// serialized bytes. Checksums detect corruption, not authorship.
fn stage(file: const u8[:], base: const u8[:], data: const u8[:]) -> bool {
    let dir = directory(file);
    if data.len > LIMIT || base.len != 32 || !os_detail::make_dir_exclusive(dir[..]) { return false; }
    if !chmod(dir[..],448) || !private_dir(dir[..]) { delete_dir(dir[..]); return false; }
    let info = str(dir[..],"/receipt");
    let payload = str(dir[..],"/pending");
    let key = crypto::sha256(file);
    let digest = crypto::sha256(data);
    var record: u8[>..] = [];
    record.append("KOS1");
    record.append(key[..]);
    record.append(base);
    record.append(digest[..]);
    let checksum = crypto::sha256(record[..]);
    record.append(checksum[..]);
    if !write_file_atomic(info[..],record[..]) || !chmod(info[..],384) ||
       !write_file_atomic(payload[..],data) || !chmod(payload[..],384) {
        cleanup(dir[..]);
        return false;
    }
    return true;
}

fn inspect(file: const u8[:], base: const u8[:], out: u8[>..]&) -> const u8[:] {
    out.clear();
    let dir = directory(file);
    let info = str(dir[..],"/receipt");
    let payload = str(dir[..],"/pending");
    var record: u8[>..] = [];
    if !private_dir(dir[..]) || stat_kind(info[..],false) != 1 ||
       stat_size(info[..],false) != HEADER || !read_file(info[..],record) ||
       record.len != HEADER || record[..4] != "KOS1" ||
       !digest_matches(record[..100],record[100..]) || !digest_matches(file,record[4..36]) {
        return "recovery_invalid";
    }
    if stat_kind(payload[..],false) == 0 {
        if record[68..100] == base { return "recovery_already_saved"; }
        return "recovery_incomplete";
    }
    if stat_kind(payload[..],false) != 1 || stat_size(payload[..],false) > LIMIT ||
       !read_file(payload[..],out) || !digest_matches(out[..],record[68..100]) {
        out.clear();
        return "recovery_invalid";
    }
    if record[36..68] != base { return "recovery_source_changed"; }
    return "";
}

fn save(file: const u8[:], base: const u8[:], data: const u8[:], dirty: bool) -> const u8[:] {
    let lease = claim(file);
    if lease < 0 { return "file_save_busy"; }
    defer net::close(lease);
    if !unchanged(file,base) { return "file_changed_on_disk"; }
    if !dirty { return ""; }
    let mode = stat_mode(file,false) & 511;
    if (mode & 146) == 0 { return "file_write_failed"; }
    let dir = directory(file);
    if stat_kind(dir[..],false) != 0 {
        var prior: u8[>..] = [];
        let reason = inspect(file,base,prior);
        if reason.len == 0 { return "recovery_pending"; }
        // Crash after rename, before staging the payload, or during cleanup.
        if reason != "recovery_already_saved" && reason != "recovery_incomplete" { return reason; }
        if !cleanup(dir[..]) { return "recovery_cleanup_failed"; }
    }
    if !stage(file,base,data) { return "file_write_failed"; }
    let payload = str(dir[..],"/pending");
    let digest = crypto::sha256(data);
    if !private_dir(dir[..]) || !unchanged(payload[..],digest[..]) ||
       !chmod(payload[..],mode) || !sync_file(payload[..]) { return "file_write_failed"; }
    // Check as late as possible. There is no filesystem CAS against a writer
    // outside this protocol between the final check and rename.
    if !unchanged(file,base) || (stat_mode(file,false) & 511) != mode { return "file_changed_on_disk"; }
    if !rename_file(payload[..],file) { return "file_write_failed"; }
    if !unchanged(file,digest[..]) { return "file_changed_on_disk"; }
    if !cleanup(dir[..]) { return "recovery_cleanup_failed"; }
    return "";
}

fn recover(file: const u8[:], base: const u8[:], destination: const u8[:]) -> const u8[:] {
    let lease = claim(file);
    if lease < 0 { return "file_save_busy"; }
    defer net::close(lease);
    let dir = directory(file);
    var data: u8[>..] = [];
    let reason = inspect(file,base,data);
    if reason.len > 0 { return reason; }
    if !unchanged(file,base) { return "file_changed_on_disk"; }
    if destination.len == 0 || stat_kind(destination,false) != 0 { return "recovery_destination_exists"; }
    let parent = location(path::dir(destination));
    if parent[..] != path::dir(file) { return "recovery_destination_invalid"; }
    let payload = str(dir[..],"/pending");
    if !chmod(payload[..],384) || !sync_file(payload[..]) || stat_kind(destination,false) != 0 ||
        !rename_file(payload[..],destination) { return "file_write_failed"; }
    let digest = crypto::sha256(data[..]);
    if !unchanged(destination,digest[..]) { return "recovery_copy_changed"; }
    if !cleanup(dir[..]) { return "recovery_cleanup_failed"; }
    return "";
}
