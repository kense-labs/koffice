// Pure K GFM Markdown Engine, UTF-16 Source Command Processor,
// Split-Pane / Scroll-Sync / Independent Undo-Redo & IME Session Controller.
// Aligned with aster-office Markdown Editor (@aster-ai-lab/office).
namespace markdown;
import std;
import fmt;
import koffice_policy;
import koffice_grapheme;

const MODE_VISUAL: i64 = 0;
const MODE_SOURCE: i64 = 1;
const MODE_SPLIT: i64 = 2;

const BLOCK_PARAGRAPH: i64 = 0;
const BLOCK_HEADING: i64 = 1;
const BLOCK_CODE: i64 = 2;
const BLOCK_QUOTE: i64 = 3;
const BLOCK_HR: i64 = 4;
const BLOCK_BULLET: i64 = 5;
const BLOCK_ORDERED: i64 = 6;
const BLOCK_TASK: i64 = 7;
const BLOCK_TABLE: i64 = 8;

const SPLIT_MIN_SOURCE: i64 = 240;
const SPLIT_MIN_PREVIEW: i64 = 280;
const SPLIT_SPLITTER_W: i64 = 8;
const READING_WIDTH_PX: i64 = 760;

struct MdBlock {
    kind: i64 = BLOCK_PARAGRAPH,
    level: i64 = 0,       // heading 1..6, or ordered index
    checked: bool = false,// task list checked state
    task_index: i64 = -1, // 0-based task list index
    line_start: i64 = 0,  // 0-based line number
    line_end: i64 = 0,
    source_offset: i64 = -1, // Byte of the checkbox mark or start of the table.
    text_off: i64 = 0,
    text_len: i64 = 0,
    meta_off: i64 = 0,    // fenced code language or table cols count
    meta_len: i64 = 0,
}

struct MdStats {
    valid: bool = true,
    line_count: i64 = 0,
    char_count_utf16: i64 = 0,
    word_count: i64 = 0,
    heading_count: i64 = 0,
    task_total: i64 = 0,
    task_checked: i64 = 0,
    table_count: i64 = 0,
    code_block_count: i64 = 0,
    link_count: i64 = 0,
    image_count: i64 = 0,
}

root struct MdDocument {
    blocks: MdBlock[>..] = [],
    text_pool: u8[>..] = [],
    stats: MdStats = MdStats { .. },
}

// Validate raw markdown bytes: reject NUL bytes and invalid UTF-8 sequences.
fn validate_markdown_bytes(data: const u8[:]) -> bool, u8[..64] {
    var err: u8[..64] = "";
    var i = 0;
    while i < data.len {
        let b = data[i];
        if b == 0 {
            err.append("markdown contains NUL byte");
            return false, err;
        }
        if b < 0x80 {
            i++;
        } else if (b & 0xE0) == 0xC0 {
            if i + 1 >= data.len || (data[i + 1] & 0xC0) != 0x80 || b < 0xC2 {
                err.append("invalid 2-byte UTF-8 sequence");
                return false, err;
            }
            i += 2;
        } else if (b & 0xF0) == 0xE0 {
            if i + 2 >= data.len || (data[i + 1] & 0xC0) != 0x80 || (data[i + 2] & 0xC0) != 0x80 {
                err.append("invalid 3-byte UTF-8 sequence");
                return false, err;
            }
            i += 3;
        } else if (b & 0xF8) == 0xF0 {
            if i + 3 >= data.len || (data[i + 1] & 0xC0) != 0x80 || (data[i + 2] & 0xC0) != 0x80 || (data[i + 3] & 0xC0) != 0x80 || b > 0xF4 {
                err.append("invalid 4-byte UTF-8 sequence");
                return false, err;
            }
            i += 4;
        } else {
            err.append("invalid UTF-8 leading byte");
            return false, err;
        }
    }
    return true, err;
}

// Allow http:, https:, mailto:, fragment #, or relative paths; reject javascript:/data:/vbscript:.
fn validate_url(raw: const u8[:]) -> bool {
    let s = trim(raw);
    if s.len == 0 { return false; }
    var low: u8[..16] = [];
    for ch in s {
        if low.len >= 16 { break; }
        if ch >= 'A' && ch <= 'Z' { low.push(ch + 32); } else { low.push(ch); }
    }
    if starts_with(low[..], "javascript:") || starts_with(low[..], "data:") || starts_with(low[..], "vbscript:") {
        return false;
    }
    if starts_with(low[..], "http://") || starts_with(low[..], "https://") || starts_with(low[..], "mailto:") {
        return true;
    }
    if starts_with(s, "/") || starts_with(s, "./") || starts_with(s, "../") || starts_with(s, "#") {
        return true;
    }
    // Plain relative filename (must not contain unknown scheme colon before slash)
    let colon = find(s, ":");
    let slash = find(s, "/");
    if colon >= 0 && (slash < 0 || colon < slash) { return false; }
    return true;
}

