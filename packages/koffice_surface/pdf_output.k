// File policy for local page exports. The PDF domain supplies only bytes.
namespace pdf_output;
import std;
import os;
import path;
import crypto;
import dictionary;
import hex;
import json;
import net;
import koffice_pdf;
import koffice_session.file_output;
import .save_recovery;

fn destination(source: const u8[:], suffix: const u8[:]) -> u8[>..] {
    let ext = path::ext(source);
    return str(source[..source.len-ext.len],suffix,".pdf");
}

fn publish(first: const u8[:], left: const u8[:], second: const u8[:], right: const u8[:]) -> const u8[:] {
    // Serialize simultaneous exports from this host using the save lease.
    let lease = save_recovery::claim(file_output::resolved_output_path(first)[..]);
    if lease < 0 { return "file_save_busy"; }
    defer net::close(lease);
    if stat_kind(first,false) != 0 || (second.len > 0 && stat_kind(second,false) != 0) {
        return "export_destination_exists";
    }
    if !write_file_atomic(first,left) { return "export_failed"; }
    if second.len > 0 && (stat_kind(second,false) != 0 || !write_file_atomic(second,right)) {
        let digest = crypto::sha256(left);
        if !save_recovery::unchanged(first,digest[..]) || !delete_file(first) { return "export_rollback_failed"; }
        return "export_failed";
    }
    return "";
}

// Record the bytes actually published. Reopening a path later can report a
// different file, especially when several tabs use the same workspace.
fn receipt(out: u8[>..]&, path: const u8[:], data: const u8[:]) {
    let digest = crypto::sha256(data);
    var hash: u8[>..] = [];
    hex::encode(hash,digest[..]);
    if out.len > 0 { out.push(','); }
    out.append("{\"path\":");
    json::format_string(out,path);
    format(out,",\"bytes\":",data.len,",\"sha256\":\"",hash[..],"\"}");
}

fn write_pages(doc: const pdf::PdfDocument&, source: const u8[:], split: bool,
               reserved: const u8[:][:], explicit: dictionary<u8[32],bool>&,
               receipts: u8[>..]&, selected: const i64[:]) -> const u8[:],i64 {
    let index = doc.active_page;
    if source.len == 0 || index < 0 || index >= doc.pages.len || (split && index+1 == doc.pages.len) {
        return "invalid_page_range",0;
    }
    let first = destination(source,if split { "-part-1" } else { "-extracted" });
    let second = if split { destination(source,"-part-2") } else { str("") };
    for file in reserved {
        if file_output::output_conflict(first[..],file) || file_output::output_conflict(second[..],file) {
            return "conflicting_script_output",0;
        }
    }
    // The active tab may have changed since script validation. Check the two
    // derived paths now, before a later explicit output could replace them.
    if contains(explicit,crypto::sha256(file_output::resolved_output_path(first[..])[..])) ||
       (split && contains(explicit,crypto::sha256(file_output::resolved_output_path(second[..])[..]))) {
        return "conflicting_script_output",0;
    }
    var left: u8[>..] = [];
    var right: u8[>..] = [];
    let start = if split || selected.len > 0 { 0 } else { index };
    let count = if split { index+1 } else { max(1,selected.len) };
    if !pdf::export_pages(doc,start,count,left,selected) ||
        (split && !pdf::export_pages(doc,index+1,doc.pages.len-index-1,right)) {
        return "unsupported_pdf_export",0;
    }
    let issue = publish(first[..],left[..],second[..],right[..]);
    if issue.len > 0 { return issue,0; }
    receipts.clear();
    receipt(receipts,first[..],left[..]);
    if split { receipt(receipts,second[..],right[..]); }
    return "",left.len+right.len;
}
