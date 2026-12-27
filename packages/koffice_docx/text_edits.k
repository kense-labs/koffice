// Match only decoded, contiguous text. Each document adapter supplies the
// physical spans and boundaries that can safely be edited together.
namespace office_text;
import std;
import encoding.xml;
import regex;
import text.unicode;
import json;
import koffice_opc;
import .replace_runs;
import .regex_scalar;
import .template_scan;

const REGEX_INVALID: const u8[:] = "use.office.text_regex_invalid";
const LIMIT: const u8[:] = "use.office.text_replacement_limit";
const EMPTY: const u8[:] = "use.office.text_regex_empty_match";

struct Name {
    from: i64,
    to: i64,
    group: i64,
}

struct Matcher {
    placeholders: bool = false,
    pattern: bool = false,
    compiled: regex::Regex = regex::Regex { .. },
}

struct Change {
    first: i64,
    last: i64,
    start: i64,
    end: i64,
}

root struct Changes {
    template_pool: u8[>..] = [],
    template_entries: TemplateEntry[>..] = [],
    needle: u8[>..] = [],
    occurrence: i64 = 0,
    limit: i64 = 0,
    shared_uses: i64 = 1,
    include_offsets: bool = false,
    page_index: i64 = -1,
    found: i64 = 0,
    written: i64 = 0,
    hits: u8[>..] = [],
    replacement: u8[>..] = [],
    names: Name[>..] = [],
    edits: Change[>..] = [],
    bytes: u8[>..] = [],
}

fn prepare(changes: Changes&, needle: const u8[:], replacement: const u8[:], pattern: bool) -> Matcher, const u8[:] {
    if needle.len == 0 || needle.len > 65536 || !unicode::valid_utf8(needle) { return Matcher { .. },"use.office.text_find_invalid"; }
    if replacement.len > 1048576 || !docx_search::valid_text(replacement) { return Matcher { .. },"use.office.text_replacement_invalid"; }
    if changes.occurrence < 0 || changes.occurrence > 100000 { return Matcher { .. },"use.office.text_occurrence_invalid"; }

    changes.needle.append(needle);
    changes.replacement.append(replacement);

    if pattern {
        var expr: u8[>..] = [];
        var err: u8[>..] = [];
        if needle.len > 4096 || !expression(needle,changes.names,expr) { return Matcher { .. },REGEX_INVALID; }
        var m = Matcher { pattern:true, compiled:regex::compile(expr[..],err) };
        if err.len > 0 { return Matcher { .. },REGEX_INVALID; }
        if m.compiled.nullable { return Matcher { .. },EMPTY; }
        return m,"";
    }
    return Matcher { .. },"";
}

struct RegexFlags {
    dot_all: bool = false,
    fold: bool = false,
}

