// Host-side file identity shared by the CLI, MCP and desktop. The session
// engine can be embedded without importing this filesystem adapter.
namespace file_output;
import std;
import os;
import path;

fn same_file_path(source: const u8[:], dest: const u8[:]) -> bool {
    if source == dest { return true; }
    var a: u8[>..] = [];
    var b: u8[>..] = [];
    return realpath(source, a) && realpath(dest, b) && a[..] == b[..];
}

// Bind relative inputs to the process working directory. For a new output
// the parent is the only part that can be resolved before writing.
fn resolved_output_path(file: const u8[:]) -> u8[>..] {
    if file.len == 0 || ends_with(file,"/") || ends_with(file,"\\") { return str(file); }
    var parent: u8[>..] = [];
    let dir = path::dir(file);
    if !realpath(if dir.len == 0 { "." } else { dir },parent) { return str(file); }
    var output: u8[>..] = [];
    path::join(parent[..],path::base(file),output);
    return output;
}

// A new output has no final realpath yet. Resolve its parent before
// comparing destinations, including paths written via a directory alias.
fn output_conflict(file: const u8[:], other: const u8[:]) -> bool {
    if file.len == 0 || other.len == 0 { return false; }
    return same_file_path(file,other) || resolved_output_path(file)[..] == resolved_output_path(other)[..];
}

// Missing filenames may resolve to the same entry only after the first
// publication. Leave spelling equivalence to the destination filesystem.
fn output_missing(file: const u8[:]) -> bool {
    return file.len > 0 && stat_kind(file,false) == 0;
}

fn output_appeared(file: const u8[:], was_missing: bool) -> bool {
    return was_missing && stat_kind(file,false) != 0;
}
