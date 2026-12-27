// A single-file offline provider. The K CLI is the reference payload and also
// the independent checksum source on every start. Never execute a supplied path.
namespace compat;
import std;
import os;
import path;
import json;
import text.unicode;
import crypto;
import hex;

fn policy_flag(key: const u8[:]) -> i64 {
    var value: u8[>..] = [];
    if !env(key,value) { return 0; }
    if value.len == 0 { return 1; }
    for i in value.len {
        if value[i] >= 'A' && value[i] <= 'Z' { value[i] += 32; }
    }
    let s = trim(value[..]);
    if s == "true" || s == "yes" || s == "1" || s == "on" { return 1; }
    if s == "false" || s == "no" || s == "0" || s == "off" { return 0; }
    return -1;
}

fn install_policy() -> const u8[:] {
    let a = policy_flag("ASTER_NO_AUTO_INSTALL");
    let b = policy_flag("ASTER_OFFLINE");
    let c = policy_flag("KOFFICE_NO_AUTO_INSTALL");
    if a < 0 || b < 0 || c < 0 { return "use.first_use.policy_invalid"; }
    if a+b+c > 0 { return "use.office.auto_install_disabled"; }
    return "";
}

fn private_dir(dir: const u8[:]) -> bool {
    return stat_kind(dir,false) == 2 && (stat_mode(dir,false) & 511) == 448;
}

fn prepare(dir: const u8[:]) -> bool {
    if private_dir(dir) { return true; }
    if !os_detail::make_dir_exclusive(dir) { return private_dir(dir); }
    if chmod(dir,448) && private_dir(dir) { return true; }
    delete_dir(dir);
    return false;
}

fn source_bytes(image: u8[>..]&) -> bool {
    var command: u8[>..] = [];
    var folder: u8[>..] = [];
    var program: u8[>..] = [];
    var base: u8[>..] = [];
    arg(0,command);
    if command.len == 0 || !resource_dir(folder) || !realpath(folder[..],base) { return false; }
    if path::base(command[..]) == command[..] {
        let candidate = str(folder[..],command[..]);
        if !realpath(candidate[..],program) { return false; }
    } else if !realpath(command[..],program) { return false; }
    let file = program[..];
    return path::dir(file) == base[..] && stat_kind(file,false) == 1 &&
           (stat_mode(file,false) & 73) != 0 && read_file(file,image) && image.len > 0;
}

fn matches(file: const u8[:], image: const u8[:], managed: bool) -> bool {
    if stat_kind(file,false) != 1 || stat_size(file,false) != image.len { return false; }
    let mode = stat_mode(file,false) & 511;
    if (managed && mode != 448) || (mode & 64) == 0 || (mode & 18) != 0 { return false; }
    var contents: u8[>..] = [];
    return read_file(file,contents) && contents[..] == image;
}

fn publish(dir: const u8[:], file: const u8[:], image: const u8[:]) -> bool {
    // Prepare, verify, flush and chmod in the same private directory. Commit
    // only by rename, so repair never removes or truncates the previous file.
    var entropy: u8[16] = [0; 16];
    if !random_bytes(entropy[..]) { return false; }
    var tag: u8[>..] = [];
    hex::encode(tag,entropy[..]);
    let dest = str(dir,"/.stage-",tag[..]);
    if stat_kind(dest[..],false) != 0 || !write_file_atomic(dest[..],image) { return false; }
    defer delete_file(dest[..]);
    if !chmod(dest[..],448) || !sync_file(dest[..]) || !matches(dest[..],image,true) { return false; }
    let kind = stat_kind(file,false);
    return (kind == 0 || kind == 1) && private_dir(dir) && rename_file(dest[..],file);
}

fn status(ready: bool, src: const u8[:], file: const u8[:], managed_root: const u8[:],
          version: const u8[:], image: const u8[:], out: u8[>..]&) {
    let digest = crypto::sha256(image);
    var encoded: u8[>..] = [];
    hex::encode(encoded,digest[..]);
    format(out,"{\"compatible\":",ready,",\"runtime\":\"koffice-pure-k\",\"available\":",ready,
           ",\"source\":\"",src,"\",\"tools\":23,\"yjsWireVersion\":1,\"managedRoot\":");
    if managed_root.len == 0 { out.append("null"); } else { json::format_string(out,managed_root); }
    if ready {
        out.append(",\"path\":");
        json::format_string(out,file);
        format(out,",\"version\":\"",version,"\",\"artifactSha256\":\"",encoded[..],
               "\",\"artifactBytes\":",image.len,",\"detail\":\"KOffice native compatibility provider is ready.\"}");
    } else {
        out.append(",\"path\":null,\"version\":null,\"detail\":\"KOffice compatibility provider is missing or invalid.\"}");
    }
}

fn resolve(install: bool, version: const u8[:], out: u8[>..]&) -> const u8[:] {
    var explicit_path: u8[>..] = [];
    if !env("KOFFICE_COMPAT_EXECUTABLE",explicit_path) || explicit_path.len == 0 {
        env("ASTER_OFFICECLI_EXECUTABLE",explicit_path);
    }
    var image: u8[>..] = [];
    if !source_bytes(image) { return "use.office.compat_source_invalid"; }
    var home: u8[>..] = [];
    var canonical: u8[>..] = [];
    var root: u8[>..] = [];
    if env("HOME",home) && path::is_abs(home[..]) && unicode::valid_utf8(home[..]) &&
       realpath(home[..],canonical) && canonical.len > 1 && is_dir(canonical[..]) {
        root = str(canonical[..],"/.koffice-compat");
    }
    if explicit_path.len > 0 {
        if !path::is_abs(explicit_path[..]) || !unicode::valid_utf8(explicit_path[..]) ||
           !matches(explicit_path[..],image[..],false) { return "use.office.explicit_provider_invalid"; }
        status(true,"environment",explicit_path[..],root[..],version,image[..],out);
        return "";
    }
    if root.len == 0 { return "use.office.install_root_invalid"; }
    let dir = str(root[..],"/",version);
    let file = str(dir[..],"/koffice-cli");
    let ready = private_dir(root[..]) && private_dir(dir[..]) && matches(file[..],image[..],true);
    if !ready && !install {
        status(false,"missing","",root[..],version,image[..],out);
        return "";
    }
    if !ready {
        let blocked = install_policy();
        if blocked.len != 0 { return blocked; }
        if !prepare(root[..]) || !prepare(dir[..]) || !publish(dir[..],file[..],image[..]) {
            return "use.office.install_failed";
        }
    }
    status(true,"managed",file[..],root[..],version,image[..],out);
    return "";
}