// K's expression engine matches bytes. Group each UTF-8 scalar and a dot's
// alternatives without assigning capture numbers to the generated groups.
fn expression(pattern: const u8[:], names: Name[>..]&, out: u8[>..]&) -> bool {
    var i = 0;
    var group = 0;
    var scopes: RegexFlags[>..] = [];
    var flags = RegexFlags { .. };
    var header_end = 0;
    while i < pattern.len {
        if out.len > 65536 { return false; }
        let c = pattern[i];
        if c == '\\' {
            if !regex_scalar::escape(pattern,i,out,flags.fold) { return false; }
            continue;
        }
        if c == '[' {
            if !regex_scalar::bracket(pattern,i,out,flags.fold) { return false; }
            continue;
        }
        if c == '(' {
            let suffix = pattern[i+1..];
            scopes.push(flags);
            if starts_with(suffix,"?") {
                var on = true;
                var flag = 1;
                while flag < suffix.len {
                    if suffix[flag] == '-' { on = false; }
                    else if suffix[flag] == 's' { flags.dot_all = on; }
                    else if suffix[flag] == 'i' { flags.fold = on; }
                    else { break; }
                    flag++;
                }
                header_end = i+1+flag;
                if flag > 1 && flag < suffix.len && suffix[flag] == ')' {
                    scopes[scopes.len-1] = flags;
                }
            }
            if starts_with(suffix,"?<") || starts_with(suffix,"?P<") {
                let first = i+1+(if suffix[1] == 'P' { 3 } else { 2 });
                let end = find(pattern[first..],">");
                if end < 1 { return false; }
                for item in names {
                    if pattern[item.from..item.to] == pattern[first..first+end] { return false; }
                }
                header_end = first+end+1;
                group++;
                names.push(Name { from:first, to:first+end, group:group });
            } else if !starts_with(suffix,"?") { group++; }
        } else if c == ')' {
            if scopes.len == 0 { return false; }
            flags = scopes[scopes.len-1];
            scopes.pop();
        }
        if c >= 128 || flags.fold && i >= header_end && regex_scalar::ascii_bridge(c) {
            var cp: u32 = 0;
            var width = 0;
            if !unicode::decode_rune(pattern,i,cp,width) { return false; }
            if !regex_scalar::literal(cp,flags.fold,out) { return false; }
            i += width;
            continue;
        }
        if c == '.' {
            regex_scalar::dot(flags.dot_all,out);
        } else { out.push(c); }
        i++;
    }
    return out.len <= 65536;
}

fn search_result(c: const Changes&, scope: const u8[:], pattern: bool, result: u8[>..]&) {
    result.clear();
    result.append("{\"path\":");
    json::format_string(result,scope);
    format(result,",\"mode\":\"",if pattern { "regex" } else { "literal" },"\",\"matchCount\":",c.found,
           ",\"truncated\":",c.found > c.limit,",\"matches\":[",c.hits[..],"]}");
}

fn record(c: Changes&, part: const u8[:], text: const u8[:], offset: i64) -> const u8[:] {
    if text.len == 0 { return EMPTY; }
    if !unicode::valid_utf8(text) { return REGEX_INVALID; }
    if c.shared_uses < 1 || c.shared_uses > 100000-c.found { return LIMIT; }
    if c.shared_uses > 1 && c.occurrence > c.found && c.occurrence <= c.found+c.shared_uses {
        return "use.office.text_occurrence_ambiguous";
    }
    let stop = c.found+c.shared_uses;
    while c.found < stop && c.found < c.limit {
        c.found++;
        if c.hits.len > 0 { c.hits.push(','); }
        format(c.hits,"{\"occurrence\":",c.found,",\"text\":");
        json::format_string(c.hits,text);
        c.hits.append(",\"part\":");
        json::format_string(c.hits,str("/",part)[..]);
        if c.include_offsets { format(c.hits,",\"offset\":",offset,",\"length\":",text.len); }
        if c.page_index >= 0 { format(c.hits,",\"pageIndex\":",c.page_index); }
        if c.shared_uses > 1 { format(c.hits,",\"sharedUses\":",c.shared_uses); }
        c.hits.push('}');
        if c.hits.len > opc::MAX_INFLATED { return LIMIT; }
    }
    c.found = stop;
    return "";
}

