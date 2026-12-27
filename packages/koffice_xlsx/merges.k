// Exact worksheet merges never discard the content of covered cells.
namespace xlsx_ops;
import std;
import encoding.xml;
import koffice_xml;
import koffice_opc;
import koffice_docx;
import .cell_formats;
import .delimited;
import .sheet_io;
import .ops;

const MERGE_INVALID: const u8[:] = "use.office.spreadsheet_merge_invalid";
const MERGE_UNKNOWN: const u8[:] = "use.office.spreadsheet_merge_unknown_content";

fn check_table_overlap(book: const opc::Book&, part: const u8[:], area: ooxml::CellRect) -> const u8[:] {
    let src = opc::read(book,part);
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"tableParts",2,spans) || spans.len > 1 { return MERGE_INVALID; }
    if spans.len == 0 { return ""; }
    let tables = src[spans[0].start..spans[0].end];
    if !xml_dom::find_spans_at_depth(tables,"tablePart",2,spans) { return MERGE_INVALID; }
    var slash = part.len-1;
    while slash > 0 && part[slash] != '/' { slash--; }
    if slash == 0 { return MERGE_INVALID; }
    let rels = opc::read(book,str(part[..slash+1],"_rels/",part[slash+1..],".rels")[..]);
    var links: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(rels,"Relationship",2,links) { return MERGE_INVALID; }
    for sp in spans {
        let id = xlsx_io::attr(tables[sp.start..sp.end],"r:id");
        if id.len == 0 { return MERGE_INVALID; }
        var found = false;
        for link in links {
            let rel = rels[link.start..link.end];
            if xlsx_io::attr(rel,"Id")[..] != id[..] { continue; }
            if found || !ends_with(xlsx_io::attr(rel,"Type")[..],"/table") ||
               xlsx_io::attr(rel,"TargetMode")[..] == "External" { return MERGE_INVALID; }
            let target = xlsx_io::attr(rel,"Target");
            var name: u8[>..] = [];
            if starts_with(target[..],"/xl/tables/") { name.append(target[1..]); }
            else if starts_with(target[..],"../tables/") && starts_with(part,"xl/worksheets/") {
                format(name,"xl/",target[3..]);
            } else { return MERGE_UNKNOWN; }
            let table = opc::read(book,name[..]);
            var rect = ooxml::CellRect { .. };
            if table.len == 0 { return MERGE_INVALID; }
            var roots: xml_dom::Span[>..] = [];
            if !xml_dom::find_spans_at_depth(table,"table",1,roots) || roots.len != 1 ||
               !ooxml::parse_rect(xlsx_io::attr(table[roots[0].start..roots[0].end],"ref")[..],rect) { return MERGE_INVALID; }
            if ooxml::overlaps(area,rect) { return "use.office.spreadsheet_merge_table_overlap"; }
            found = true;
        }
        if !found { return MERGE_INVALID; }
    }
    return "";
}

fn worksheet_position(src: const u8[:], root: xml_dom::Span, before_validations: bool, before_merges: bool = false) -> i64 {
    let later = " hyperlinks printOptions pageMargins pageSetup headerFooter rowBreaks colBreaks customProperties cellWatches ignoredErrors smartTags drawing legacyDrawing legacyDrawingHF picture oleObjects controls webPublishItems tableParts extLst ";
    var parser = xml::parser_new(src);
    var depth = 0;
    loop {
        let before = parser.pos;
        let t = xml::next_token(parser);
        if t.kind == xml::TOK_EOF || t.kind == xml::TOK_ERR { break; }
        if t.kind == xml::TOK_END_ELEM { depth--; }
        if t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE { continue; }
        if depth == 1 {
            let name = xml_dom::local_name(src[t.name_start..t.name_start+t.name_len]);
            if (before_merges && (name == "sortState" || name == "dataConsolidate" || name == "customSheetViews" || name == "mergeCells")) ||
               (before_validations && (name == "phoneticPr" || name == "conditionalFormatting" || name == "dataValidations")) ||
               find(later,str(" ",name," ")[..]) >= 0 { return xml_dom::find_tag_open(src,before,t.name_start); }
        }
        if t.kind == xml::TOK_START_ELEM { depth++; }
    }
    return root.inner_end;
}

struct MergeEdge {
    row: i64,
    index: i64,
    enter: bool,
}