fn is_hr_line(t: const u8[:]) -> bool {
    if t.len < 3 { return false; }
    let ch = t[0];
    if ch != '-' && ch != '*' && ch != '_' { return false; }
    var cnt = 0;
    for b in t {
        if b == ch { cnt++; }
        else if b != ' ' && b != '\t' { return false; }
    }
    return cnt >= 3;
}

fn is_table_delim_line(t: const u8[:]) -> bool {
    if find(t, "-") < 0 || find(t, "|") < 0 { return false; }
    for b in t {
        if b != '|' && b != '-' && b != ':' && b != ' ' && b != '\t' { return false; }
    }
    return true;
}

fn count_inline_links_images(line: const u8[:]) -> i64, i64 {
    var links = 0;
    var imgs = 0;
    var i = 0;
    while i < line.len {
        if line[i] == '[' {
            let rel_c = find(line[i + 1..], "](");
            if rel_c >= 0 {
                let close = i + 1 + rel_c;
                let rel_e = find(line[close + 2..], ")");
                if rel_e >= 0 {
                    let end_p = close + 2 + rel_e;
                    if i > 0 && line[i - 1] == '!' { imgs++; } else { links++; }
                    i = end_p + 1;
                    continue;
                }
            }
        }
        i++;
    }
    return links, imgs;
}

fn push_pool(doc: MdDocument&, s: const u8[:]) -> i64, i64 {
    let off = doc.text_pool.len;
    doc.text_pool.append(s);
    return off, s.len;
}

// Parse GFM markdown into blocks and full statistics.
fn parse(src: const u8[:], doc: MdDocument&) -> bool {
    doc.blocks.clear();
    doc.text_pool.clear();
    doc.stats = MdStats { .. };
    let ok, _ = validate_markdown_bytes(src);
    doc.stats.valid = ok;
    if !ok { return false; }

    doc.stats.char_count_utf16 = grapheme::utf16_len(src);
    let _, _, words = grapheme::measure(src);
    doc.stats.word_count = words;

    // Split line byte ranges
    var lstarts: i64[>..] = [];
    var lends: i64[>..] = [];
    var pos = 0;
    while pos <= src.len {
        var e = pos;
        while e < src.len && src[e] != '\n' { e++; }
        var clean_e = e;
        if clean_e > pos && src[clean_e - 1] == '\r' { clean_e--; }
        lstarts.push(pos);
        lends.push(clean_e);
        if e >= src.len { break; }
        pos = e + 1;
    }
    doc.stats.line_count = if src.len == 0 { 0 } else { lstarts.len };

    var li = 0;
    var task_idx = 0;
    while li < lstarts.len {
        let line = src[lstarts[li]..lends[li]];
        let t = trim(line);
        if t.len == 0 {
            li++;
            continue;
        }

        // Count inline links & images
        let lnk, img = count_inline_links_images(line);
        doc.stats.link_count += lnk;
        doc.stats.image_count += img;

        // 1. Fenced code block (``` or ~~~)
        if starts_with(t, "```") || starts_with(t, "~~~") {
            let fence = t[..3];
            let lang = trim(t[3..]);
            let start_li = li;
            li++;
            var body: u8[>..] = [];
            while li < lstarts.len {
                let cl = src[lstarts[li]..lends[li]];
                if starts_with(trim(cl), fence) { li++; break; }
                if body.len > 0 { body.push('\n'); }
                body.append(cl);
                li++;
            }
            let toff, tlen = push_pool(doc, body[..]);
            let moff, mlen = push_pool(doc, lang);
            doc.blocks.push(MdBlock {
                kind: BLOCK_CODE, line_start: start_li, line_end: max(start_li, li - 1),
                text_off: toff, text_len: tlen, meta_off: moff, meta_len: mlen, ..
            });
            doc.stats.code_block_count++;
            continue;
        }

        // 2. ATX Heading (#..######)
        if t[0] == '#' {
            var h = 0;
            while h < t.len && h < 6 && t[h] == '#' { h++; }
            if h >= 1 && h <= 6 && (h == t.len || t[h] == ' ' || t[h] == '\t') {
                let htext = trim(t[h..]);
                let toff, tlen = push_pool(doc, htext);
                doc.blocks.push(MdBlock {
                    kind: BLOCK_HEADING, level: h, line_start: li, line_end: li,
                    text_off: toff, text_len: tlen, ..
                });
                doc.stats.heading_count++;
                li++;
                continue;
            }
        }

        // 3. Horizontal rule
        if is_hr_line(t) {
            doc.blocks.push(MdBlock { kind: BLOCK_HR, line_start: li, line_end: li, .. });
            li++;
            continue;
        }

        // 4. GFM Pipe Table (header + delimiter row)
        if find(t, "|") >= 0 && li + 1 < lstarts.len && is_table_delim_line(trim(src[lstarts[li + 1]..lends[li + 1]])) {
            let start_li = li;
            li++;
            while li < lstarts.len {
                let rl = src[lstarts[li]..lends[li]];
                if trim(rl).len == 0 || find(rl, "|") < 0 { break; }
                li++;
            }
            let toff, tlen = push_pool(doc, src[lstarts[start_li]..lends[li-1]]);
            doc.blocks.push(MdBlock {
                kind: BLOCK_TABLE, line_start: start_li, line_end: li - 1, source_offset: lstarts[start_li],
                text_off: toff, text_len: tlen, ..
            });
            doc.stats.table_count++;
            continue;
        }

        // 5. Blockquote
        if starts_with(t, ">") {
            let qtxt = trim(if t.len > 1 && t[1] == ' ' { t[2..] } else { t[1..] });
            let toff, tlen = push_pool(doc, qtxt);
            doc.blocks.push(MdBlock {
                kind: BLOCK_QUOTE, line_start: li, line_end: li,
                text_off: toff, text_len: tlen, ..
            });
            li++;
            continue;
        }

        // 6. Task list item (- [ ] / - [x] / - [X])
        if t.len >= 5 && (t[0] == '-' || t[0] == '*' || t[0] == '+') && t[1] == ' ' && t[2] == '[' &&
           (t[3] == ' ' || t[3] == 'x' || t[3] == 'X') && t[4] == ']' {
            let chk = t[3] == 'x' || t[3] == 'X';
            let item = trim(t[5..]);
            let toff, tlen = push_pool(doc, item);
            doc.blocks.push(MdBlock {
                kind: BLOCK_TASK, checked: chk, task_index: task_idx,
                line_start: li, line_end: li, source_offset: lstarts[li]+find(line,t)+3,
                text_off: toff, text_len: tlen, ..
            });
            task_idx++;
            doc.stats.task_total++;
            if chk { doc.stats.task_checked++; }
            li++;
            continue;
        }

        // 7. Bullet list item
        if t.len >= 2 && (t[0] == '-' || t[0] == '*' || t[0] == '+') && (t[1] == ' ' || t[1] == '\t') {
            let item = trim(t[2..]);
            let toff, tlen = push_pool(doc, item);
            doc.blocks.push(MdBlock {
                kind: BLOCK_BULLET, line_start: li, line_end: li,
                text_off: toff, text_len: tlen, ..
            });
            li++;
            continue;
        }

        // 8. Ordered list item (digits + ". ")
        var di = 0;
        while di < t.len && ascii::is_digit(t[di]) { di++; }
        if di > 0 && di + 1 < t.len && t[di] == '.' && t[di + 1] == ' ' {
            let num, _ = parse_int(t[..di]);
            let item = trim(t[di + 2..]);
            let toff, tlen = push_pool(doc, item);
            doc.blocks.push(MdBlock {
                kind: BLOCK_ORDERED, level: num, line_start: li, line_end: li,
                text_off: toff, text_len: tlen, ..
            });
            li++;
            continue;
        }

        // 9. Paragraph
        let toff, tlen = push_pool(doc, line);
        doc.blocks.push(MdBlock {
            kind: BLOCK_PARAGRAPH, line_start: li, line_end: li,
            text_off: toff, text_len: tlen, ..
        });
        li++;
    }
    return true;
}

