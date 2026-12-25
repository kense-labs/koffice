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
            var tbl: u8[>..] = [];
            tbl.append(line);
            li++;
            while li < lstarts.len {
                let rl = src[lstarts[li]..lends[li]];
                if trim(rl).len == 0 || find(rl, "|") < 0 { break; }
                tbl.push('\n');
                tbl.append(rl);
                li++;
            }
            let toff, tlen = push_pool(doc, tbl[..]);
            doc.blocks.push(MdBlock {
                kind: BLOCK_TABLE, line_start: start_li, line_end: li - 1,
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
                line_start: li, line_end: li, text_off: toff, text_len: tlen, ..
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
    var idx = 0;
    var pos = 0;
    var toggled = false;
    while pos <= src.len {
        var e = pos;
        while e < src.len && src[e] != '\n' { e++; }
        let line = src[pos..e];
        // Skip leading whitespace
        var ws = 0;
        while ws < line.len && (line[ws] == ' ' || line[ws] == '\t') { ws++; }
        let rest = line[ws..];
        if rest.len >= 5 && (rest[0] == '-' || rest[0] == '*' || rest[0] == '+') &&
           rest[1] == ' ' && rest[2] == '[' &&
           (rest[3] == ' ' || rest[3] == 'x' || rest[3] == 'X') && rest[4] == ']' {
            if idx == target_idx {
                out.append(line[..ws + 3]);
                if rest[3] == ' ' { out.push('x'); } else { out.push(' '); }
                out.append(line[ws + 4..]);
                toggled = true;
            } else {
                out.append(line);
            }
            idx++;
        } else {
            out.append(line);
        }
        if e < src.len { out.push('\n'); pos = e + 1; }
        else { break; }
    }
    return toggled;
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

    if cmd == "table" {
        out.append(before);
        if before.len > 0 && before[before.len - 1] != '\n' { out.push('\n'); }
        out.append("| 列 1 | 列 2 |\n| --- | --- |\n|  |  |\n");
        out.append(after);
        let new_u16 = grapheme::utf16_len(out[..]) - grapheme::utf16_len(after);
        return new_u16, new_u16, true;
    }

    out.append(src);
    return s_u16, e_u16, false;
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
    s.hist_pool.clear();
    s.undo_stack.clear();
    s.redo_stack.clear();
}

fn session_push_snapshot(s: MarkdownSession&, data: const u8[:], is_redo: bool) {
    let off = s.hist_pool.len;
    s.hist_pool.append(data);
    let slot = HistorySlot { off: off, len: data.len };
    if is_redo {
        if s.redo_stack.len < MAX_HISTORY { s.redo_stack.push(slot); }
    } else {
        if s.undo_stack.len < MAX_HISTORY { s.undo_stack.push(slot); }
    }
}

fn session_set_content(s: MarkdownSession&, next: const u8[:]) {
    if next == s.content[..] { return; }
    session_push_snapshot(s, s.content[..], false);
    s.redo_stack.clear();
    s.content.clear();
    s.content.append(next);
    s.dirty = true;
}

fn session_undo(s: MarkdownSession&) -> bool {
    if s.ime_composing || s.undo_stack.len <= 0 { return false; }
    session_push_snapshot(s, s.content[..], true);
    let slot = s.undo_stack[s.undo_stack.len - 1];
    s.undo_stack.pop();
    s.content.clear();
    s.content.append(s.hist_pool[slot.off..slot.off + slot.len]);
    s.dirty = true;
    return true;
}

fn session_redo(s: MarkdownSession&) -> bool {
    if s.ime_composing || s.redo_stack.len <= 0 { return false; }
    session_push_snapshot(s, s.content[..], false);
    let slot = s.redo_stack[s.redo_stack.len - 1];
    s.redo_stack.pop();
    s.content.clear();
    s.content.append(s.hist_pool[slot.off..slot.off + slot.len]);
    s.dirty = true;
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
