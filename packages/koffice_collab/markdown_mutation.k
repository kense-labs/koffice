namespace collab;
import std;
import koffice_grapheme;
import .crdt;
import .replica;

const MAX_MATCHES: i64 = 4096;
const INVALID_MUTATION: const u8[:] = "office.collaboration.mutation_invalid";
const MATCH_CONFLICT: const u8[:] = "office.collaboration.mutation_match_conflict";
const RANGE_INVALID: const u8[:] = "office.collaboration.mutation_range_invalid";
const MUTATION_TOO_LARGE: const u8[:] = "office.collaboration.mutation_too_large";

const FIND_DEFAULT: i64 = 50;
const FIND_MAXIMUM: i64 = 200;

struct TextHits {
    total: i64 = 0,
    offsets: i64[..200] = [],
}

fn find_replica_text(r: const ReplicaStore&, needle: const u8[:]) -> TextHits {
    var page = TextHits { .. };
    var positions: MatchPosition[>..] = [];
    page.total = min(MAX_MATCHES,text_positions(r.content[..],needle,FIND_MAXIMUM,positions));
    for hit in positions { page.offsets.push(hit.index_utf16); }
    return page;
}

struct MatchPosition {
    offset: i64,
    index_utf16: i64,
}

// Find and replace use the same non-overlapping walk. Count one extra hit
// so a truncated find result cannot authorize an incomplete replacement.
fn text_positions(source: const u8[:], needle: const u8[:], limit: i64, hits: MatchPosition[>..]&) -> i64 {
    if needle.len == 0 { return 0; }
    var pos = 0;
    var offset = 0;
    var count = 0;
    let width = grapheme::utf16_len(needle);
    while pos + needle.len <= source.len && count <= MAX_MATCHES {
        let gap = find(source[pos..],needle);
        if gap < 0 { break; }
        if count < limit {
            offset += grapheme::utf16_len(source[pos..pos+gap]);
            hits.push(MatchPosition { offset: pos+gap, index_utf16: offset });
            offset += width;
        }
        count++;
        pos += gap + needle.len;
    }
    return count;
}

root struct MutationReport {
    structured: bool = false,
    state_changed: bool = true,
    edit_sequence: i64 = 0,
    cursor: u8[>..] = [],
    invalid_parameters: bool = false,
    index: i64 = -1,
    deleted: i64 = -1,
    length: i64 = -1,
    caret: i64 = -1,
    expected: i64 = -1,
    actual: i64 = -1,
    occurrence: i64 = -1,
    anchor: i64 = -1,
    observed: i64 = -1,
}

struct MarkdownRange {
    index: i64,
    delete: i64,
}

struct MatchSelection {
    expected: i64,
    occurrence: i64 = 0,
    index: i64 = -1,
}

fn splice_markdown(doc: ycrdt::YDoc&, root: const u8[:], source: const u8[:], range: MarkdownRange,
                   expected: const u8[:], insert: const u8[:], out: u8[>..]&, report: MutationReport&) -> i64, const u8[:] {
    let begin = grapheme::utf16_to_byte_offset(source,range.index);
    let end = grapheme::utf16_to_byte_offset(source,range.index+range.delete);
    report.index = range.index;
    report.deleted = range.delete;
    if begin < 0 || end < 0 {
        report.length = grapheme::utf16_len(source);
        return 0,RANGE_INVALID;
    }
    if source[begin..end] != expected { return 0,MATCH_CONFLICT; }
    if source.len-(end-begin)+insert.len > MAX_MESSAGE { return 0,MUTATION_TOO_LARGE; }
    ycrdt::ydoc_text_splice(doc,root,range.index,range.delete,insert);
    out.append(source[..begin]);
    out.append(insert);
    out.append(source[end..]);
    return range.index+grapheme::utf16_len(insert),"";
}

// Preserve the unchanged Y.Text items so a concurrent edit outside the
// replaced interval keeps its original anchors. Split only at scalar edges.
fn rewrite_markdown(doc: ycrdt::YDoc&, root: const u8[:], source: const u8[:], replacement: const u8[:],
                    out: u8[>..]&) -> i64 {
    var prefix = 0;
    let common = min(source.len,replacement.len);
    while prefix < common && source[prefix] == replacement[prefix] { prefix++; }
    while prefix > 0 && prefix < source.len && (source[prefix]&192) == 128 { prefix--; }
    var suffix = 0;
    while suffix < common-prefix && source[source.len-1-suffix] == replacement[replacement.len-1-suffix] { suffix++; }
    while suffix > 0 && (source[source.len-suffix]&192) == 128 { suffix--; }
    let old = source[prefix..source.len-suffix];
    let insert = replacement[prefix..replacement.len-suffix];
    if old.len > 0 || insert.len > 0 {
        ycrdt::ydoc_text_splice(doc,root,grapheme::utf16_len(source[..prefix]),grapheme::utf16_len(old),insert);
    }
    out.append(replacement);
    return grapheme::utf16_len(replacement);
}

fn replace_text_matches(doc: ycrdt::YDoc&, root: const u8[:], source: const u8[:],
                        search: const u8[:], replacement: const u8[:], selection: MatchSelection,
                        out: u8[>..]&, report: MutationReport&) -> i64, const u8[:] {
    let count = selection.expected;
    let nth = selection.occurrence;
    if search.len == 0 { return 0,INVALID_MUTATION; }
    if count < 1 || count > MAX_MATCHES { report.expected = count; return 0,INVALID_MUTATION; }
    if nth < 0 || nth > count {
        report.expected = count;
        report.occurrence = max(nth,0);
        return 0,INVALID_MUTATION;
    }
    if selection.index >= 0 && nth == 0 && count != 1 {
        report.expected = count;
        return 0,INVALID_MUTATION;
    }
    var hits: MatchPosition[>..] = [];
    let actual = text_positions(source,search,count,hits);
    if actual != count { report.expected = count; report.actual = actual; return 0,MATCH_CONFLICT; }
    let first = if nth == 0 { 0 } else { nth-1 };
    let end = if nth == 0 { count } else { nth };
    if selection.index >= 0 && hits[first].index_utf16 != selection.index {
        report.anchor = selection.index;
        report.observed = hits[first].index_utf16;
        return 0,MATCH_CONFLICT;
    }
    if source.len + (replacement.len-search.len)*(end-first) > MAX_MESSAGE { return 0,MUTATION_TOO_LARGE; }
    let deleted = grapheme::utf16_len(search);
    let inserted = grapheme::utf16_len(replacement);
    var pos = 0;
    for i in first..end {
        out.append(source[pos..hits[i].offset]);
        out.append(replacement);
        pos = hits[i].offset+search.len;
    }
    out.append(source[pos..]);
    if search != replacement {
        // Start at the end to keep earlier source offsets unchanged.
        var i = end;
        while i > first {
            i--;
            ycrdt::ydoc_text_splice(doc,root,hits[i].index_utf16,deleted,replacement);
        }
    }
    return hits[end-1].index_utf16 + (end-first-1)*(inserted-deleted) + inserted,"";
}