// Serialize parsed MdDocument back to canonical GFM markdown.
fn serialize(doc: const MdDocument&, out: u8[>..]&) {
    out.clear();
    for bi in doc.blocks.len {
        let b = doc.blocks[bi];
        if bi > 0 { out.push('\n'); }
        let txt = doc.text_pool[b.text_off..b.text_off + b.text_len];
        if b.kind == BLOCK_HEADING {
            for _ in b.level { out.push('#'); }
            out.push(' ');
            out.append(txt);
        } else if b.kind == BLOCK_CODE {
            out.append("```");
            if b.meta_len > 0 { out.append(doc.text_pool[b.meta_off..b.meta_off + b.meta_len]); }
            out.push('\n');
            out.append(txt);
            out.append("\n```");
        } else if b.kind == BLOCK_QUOTE {
            out.append("> ");
            out.append(txt);
        } else if b.kind == BLOCK_HR {
            out.append("---");
        } else if b.kind == BLOCK_TASK {
            if b.checked { out.append("- [x] "); } else { out.append("- [ ] "); }
            out.append(txt);
        } else if b.kind == BLOCK_BULLET {
            out.append("- ");
            out.append(txt);
        } else if b.kind == BLOCK_ORDERED {
            format(out, b.level);
            out.append(". ");
            out.append(txt);
        } else {
            out.append(txt);
        }
    }
}

// Bidirectional task-list checkbox toggle directly on raw Markdown source (preserves surrounding formatting).
fn toggle_task_checkbox(src: const u8[:], target_idx: i64, out: u8[>..]&) -> bool {
    out.clear();
    var doc = MdDocument { .. };
    if !parse(src,doc) { return false; }
    for blk in doc.blocks {
        if blk.kind == BLOCK_TASK && blk.task_index == target_idx {
            let mark = blk.source_offset;
            out.append(src[..mark]);
            out.push(if blk.checked { ' ' } else { 'x' });
            out.append(src[mark+1..]);
            return true;
        }
    }
    out.append(src);
    return false;
}

