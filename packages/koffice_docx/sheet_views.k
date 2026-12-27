// Worksheet previews and edits address the same workbookViewId=0 pane.
// Other workbook windows can carry their own selections and split settings.
namespace ooxml;
import std;
import encoding.xml;
import koffice_xml;
import koffice_policy;

const FREEZE_INVALID: const u8[:] = "use.office.spreadsheet_freeze_invalid";
const FREEZE_UNKNOWN: const u8[:] = "use.office.spreadsheet_freeze_unknown_content";

struct SheetView {
    root: xml_dom::Span = xml_dom::Span { .. },
    views: xml_dom::Span = xml_dom::Span { .. },
    active: xml_dom::Span = xml_dom::Span { .. },
    pane: xml_dom::Span = xml_dom::Span { .. },
}

fn sheet_view(src: const u8[:], result: SheetView&) -> const u8[:] {
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"worksheet",1,spans) || spans.len != 1 { return FREEZE_INVALID; }
    result.root = spans[0];
    let prefix = xml_dom::tag_prefix(src[result.root.start..result.root.end]);
    if !xml_dom::find_spans_at_depth(src,"sheetViews",2,spans) || spans.len > 1 { return FREEZE_INVALID; }
    if spans.len == 0 { return ""; }
    result.views = spans[0];
    if xml_dom::tag_prefix(src[result.views.start..result.views.end]) != prefix { return FREEZE_UNKNOWN; }
    if !xml_dom::find_spans_at_depth(src,"sheetView",3,spans) { return FREEZE_INVALID; }
    for span in spans {
        if span.start < result.views.inner_start || span.end > result.views.inner_end { continue; }
        let view = src[span.start..span.end];
        var parser = xml::parser_new(view);
        let tok = xml::next_token(parser);
        let attrs = view[tok.data_start..tok.data_start+tok.data_len];
        if xml_dom::get_attr(attrs,"workbookViewId")[..] != "0" { continue; }
        if xml_dom::tag_prefix(view) != prefix { return FREEZE_UNKNOWN; }
        if result.active.end > 0 { return FREEZE_INVALID; }
        result.active = span;
    }
    if result.active.end == 0 { return ""; }
    if !xml_dom::find_spans_at_depth(src,"pane",4,spans) { return FREEZE_INVALID; }
    for span in spans {
        if span.start < result.active.inner_start || span.end > result.active.inner_end { continue; }
        if result.pane.end > 0 { return FREEZE_INVALID; }
        let pane = src[span.start..span.end];
        if span.inner_end > span.inner_start || xml_dom::tag_prefix(pane) != prefix { return FREEZE_UNKNOWN; }
        var parser = xml::parser_new(pane);
        let tok = xml::next_token(parser);
        var key: u8[>..] = [];
        var value: u8[>..] = [];
        var pos = 0;
        while xml::next_attr(pane[tok.data_start..tok.data_start+tok.data_len],pos,key,value) {
            if find(" xSplit ySplit topLeftCell activePane state ",str(" ",key[..]," ")[..]) < 0 { return FREEZE_UNKNOWN; }
        }
        result.pane = span;
    }
    return "";
}

root struct FrozenPane {
    rows: i64 = 0,
    cols: i64 = 0,
    top: u8[>..] = [],
    active: u8[>..] = [],
}

fn frozen_values(src: const u8[:], view: const SheetView&, pane: FrozenPane&) -> bool {
    let item = src[view.pane.start..view.pane.end];
    var parser = xml::parser_new(item);
    let token = xml::next_token(parser);
    let attrs = item[token.data_start..token.data_start+token.data_len];
    let state = xml_dom::get_attr(attrs,"state");
    let top = xml_dom::get_attr(attrs,"topLeftCell");
    let active = xml_dom::get_attr(attrs,"activePane");
    let rows,ok = parse_int(xml_dom::get_attr(attrs,"ySplit","0")[..]);
    let cols,valid = parse_int(xml_dom::get_attr(attrs,"xSplit","0")[..]);
    if state[..] != "frozen" || top.len == 0 || active.len == 0 || !ok || !valid ||
       !policy::spreadsheet_coord_ok(rows,cols) || rows+cols == 0 { return false; }
    pane.rows = rows;
    pane.cols = cols;
    pane.top.append(top[..]);
    pane.active.append(active[..]);
    return true;
}