fn expand(captures: regex::Captures, c: Changes&) -> const u8[:] {
    let raw = c.replacement[..];
    var i = 0;
    while i < raw.len {
        let start = i;
        while i < raw.len && raw[i] != '$' { i++; }
        if c.written+i-start > opc::MAX_INFLATED { return LIMIT; }
        c.bytes.append(raw[start..i]);
        c.written += i-start;
        if i == raw.len { break; }
        i++;
        var a = i;
        var b = i;
        if i < raw.len && raw[i] == '{' {
            let n = find(raw[i+1..],"}");
            if n >= 0 { a = i+1; b = a+n; i = b+1; }
        } else {
            while b < raw.len {
                let ch = raw[b];
                if !((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || ch == '_') { break; }
                b++;
            }
            i = b;
        }
        if a == b {
            if i > a { continue; }
            if i < raw.len && raw[i] == '$' { i++; }
            if c.written >= opc::MAX_INFLATED { return LIMIT; }
            c.written++;
            c.bytes.push('$');
            continue;
        }
        let index,valid = parse_int(raw[a..b]);
        var idx = if valid { index } else { -1 };
        if !valid {
            for item in c.names {
                if raw[a..b] == c.needle[item.from..item.to] { idx = item.group; break; }
            }
        }
        if idx < 0 || idx >= captures.slots.len/2 { continue; }
        let group = regex::group(captures,idx);
        if !unicode::valid_utf8(group) { return REGEX_INVALID; }
        if c.written+group.len > opc::MAX_INFLATED { return LIMIT; }
        c.bytes.append(group);
        c.written += group.len;
    }
    return "";
}

fn scan(m: Matcher&, c: Changes&, part: const u8[:], text: u8[:]) -> const u8[:] {
    c.edits.clear();
    c.bytes.clear();
    if m.placeholders { return scan_template(c,text); }
    if m.pattern {
        regex::each_captures(m.compiled,text) { caps =>
            let first = caps.slots[0];
            let last = caps.slots[1];
            let issue = record(c,part,text[first..last],first);
            if issue.len > 0 { return issue; }
            if c.limit == 0 && (c.occurrence == 0 || c.occurrence == c.found) {
                let start = c.bytes.len;
                let err = expand(caps,c);
                if err.len > 0 { return err; }
                c.edits.push(Change { first:first,last:last,start:start,end:c.bytes.len });
            }
        };
    } else {
        var i = 0;
        while i < text.len {
            let pos = find(text[i..],c.needle[..]);
            if pos < 0 { break; }
            let first = i+pos;
            i = first+c.needle.len;
            let issue = record(c,part,text[first..i],first);
            if issue.len > 0 { return issue; }
            if c.limit == 0 && (c.occurrence == 0 || c.occurrence == c.found) {
                c.written += c.replacement.len;
                if c.written > opc::MAX_INFLATED { return LIMIT; }
                let start = c.bytes.len;
                c.bytes.append(c.replacement[..]);
                c.edits.push(Change { first:first,last:i,start:start,end:c.bytes.len });
            }
        }
    }
    return "";
}

// Runs can split a match. The first run owns the replacement, while later
// runs keep the part of their text beyond the match and their original XML.
fn apply_runs(m: Matcher&, changes: Changes&, part: const u8[:], src: const u8[:],
              seq: docx_search::Sequence&, copied: i64&, out: u8[>..]&, word: bool = false) -> const u8[:] {
    let error = scan(m,changes,part,seq.text[..]);
    if error.len > 0 || changes.edits.len == 0 { return error; }
    var index = 0;
    var consumed = 0;
    var value: u8[>..] = [];
    for f in seq.parts {
        var cursor = max(consumed,f.first);
        if cursor == f.first && (index == changes.edits.len || changes.edits[index].first >= f.last) { continue; }
        value.clear();
        while index < changes.edits.len && changes.edits[index].first < f.last {
            let edit = changes.edits[index];
            value.append(seq.text[cursor..edit.first]);
            value.append(changes.bytes[edit.start..edit.end]);
            cursor = edit.last;
            consumed = cursor;
            index++;
        }
        if cursor < f.last { value.append(seq.text[cursor..f.last]); }
        if value[..] == seq.text[f.first..f.last] { continue; }
        if word && value.len > 0 && (xml::is_ws(value[0]) || xml::is_ws(value[value.len-1])) {
            if !docx_search::preserve_spaces(src,f,out,copied) { return "use.office.text_scope_invalid"; }
        }
        out.append(src[copied..f.start]);
        xml::escape_text(value[..],out);
        if out.len > opc::MAX_INFLATED { return LIMIT; }
        copied = f.end;
    }
    return "";
}