// Cell spans refer to the original table bytes including indentation and CRLF.
// The delimiter line is syntax only. An empty padded cell has one insertion stop.
struct TableCell {
    row: i64 = -1,
    col: i64 = -1,
    columns: i64 = 0,
    first: i64 = 0,
    last: i64 = 0,
    next_line: i64 = 0,
    next_col: i64 = 0,
    line_end: i64 = -1,
}

fn table_pipe(data: const u8[:], from: i64, end: i64) -> i64 {
    var i = from;
    while i < end && data[i] != '|' {
        if data[i] == '\\' && i+1 < end { i++; }
        i++;
    }
    return i;
}

fn next_cell(data: const u8[:], cell: TableCell&) -> bool {
    if cell.next_col > cell.line_end || cell.col+1 >= cell.columns {
        var start = cell.next_line;
        if start >= data.len { return false; }
        var end = start;
        while end < data.len && data[end] != '\n' { end++; }
        cell.next_line = end+1;
        let eol = if end > start && data[end-1] == '\r' { end-1 } else { end };
        while start < end && (data[start] == ' ' || data[start] == '\t') { start++; }
        while end > start && (data[end-1] == ' ' || data[end-1] == '\t' || data[end-1] == '\r') { end--; }
        if start < end && data[start] == '|' { start++; }
        var outer_pipe = false;
        if start < end && data[end-1] == '|' {
            var p = end-1;
            while p > start && data[p-1] == '\\' { p--; }
            if (end-1-p)%2 == 0 { outer_pipe = true; end--; }
        }
        if !outer_pipe { end = eol; }
        cell.row++;
        cell.col = -1;
        cell.next_col = start;
        cell.line_end = end;
        if cell.row == 0 {
            var p = start;
            while p <= end {
                cell.columns++;
                p = table_pipe(data,p,end)+1;
            }
            while cell.next_line < data.len && data[cell.next_line] != '\n' { cell.next_line++; }
            cell.next_line++;
        }
    }
    cell.col++;
    let start = cell.next_col;
    let end = table_pipe(data,start,cell.line_end);
    cell.next_col = end+1;
    var first = start;
    var last = end;
    while first < end && (data[first] == ' ' || data[first] == '\t') { first++; }
    while last > first && (data[last-1] == ' ' || data[last-1] == '\t') { last--; }
    if first == end && end > start { first = start+1; last = first; }
    cell.first = first;
    cell.last = last;
    return true;
}

fn cell_at(doc: const MdDocument&, pos: i64) -> i64,i64 {
    for blk in doc.blocks {
        if blk.kind != BLOCK_TABLE || pos < blk.source_offset || pos > blk.source_offset+blk.text_len { continue; }
        var cell = TableCell { .. };
        while next_cell(doc.text_pool[blk.text_off..blk.text_off+blk.text_len],cell) {
            if pos < blk.source_offset+cell.first { break; }
            // A typed space leaves the caret beyond the trimmed text but
            // before the pipe. Keep escaping subsequent visual input.
            if pos < blk.source_offset+cell.next_col {
                return blk.source_offset+cell.first,max(pos,blk.source_offset+cell.last);
            }
        }
        break;
    }
    return -1,-1;
}

// Selection positions are UTF-16. A row insertion has a byte offset so
// desktop history only stores the new bytes, including the line ending.
struct CellMove {
    anchor: i64 = -1,
    head: i64 = -1,
    insert_at: i64 = -1,
}

// The parser can display ragged tables. Keyboard traversal must not skip
// cells or insert in a row whose source shape differs from its header.
fn cell_move(doc: const MdDocument&, src: const u8[:], anchor: i64, head: i64, backwards: bool,
             row: u8[>..]&) -> CellMove {
    row.clear();
    let none = CellMove { .. };
    let lo = grapheme::utf16_to_byte_offset(src,min(anchor,head));
    let hi = grapheme::utf16_to_byte_offset(src,max(anchor,head));
    if lo < 0 || hi < lo { return none; }
    for blk in doc.blocks {
        let base = blk.source_offset;
        let end = base+blk.text_len;
        if blk.kind != BLOCK_TABLE || lo < base || hi > end { continue; }
        let data = src[base..end];
        let newline = find(data,"\n");
        if newline < 1 { return none; }
        let delimiter = data[newline+1..];
        var widths = TableCell { .. };
        let br = find(delimiter,"\n");
        let width = if br < 0 { delimiter.len } else { br };
        let line = delimiter[..width];
        while next_cell(line,widths) {
            let part = line[widths.first..widths.last];
            var start = 0;
            var stop = part.len;
            if starts_with(part,":") { start++; }
            if ends_with(part,":") { stop--; }
            if stop <= start { return none; }
            for ch in part[start..stop] { if ch != '-' { return none; } }
        }
        var cell = TableCell { .. };
        var previous = TableCell { .. };
        var target = TableCell { .. };
        var active = false;
        while next_cell(data,cell) {
            if cell.columns != widths.columns || (cell.col+1 == cell.columns) != (cell.next_col > cell.line_end) {
                return none;
            }
            if active && !backwards && target.row < 0 { target = cell; }
            if lo >= base+cell.first && hi < base+cell.next_col {
                active = true;
                if backwards { target = previous; }
            }
            previous = cell;
        }
        if !active { return none; }
        if target.row >= 0 {
            let a = grapheme::utf16_len(src[..base+target.first]);
            return CellMove { anchor: a, head: a+grapheme::utf16_len(data[target.first..target.last]), .. };
        }
        if backwards { return none; }
        var indent = 0;
        while indent < newline && (data[indent] == ' ' || data[indent] == '\t') { indent++; }
        let eol = if data[newline-1] == '\r' { "\r\n" } else { "\n" };
        if src.len+eol.len+indent+1+3*cell.columns > 20971520 { return none; }
        format(row,eol,data[..indent],"|");
        let caret = grapheme::utf16_len(src[..end])+row.len+1;
        for _ in cell.columns { row.append("  |"); }
        return CellMove { anchor: caret, head: caret, insert_at: end };
    }
    return none;
}

