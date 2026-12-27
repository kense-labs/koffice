// A typed hyperlink stores an inert target. Neither validation nor reading a
// relationship performs a network request or resolves a local filesystem path.
namespace ooxml;
import std;
import url;
import net.ip;
import text.unicode;
import koffice_grapheme;
import .hyperlinks_opc;
import .tables_selector;
import .named_identity;
import koffice_formula;

root struct Hyperlink {
    external: bool = true,
    target: u8[>..] = [],
    display: u8[>..] = [],
    tooltip: u8[>..] = [],
    has_display: bool = false,
    has_tooltip: bool = false,
}

const HYPERLINK_URI_INVALID: const u8[:] = "use.office.hyperlink_uri_invalid";

fn hyperlink_text(value: const u8[:], limit: i64) -> bool {
    if value.len == 0 || value.len > limit || !unicode::valid_utf8(value) { return false; }
    var first = true;
    var space = false;
    each_utf8(value) { cp =>
        if cp < 32 || (cp >= 127 && cp <= 159) || cp == 65534 || cp == 65535 { return false; }
        space = (grapheme::traits(cp) & 128) != 0;
        if first && space { return false; }
        first = false;
    }
    return !space;
}

fn hyperlink_uri(value: const u8[:]) -> bool {
    if !hyperlink_text(value,2048) { return false; }
    var parsed = url::Url { .. };
    // URL parsing tolerates spaces in the path and query. Encoded spaces in
    // an authority are rejected by the decoded-host check below.
    var encoded: u8[>..] = [];
    for ch in value {
        if ch == ' ' { encoded.append("%20"); }
        else { encoded.push(ch); }
    }
    if !url::parse(encoded[..],parsed) { return false; }
    if parsed.scheme[..] == "mailto" { return parsed.path.len > 0; }
    if (parsed.scheme[..] != "http" && parsed.scheme[..] != "https") ||
        parsed.userinfo.len != 0 || parsed.host.len == 0 { return false; }
    if starts_with(value[parsed.scheme.len+1..],"//[") {
        var address = ip::IpAddr { .. };
        return ip::parse_v6(parsed.host[..],address);
    }
    var host: u8[>..] = [];
    if !url::percent_decode(parsed.host[..],host) || !unicode::valid_utf8(host[..]) { return false; }
    for ch in host {
        if ch <= 32 || ch == 127 || contains("#%/:<>?@[\\]^|",ch) { return false; }
    }
    return true;
}

fn validate_hyperlink(link: const Hyperlink&) -> const u8[:] {
    if link.external {
        if !hyperlink_uri(link.target[..]) { return HYPERLINK_URI_INVALID; }
    } else if !hyperlink_text(link.target[..],2048) { return "use.office.hyperlink_location_invalid"; }
    if link.has_display && !hyperlink_text(link.display[..],32768) { return "use.office.hyperlink_display_invalid"; }
    if link.has_tooltip && !hyperlink_text(link.tooltip[..],4096) { return "use.office.hyperlink_tooltip_invalid"; }
    return "";
}

fn hyperlink_matches(path: const u8[:], ref: const u8[:], text: const u8[:], link: const Hyperlink&,
                      kind: const u8[:], rid: const u8[:], filters: const u8[:], index: i64,
                      action: const u8[:] = "") -> bool {
    var pos = 0;
    var key: u8[>..] = [];
    var value: u8[>..] = [];
    var present = false;
    while pos < filters.len {
        if starts_with(filters[pos..],":contains(") {
            let end = selector_separator(filters,pos+10,')');
            if end < 0 { return false; }
            let raw = trim(filters[pos+10..end]);
            let quoted = raw.len >= 2 && (raw[0] == '"' || raw[0] == 39) && raw[0] == raw[raw.len-1];
            let needle = if quoted { raw[1..raw.len-1] } else { raw };
            if find(formula::lower_ascii(text)[..],formula::lower_ascii(needle)[..]) < 0 { return false; }
            pos = end+1;
            continue;
        }
        if !next_sheet_filter(filters,pos,key,value,present) { return false; }
        let k = key[..];
        if present && named_digits(k) {
            if index <= 0 || k != str(index)[..] { return false; }
            continue;
        }
        let actual = if sheet_equal(k,"target") { link.target[..] }
            else if sheet_equal(k,"text") || sheet_equal(k,"value") { text }
            else if sheet_equal(k,"ref") { ref }
            else if sheet_equal(k,"display") { link.display[..] }
            else if sheet_equal(k,"tooltip") { link.tooltip[..] }
            else if sheet_equal(k,"action") { action }
            else if sheet_equal(k,"targetKind") { kind }
            else if sheet_equal(k,"path") { path }
            else if sheet_equal(k,"relationshipId") { rid }
            else if sheet_equal(k,"type") { "hyperlink" }
            else { "" };
        if actual.len == 0 || (!present && !sheet_equal(actual,value[..])) { return false; }
    }
    return true;
}