// Sweep inclusive rectangles by row. Release ending ranges before new ones
// start on the next row. All 16384 columns fit in 256 words.
fn disjoint_merges(ranges: const ooxml::CellRect[:]) -> bool {
    if ranges.len < 2 { return true; }
    var events: MergeEdge[>..] = [];
    for area,i in ranges {
        events.push(MergeEdge { row: area.top, index: i, enter: true });
        events.push(MergeEdge { row: area.bottom+1, index: i, enter: false });
    }
    sort(events[..]) { a,b => a.row < b.row || (a.row == b.row && !a.enter && b.enter) }
    var active: u64[256] = [0; 256];
    for event in events {
        let area = ranges[event.index];
        let first = area.left/64;
        let last = area.right/64;
        var i = first;
        while i <= last {
            var mask = ~(0 as u64);
            if i == first { mask = mask << ((area.left % 64) as u64); }
            if i == last { mask &= ~(0 as u64) >> ((63-area.right%64) as u64); }
            if event.enter && (active[i] & mask) != 0 { return false; }
            active[i] ^= mask;
            i++;
        }
    }
    return true;
}

fn edit_merge(book: const opc::Book&, part: const u8[:], area: ooxml::CellRect, merge: bool,
              out: u8[>..]&, conflicts: ooxml::CellRect[>..]&) -> const u8[:] {
    let src = opc::read(book,part);
    var ranges: ooxml::CellRect[>..] = [];
    if !ooxml::read_merges(src,ranges) || !disjoint_merges(ranges[..]) { return MERGE_INVALID; }
    var index = -1;
    for rect,i in ranges {
        if ooxml::same_rect(area,rect) { index = i; }
        else if ooxml::overlaps(area,rect) { conflicts.push(rect); }
    }
    if conflicts.len > 0 {
        return if merge { "use.office.spreadsheet_merge_overlap" } else { "use.office.spreadsheet_merge_not_exact" };
    }
    if merge == (index >= 0) { return ""; }
    if merge {
        let issue = check_table_overlap(book,part,area);
        if issue.len > 0 { return issue; }
    }
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"worksheet",1,spans) || spans.len != 1 { return MERGE_INVALID; }
    let root = spans[0];
    let p = xlsx_io::prefix(src[root.start..root.end]);
    let entry = str("<",p,"mergeCell ref=\"",ooxml::rect_ref(area)[..],"\"/>");
    if !xml_dom::find_spans_at_depth(src,"mergeCells",2,spans) { return MERGE_INVALID; }
    if spans.len == 0 {
        let group = str("<",p,"mergeCells count=\"1\">",entry[..],"</",p,"mergeCells>");
        xlsx_io::insert_child(src,root,worksheet_position(src,root,true),group[..],out);
        return "";
    }
    let g = spans[0];
    if xlsx_io::prefix(src[g.start..g.end]) != p { return MERGE_UNKNOWN; }
    if !xml_dom::find_spans_at_depth(src[g.start..g.end],"mergeCell",2,spans) || spans.len != ranges.len { return MERGE_INVALID; }
    if !merge && ranges.len == 1 {
        var extra: u8[>..] = [];
        copy_import_attrs(src[g.start..g.end]," count ",extra);
        if extra.len > 0 || trim(src[g.inner_start..g.start+spans[0].start]).len > 0 ||
           trim(src[g.start+spans[0].end..g.inner_end]).len > 0 { return MERGE_UNKNOWN; }
        xml_dom::replace_span(src,g,"",out);
        return "";
    }
    out.append(src[..g.start]);
    if !style_attr(src[g.start..g.inner_start],"count",ranges.len+(if merge { 1 } else { -1 }),out) { return MERGE_INVALID; }
    if merge {
        if g.inner_start == g.end {
            out.resize(out.len-2,0);
            format(out,">",entry[..],"</",p,"mergeCells>");
            out.append(src[g.end..]);
        } else {
            out.append(src[g.inner_start..g.inner_end]);
            out.append(entry[..]);
            out.append(src[g.inner_end..]);
        }
    } else {
        out.append(src[g.inner_start..g.start+spans[index].start]);
        out.append(src[g.start+spans[index].end..]);
    }
    return "";
}

fn add_merge_cells(book: opc::Book&, sheet_sel: const u8[:], ref_range: const u8[:]) -> bool {
    var rect = ooxml::CellRect { .. };
    var part: u8[>..] = [];
    if !ooxml::parse_rect(ref_range,rect) || find_sheet_part(book,sheet_sel,part) < 0 { return false; }
    var out: u8[>..] = [];
    var conflicts: ooxml::CellRect[>..] = [];
    if edit_merge(book,part[..],rect,true,out,conflicts).len > 0 { return false; }
    return out.len == 0 || (xml_dom::validate(out[..]) && opc::set_part(book,part[..],out[..]));
}

fn apply_auto_filter(book: opc::Book&, sheet_sel: const u8[:], ref_range: const u8[:]) -> const u8[:] {
    var filter = ooxml::AutoFilter { .. };
    filter.refs.append(ref_range);
    return write_filter(book,sheet_sel,"add",filter);
}

fn add_auto_filter(book: opc::Book&, sheet_sel: const u8[:], ref_range: const u8[:]) -> bool {
    return apply_auto_filter(book,sheet_sel,ref_range).len == 0;
}