// A pipe escape, an escaped backslash or a serialized line break represents
// one visual edit. Pointer placement and keyboard movement share these stops.
fn cell_offsets(data: const u8[:], offsets: i64[>..]&) {
    grapheme::offsets(data,offsets);
    var keep = 0;
    var through = 0;
    for i in offsets.len {
        let pos = offsets[i];
        if pos < through { continue; }
        offsets[keep] = pos;
        keep++;
        if pos+1 < data.len && data[pos] == '\\' && (data[pos+1] == '|' || data[pos+1] == '\\') {
            through = pos+2;
        } else if starts_with(data[pos..],"<br>") { through = pos+4; }
    }
    offsets.resize(keep,0);
}

// Protect table syntax only when the entire edit lies in a single visual cell.
fn cell_input(doc: const MdDocument&, src: const u8[:], a: i64, b: i64, text: const u8[:], out: u8[>..]&) -> bool {
    let first,last = cell_at(doc,grapheme::utf16_to_byte_offset(src,min(a,b)));
    if first < 0 { return false; }
    let end = grapheme::utf16_to_byte_offset(src,max(a,b));
    if end < first || end > last { return false; }
    out.clear();
    for i in text.len {
        let ch = text[i];
        if ch == '\r' && i+1 < text.len && text[i+1] == '\n' { continue; }
        if ch == '\n' || ch == '\r' { out.append("<br>"); continue; }
        if ch == '|' || ch == '\\' { out.push('\\'); }
        out.push(ch);
    }
    return true;
}

fn insert_table(before: const u8[:], after: const u8[:], visual: bool, out: u8[>..]&) -> i64,i64,bool {
    out.append(before);
    if before.len > 0 && !ends_with(before,"\n\n") {
        if !ends_with(before,"\n") { out.push('\n'); }
        out.push('\n');
    }
    let first = grapheme::utf16_len(out[..])+2;
    if visual { out.append("|  |  |  |"); }
    else { out.append("| Column 1 | Column 2 | Column 3 |"); }
    out.append("\n| --- | --- | --- |\n|  |  |  |\n|  |  |  |");
    if after.len > 0 && !starts_with(after,"\n\n") {
        if !starts_with(after,"\n") { out.push('\n'); }
        out.push('\n');
    }
    out.append(after);
    return first,if visual { first } else { first+8 },true;
}

