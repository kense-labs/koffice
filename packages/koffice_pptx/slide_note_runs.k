// Preserve the PresentationML shape and DrawingML run structure when editing notes.
namespace slide_notes;
import std;
import encoding.xml;
import koffice_docx;
import koffice_xml;

// Find the safe editing boundary in the original document, where inherited
// namespace declarations are still available. Property trees are opaque.
fn note_layout(src: const u8[:], shape: xml_dom::Span, start: i64, end: i64, plain: bool&) -> bool {
    var parser = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    var props = 0;
    var soft_break = false;
    var paragraphs_started = false;
    var in_run = false;
    var has_text = false;
    while parser.pos < end {
        let token = xml::next_token(parser);
        let depth = nest.names.len;
        if !xml_dom::step_nest(nest,src,token) || token.kind == xml::TOK_EOF { return false; }
        if parser.pos <= shape.start { continue; }
        let data = src[token.data_start..token.data_start + token.data_len];
        if token.kind == xml::TOK_END_ELEM {
            if props == depth { props = 0; }
            if depth == 7 && in_run {
                if !has_text { return false; }
                in_run = false;
            }
            continue;
        }
        if token.kind == xml::TOK_TEXT {
            if parser.pos > start && props == 0 && depth != 8 && trim(data).len > 0 { return false; }
            continue;
        }
        if token.kind != xml::TOK_START_ELEM && token.kind != xml::TOK_SELF_CLOSE {
            if parser.pos > start && props == 0 { return false; }
            continue;
        }
        let local = xml_dom::local_name(src[token.name_start..token.name_start+token.name_len]);
        if parser.pos <= start {
            if depth == 3 || (depth == 6 && local == "ph") {
                if ooxml::filter_namespace(src,token,nest.names[..depth],"")[..] != markup::PPT_NS { return false; }
            }
            continue;
        }
        if props > 0 {
            if local == "t" || local == "br" || local == "tab" || local == "cr" { return false; }
            continue;
        }
        let ns = ooxml::filter_namespace(src,token,nest.names[..depth],"");
        let closed = token.kind == xml::TOK_SELF_CLOSE;
        if depth == 4 {
            if ns[..] != markup::PPT_NS || local != "txBody" || closed { return false; }
            continue;
        }
        if ns[..] != markup::DRAW_NS { return false; }
        if (depth == 5 && !paragraphs_started && (local == "bodyPr" || local == "lstStyle")) ||
            (depth == 6 && (local == "pPr" || local == "endParaRPr")) ||
            (depth == 7 && in_run && local == "rPr" && !has_text) {
            if !closed { props = depth + 1; }
            if depth != 5 { plain = false; }
            continue;
        }
        if !ooxml::filter_attrs(data,"") { plain = false; }
        if depth == 5 && local == "p" { paragraphs_started = true; continue; }
        if depth == 6 && local == "br" && closed { soft_break = true; continue; }
        if depth == 6 && local == "r" && !closed {
            in_run = true;
            has_text = false;
            continue;
        }
        if depth == 7 && in_run && !has_text && local == "t" {
            has_text = true;
            continue;
        }
        return false;
    }
    return plain || !soft_break;
}

fn rewrite_note_line(src: const u8[:], line: const u8[:], out: u8[>..]&) -> bool {
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"t",3,spans) { return false; }
    var old: u8[>..] = [];
    var offsets: i64[>..] = [];
    for sp in spans {
        offsets.push(old.len);
        let raw = src[sp.inner_start..sp.inner_end];
        if contains(raw,'<') || !xml::unescape(raw,old) { return false; }
    }
    offsets.push(old.len);
    if line == old[..] { out.append(src); return true; }
    if spans.len == 0 {
        var ends: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(src,"endParaRPr",2,ends) || ends.len > 1 { return false; }
        let at = if ends.len == 1 { ends[0].start } else { rfind(src,"</") };
        if at < 0 { return false; }
        format(out,src[..at],"<a:r xmlns:a=\"",markup::DRAW_NS,"\"><a:t>");
        xml::escape_text(line,out);
        format(out,"</a:t></a:r>",src[at..]);
        return true;
    }
    // Isolate the changed UTF-8 range before allocating replacement characters
    // to runs. At a formatting boundary an insertion extends the left run.
    var first = 0;
    while first < min(old.len,line.len) && old[first] == line[first] { first++; }
    while first > 0 && first < old.len && (old[first] & 192) == 128 { first--; }
    var last = old.len;
    var stop = line.len;
    while last > first && stop > first && old[last-1] == line[stop-1] { last--; stop--; }
    while last < old.len && (old[last] & 192) == 128 { last++; stop++; }
    let insert = line[first..stop];
    var used = 0;
    var copied = 0;
    for sp,i in spans {
        let start = offsets[i];
        let end = offsets[i+1];
        if first == last {
            if end < first || (start == end && old.len != 0) { continue; }
        } else if end <= first || start >= last || start == end { continue; }
        if sp.inner_start == sp.end { return false; }
        let lo = max(start,first);
        let hi = min(end,last);
        let until = if hi == last { insert.len } else { docx_search::portion(old[lo..hi],insert,used) };
        out.append(src[copied..sp.inner_start]);
        xml::escape_text(old[start..lo],out);
        xml::escape_text(insert[used..until],out);
        xml::escape_text(old[hi..end],out);
        copied = sp.inner_end;
        used = until;
        if hi == last { break; }
    }
    out.append(src[copied..]);
    return used == insert.len;
}