// UTF-16 source-mode formatting commands (exact parity with aster-office source commands).
// Commands: "bold", "italic", "strike", "code", "link", "image", "h1".."h6",
//           "bullet", "ordered", "task", "quote", "code_block", "hr", "table".
fn apply_source_command(
    src: const u8[:],
    sel_start_u16: i64,
    sel_end_u16: i64,
    cmd: const u8[:],
    arg: const u8[:],
    out: u8[>..]&
) -> i64, i64, bool {
    out.clear();
    let total_u16 = grapheme::utf16_len(src);
    let s_u16 = clamp(min(sel_start_u16, sel_end_u16), 0, total_u16);
    let e_u16 = clamp(max(sel_start_u16, sel_end_u16), 0, total_u16);
    let sb = grapheme::utf16_to_byte_offset(src, s_u16);
    let eb = grapheme::utf16_to_byte_offset(src, e_u16);
    if sb < 0 || eb < 0 { return s_u16, e_u16, false; }

    let before = src[..sb];
    let selected = src[sb..eb];
    let after = src[eb..];

    if cmd == "bold" || cmd == "italic" || cmd == "strike" || cmd == "code" {
        let marker = if cmd == "bold" { "**" }
            else if cmd == "italic" { "*" }
            else if cmd == "strike" { "~~" }
            else { "`" };
        let mlen = grapheme::utf16_len(marker);
        out.append(before);
        out.append(marker);
        out.append(selected);
        out.append(marker);
        out.append(after);
        return s_u16 + mlen, e_u16 + mlen, true;
    }

    if cmd == "link" || cmd == "image" {
        let url = if arg.len > 0 { arg } else { "https://example.com" };
        if !validate_url(url) { return s_u16, e_u16, false; }
        let label = if selected.len > 0 { selected } else if cmd == "image" { "image" } else { "link" };
        out.append(before);
        if cmd == "image" { out.push('!'); }
        out.push('[');
        out.append(label);
        out.append("](");
        out.append(url);
        out.push(')');
        out.append(after);
        let prefix_u16 = if cmd == "image" { 2 } else { 1 };
        let lbl_u16 = grapheme::utf16_len(label);
        return s_u16 + prefix_u16, s_u16 + prefix_u16 + lbl_u16, true;
    }

    // Line-prefix block commands
    var prefix: u8[..16] = "";
    if cmd == "h1" { prefix.append("# "); }
    else if cmd == "h2" { prefix.append("## "); }
    else if cmd == "h3" { prefix.append("### "); }
    else if cmd == "h4" { prefix.append("#### "); }
    else if cmd == "h5" { prefix.append("##### "); }
    else if cmd == "h6" { prefix.append("###### "); }
    else if cmd == "bullet" { prefix.append("- "); }
    else if cmd == "ordered" { prefix.append("1. "); }
    else if cmd == "task" { prefix.append("- [ ] "); }
    else if cmd == "quote" { prefix.append("> "); }

    if prefix.len > 0 {
        // Find start of current line
        var ls = sb;
        while ls > 0 && src[ls - 1] != '\n' { ls--; }
        out.append(src[..ls]);
        out.append(prefix[..]);
        out.append(src[ls..]);
        let pu = grapheme::utf16_len(prefix[..]);
        return s_u16 + pu, e_u16 + pu, true;
    }

    if cmd == "code_block" {
        let lang = arg;
        out.append(before);
        if before.len > 0 && before[before.len - 1] != '\n' { out.push('\n'); }
        out.append("```");
        out.append(lang);
        out.push('\n');
        out.append(selected);
        out.append("\n```");
        out.append(after);
        let new_u16 = grapheme::utf16_len(out[..]) - grapheme::utf16_len(after);
        return new_u16, new_u16, true;
    }

    if cmd == "hr" {
        out.append(before);
        if before.len > 0 && before[before.len - 1] != '\n' { out.push('\n'); }
        out.append("---\n");
        out.append(after);
        let new_u16 = grapheme::utf16_len(out[..]) - grapheme::utf16_len(after);
        return new_u16, new_u16, true;
    }

    if cmd == "table" { return insert_table(before,after,false,out); }

    out.append(src);
    return s_u16, e_u16, false;
}

// Work on the block containing the selection. The source representation
// retains surrounding newlines. Visual blocks have a trailing empty paragraph.
fn block_command(src: const u8[:], sb: i64, eb: i64, cmd: const u8[:], visual: bool, out: u8[>..]&) -> i64, i64, bool {
    var first = sb;
    while first > 0 && src[first-1] != '\n' { first--; }
    var last = eb;
    while last < src.len && src[last] != '\n' { last++; }
    let body = src[first..last];
    let align = starts_with(cmd,"align-");
    if align && cmd != "align-left" && cmd != "align-center" && cmd != "align-right" && cmd != "align-justify" {
        return 0,0,false;
    }
    out.append(src[..first]);
    let start = grapheme::utf16_len(out[..]);
    var i = 0;
    while i <= body.len {
        var j = i;
        while j < body.len && body[j] != '\n' { j++; }
        let line = body[i..j];
        var a = 0;
        var b = line.len;
        if align {
            let open = "<p style=\"text-align: ";
            if starts_with(line,open) && ends_with(line,"</p>") {
                let stop = find(line,"\">");
                if stop > open.len && stop+2 <= b-4 {
                    let previous = line[open.len..stop];
                    if previous == "left" || previous == "center" || previous == "right" || previous == "justify" {
                        a = stop+2;
                        b -= 4;
                    }
                }
            }
            if cmd != "align-left" { out.append(open); out.append(cmd[6..]); out.append("\">"); }
        } else {
            var n = 0;
            while n < b && line[n] == '#' && n < 6 { n++; }
            if n != 0 && n < b && line[n] == ' ' { a = n+1; }
            if cmd != "paragraph" {
                for _ in (cmd[1] as i64 - 48) { out.push('#'); }
                out.push(' ');
            }
        }
        out.append(line[a..b]);
        if align && cmd != "align-left" { out.append("</p>"); }
        if j == body.len { break; }
        out.push('\n');
        i = j+1;
    }
    let end = grapheme::utf16_len(out[..]);
    if visual && !align && last == src.len { out.append("\n\n"); }
    out.append(src[last..]);
    return start,end,true;
}

fn apply_editor_command(src: const u8[:], start: i64, end: i64, mode: i64, cmd: const u8[:],
                        arg: const u8[:], label: const u8[:], out: u8[>..]&) -> i64, i64, bool {
    out.clear();
    let lo = min(start,end);
    let hi = max(start,end);
    let sb = grapheme::utf16_to_byte_offset(src,lo);
    let eb = grapheme::utf16_to_byte_offset(src,hi);
    if sb < 0 || eb < 0 || mode < MODE_VISUAL || mode > MODE_SPLIT { return start,end,false; }
    let visual = mode == MODE_VISUAL;
    if visual && cmd == "table" { return insert_table(src[..sb],src[eb..],true,out); }
    if cmd == "paragraph" || starts_with(cmd,"align-") ||
       (cmd.len == 2 && cmd[0] == 'h' && cmd[1] >= '1' && cmd[1] <= '6') {
        return block_command(src,sb,eb,cmd,visual,out);
    }
    if cmd == "replace" {
        out.append(src[..sb]);
        out.append(arg);
        out.append(src[eb..]);
        let next = lo + grapheme::utf16_len(arg);
        return next,next,true;
    }
    if cmd == "link" || cmd == "image" || cmd == "link-edit" || cmd == "link-remove" {
        let selection = src[sb..eb];
        let change = cmd == "link-edit" || cmd == "link-remove";
        let cut = find(selection,"](");
        if change && (!starts_with(selection,"[") || cut < 1 || !ends_with(selection,")") ||
                      contains(selection,'\n') || find(selection[cut+2..],"](") >= 0) { return start,end,false; }
        let old = if change { selection[1..cut] } else { selection };
        let remove = cmd == "link-remove";
        let text = if !remove && label.len > 0 { label } else { old };
        if !remove && (!validate_url(arg) || contains(arg,'\n') || contains(arg,'\r') ||
                       contains(arg,')') || contains(text,']') || contains(text,'\n')) { return start,end,false; }
        out.append(src[..sb]);
        if !remove { if cmd == "image" { out.push('!'); } out.push('['); }
        let left = grapheme::utf16_len(out[..]);
        out.append(text);
        let right = left + grapheme::utf16_len(text);
        if !remove { out.append("]("); out.append(arg); out.push(')'); }
        out.append(src[eb..]);
        return left,right,true;
    }
    let a,b,ok = apply_source_command(src,lo,hi,cmd,arg,out);
    if ok && visual && eb == src.len &&
       (cmd == "quote" || cmd == "bullet" || cmd == "ordered" || cmd == "task" || cmd == "code_block") {
        out.append("\n\n");
    }
    return a,b,ok;
}

// Compute split-pane widths respecting min_source=240, min_preview=280, splitter=8.
// Returns (src_w, preview_w, is_split_active).
fn compute_split_panes(total_w: i64, ratio_pct: i64) -> i64, i64, bool {
    let clamped_pct = clamp(ratio_pct, 30, 70);
    if total_w <= 640 || total_w < SPLIT_MIN_SOURCE + SPLIT_MIN_PREVIEW + SPLIT_SPLITTER_W {
        return total_w, total_w, false;
    }
    let avail = total_w - SPLIT_SPLITTER_W;
    let max_src = avail - SPLIT_MIN_PREVIEW;
    var src_w = (avail * clamped_pct) / 100;
    if src_w < SPLIT_MIN_SOURCE { src_w = SPLIT_MIN_SOURCE; }
    if src_w > max_src { src_w = max_src; }
    let preview_w = avail - src_w;
    return src_w, preview_w, true;
}

// Proportional scroll synchronization between source textarea and preview pane.
fn sync_scroll_position(from_pos: i64, from_max: i64, to_max: i64) -> i64 {
    if from_max <= 0 || to_max <= 0 { return 0; }
    let clamped = clamp(from_pos, 0, from_max);
    return (clamped * to_max) / from_max;
}

// Independent Undo/Redo history + Split-Pane + IME composition session state.
const MAX_HISTORY: i64 = 64;

struct HistorySlot {
    off: i64 = 0,
    len: i64 = 0,
}

root struct MarkdownSession {
    mode: i64 = MODE_SPLIT,
    split_ratio_pct: i64 = 50,
    compact_show_preview: bool = false,
    zoom_pct: i64 = 100,
    dirty: bool = false,
    ime_composing: bool = false,
    ime_preedit: u8[..256] = "",
    content: u8[>..] = [],
    saved_content: u8[>..] = [],
    saving: bool = false,
    // Undo/Redo arena + bounded descriptor stacks
    hist_pool: u8[>..] = [],
    undo_stack: HistorySlot[..64] = [],
    redo_stack: HistorySlot[..64] = [],
}

fn session_init(s: MarkdownSession&, initial: const u8[:]) {
    s.mode = MODE_SPLIT;
    s.split_ratio_pct = 50;
    s.compact_show_preview = false;
    s.zoom_pct = 100;
    s.dirty = false;
    s.ime_composing = false;
    s.ime_preedit.clear();
    s.content.clear();
    s.content.append(initial);
    s.saved_content.clear();
    s.saved_content.append(initial);
    s.saving = false;
    s.hist_pool.clear();
    s.undo_stack.clear();
    s.redo_stack.clear();
}

fn session_save_ready(mode: i64, composing: bool, saving: bool) -> bool
    ensures mode_valid: !result || (mode >= 0 && mode <= 2)
    ensures no_preedit: !result || !composing
    ensures no_reentry: !result || !saving
    ensures available: mode < 0 || mode > 2 || composing || saving || result
{
    return mode >= MODE_VISUAL && mode <= MODE_SPLIT && !composing && !saving;
}

// The host acknowledges durable storage synchronously. The callback may edit
// the live session, so its borrowed bytes must come from a separate snapshot.
fn session_save<F>(s: MarkdownSession&) -> bool {
    if !session_save_ready(s.mode,s.ime_composing,s.saving) { return false; }
    let valid,_ = validate_markdown_bytes(s.content[..]);
    if !valid { return false; }
    var snapshot: u8[>..] = [];
    snapshot.append(s.content[..]);
    s.saving = true;
    defer s.saving = false;
    let payload: const u8[:] = snapshot[..];
    let accepted = F(payload);
    // A host may have opened a different document while persisting the old one.
    if !accepted || !s.saving { return false; }
    s.saved_content.clear();
    s.saved_content.append(snapshot[..]);
    s.dirty = s.content[..] != s.saved_content[..];
    return true;
}

fn history_retained(count: i64) -> i64
    requires bounded: count >= 0 && count <= 64
    ensures room: result >= 0 && result+1 <= 64
    ensures keep_all: count == 64 || result == count
    ensures evict_oldest: count != 64 || result == 63
{
    if count == MAX_HISTORY { return MAX_HISTORY-1; }
    return count;
}

// Undo and redo share the byte arena. Repack both sides only when abandoned
// snapshots occupy at least half the pool, avoiding a full copy on each edit.
fn session_compact_history(s: MarkdownSession&) {
    if s.hist_pool.len < 65536 { return; }
    var live = 0;
    for slot in s.undo_stack { live += slot.len; }
    for slot in s.redo_stack { live += slot.len; }
    if live > s.hist_pool.len/2 { return; }
    var pool: u8[>..] = [];
    for i in s.undo_stack.len {
        let slot = s.undo_stack[i];
        s.undo_stack[i].off = pool.len;
        pool.append(s.hist_pool[slot.off..slot.off+slot.len]);
    }
    for i in s.redo_stack.len {
        let slot = s.redo_stack[i];
        s.redo_stack[i].off = pool.len;
        pool.append(s.hist_pool[slot.off..slot.off+slot.len]);
    }
    s.hist_pool.clear();
    s.hist_pool.append(pool[..]);
}

fn session_push_snapshot(s: MarkdownSession&, data: const u8[:], is_redo: bool) {
    let count = if is_redo { s.redo_stack.len } else { s.undo_stack.len };
    let keep = history_retained(count);
    if keep != count {
        if is_redo {
            for i in keep { s.redo_stack[i] = s.redo_stack[i+1]; }
            s.redo_stack.pop();
        } else {
            for i in keep { s.undo_stack[i] = s.undo_stack[i+1]; }
            s.undo_stack.pop();
        }
    }
    session_compact_history(s);
    let slot = HistorySlot { off: s.hist_pool.len, len: data.len };
    s.hist_pool.append(data);
    if is_redo { s.redo_stack.push(slot); }
    else { s.undo_stack.push(slot); }
}

fn session_set_content(s: MarkdownSession&, next: const u8[:]) {
    if next == s.content[..] { return; }
    s.redo_stack.clear();
    session_push_snapshot(s, s.content[..], false);
    s.content.clear();
    s.content.append(next);
    s.dirty = s.content[..] != s.saved_content[..];
}

fn session_undo(s: MarkdownSession&) -> bool {
    if s.ime_composing || s.undo_stack.len <= 0 { return false; }
    session_push_snapshot(s, s.content[..], true);
    let slot = s.undo_stack[s.undo_stack.len - 1];
    s.undo_stack.pop();
    s.content.clear();
    s.content.append(s.hist_pool[slot.off..slot.off + slot.len]);
    s.dirty = s.content[..] != s.saved_content[..];
    return true;
}

fn session_redo(s: MarkdownSession&) -> bool {
    if s.ime_composing || s.redo_stack.len <= 0 { return false; }
    session_push_snapshot(s, s.content[..], false);
    let slot = s.redo_stack[s.redo_stack.len - 1];
    s.redo_stack.pop();
    s.content.clear();
    s.content.append(s.hist_pool[slot.off..slot.off + slot.len]);
    s.dirty = s.content[..] != s.saved_content[..];
    return true;
}

fn session_set_split_ratio(s: MarkdownSession&, ratio_pct: i64) {
    s.split_ratio_pct = clamp(ratio_pct, 30, 70);
}

fn session_reset_split_ratio(s: MarkdownSession&) {
    s.split_ratio_pct = 50;
}

fn session_ime_start(s: MarkdownSession&, preedit: const u8[:]) {
    s.ime_composing = true;
    s.ime_preedit.clear();
    let n = min(preedit.len, 256);
    s.ime_preedit.append(preedit[..n]);
}

fn session_ime_commit(s: MarkdownSession&, committed: const u8[:]) {
    s.ime_composing = false;
    s.ime_preedit.clear();
    var next: u8[>..] = [];
    next.append(s.content[..]);
    next.append(committed);
    session_set_content(s, next[..]);
}

fn session_ime_cancel(s: MarkdownSession&) {
    s.ime_composing = false;
    s.ime_preedit.clear();
}
