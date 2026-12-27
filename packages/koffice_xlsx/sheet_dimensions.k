// Import view geometry without rewriting any worksheet metadata.
namespace xlsx_io;
import std;
import math;
import encoding.xml;
import koffice_xml;
import koffice_docx;
import koffice_formula;
import .workbook;

fn width_px(width: f64, digit: f64) -> f64 {
    return floor((width + floor(128.0/digit+0.5)/256.0)*digit);
}

fn width_error(width: f64, digit: f64) -> f64 {
    let chars = floor((width_px(width,digit)-5.0)/digit*100.0+0.5)/100.0;
    let roundtrip = floor((chars*digit+5.0)/digit*256.0+0.5)/256.0;
    return abs(width-roundtrip);
}

// SheetJS estimates the maximum digit width using the first column's
// 1/256-character width. Integer widths normally keep the six-pixel default.
fn digit_width(width: f64) -> f64 {
    var best = 6.0;
    var error = width_error(width,best);
    if error <= 0.005 { return best; }
    for i in 1..15 {
        let candidate = i as f64;
        let diff = width_error(width,candidate);
        if diff <= error { error = diff; best = candidate; }
    }
    return best;
}

fn dimension_run(runs: xlsx::SheetDimension[>..]&, sheet: i64, first: i64, after: i64, pitch: i64) {
    if runs.len > 0 {
        let last = runs[runs.len-1];
        if last.sheet == sheet && last.after == first && last.pitch == pitch {
            runs[runs.len-1].after = after;
            return;
        }
    }
    runs.push(xlsx::SheetDimension { sheet:sheet,first:first,after:after,pitch:pitch });
}

// Resolve shared XFs once. Unsupported layout metadata must not prevent
// opening a worksheet that was previously readable.
fn read_alignments(styles: const u8[:], out: xlsx::GridAlignment[>..]&) {
    out.clear();
    if find(styles,"alignment") < 0 { return; }
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(styles,"cellXfs",2,spans) || spans.len != 1 { return; }
    let list = styles[spans[0].start..spans[0].end];
    if !xml_dom::find_spans_at_depth(list,"xf",2,spans) || spans.len > 65535 { return; }
    var children: xml_dom::Span[>..] = [];
    for span in spans {
        let xf = list[span.start..span.end];
        var item = xlsx::GridAlignment { .. };
        if xml_dom::find_spans_at_depth(xf,"alignment",2,children) && children.len == 1 {
            let apply = ooxml::element_attr(xf,"applyAlignment");
            if apply[..] != "0" && apply[..] != "false" {
                let alignment = xf[children[0].start..children[0].end];
                let h = ooxml::element_attr(alignment,"horizontal");
                let v = ooxml::element_attr(alignment,"vertical");
                item.horizontal = if h[..] == "left" { 1 } else if h[..] == "center" { 2 } else if h[..] == "right" { 3 } else { 0 };
                item.vertical = if v[..] == "top" { 1 } else if v[..] == "center" { 2 } else if v[..] == "bottom" { 3 } else { 0 };
            }
        }
        out.push(item);
    }
}

// Keep workbook view geometry separate from transient desktop scrolling.
fn read_grid_pane(src: const u8[:]) -> xlsx::GridPane {
    var result = xlsx::GridPane { .. };
    if find(src,"pane") < 0 { return result; }
    var view = ooxml::SheetView { .. };
    var pane = ooxml::FrozenPane { .. };
    if ooxml::sheet_view(src,view).len != 0 || view.pane.end == 0 ||
       !ooxml::frozen_values(src,view,pane) { return result; }
    let row,col,valid = formula::parse_a1(pane.top[..]);
    if valid && row >= pane.rows && col >= pane.cols {
        result = xlsx::GridPane { rows:pane.rows, cols:pane.cols, first_row:row, first_col:col };
    }
    return result;
}

fn read_dimensions(src: const u8[:], model: xlsx::SpreadsheetModel&, sheet: i64,
    styles: const xlsx::GridAlignment[:]) -> bool {
    model.grid_panes.push(read_grid_pane(src));
    let start = model.aligned_cells.len;
    if styles.len > 0 { model.default_alignment = styles[0]; }
    if styles.len == 0 && find(src,"hidden") < 0 && find(src,"width") < 0 && find(src,"ht=") < 0 &&
       find(src,"ht ") < 0 && find(src,"ht\t") < 0 && find(src,"ht\n") < 0 && find(src,"ht\r") < 0 { return true; }
    var parser = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    var rows = false;
    var cols = false;
    var row = 0;
    var digit = 0.0;
    let col_start = model.column_dimensions.len;
    let row_start = model.row_dimensions.len;
    while true {
        let depth = nest.names.len;
        let tok = xml::next_token(parser);
        if !xml_dom::step_nest(nest,src,tok) { return false; }
        if tok.kind == xml::TOK_EOF { break; }
        if tok.kind != xml::TOK_START_ELEM && tok.kind != xml::TOK_SELF_CLOSE { continue; }
        if styles.len > 1 && rows && depth == 3 && xml_dom::local_name(src[tok.name_start..tok.name_start+tok.name_len]) == "c" {
            let attrs = src[tok.data_start..tok.data_start+tok.data_len];
            let index = ooxml::table_unsigned(attrs,"s",0);
            if index <= 0 || index >= styles.len { continue; }
            let style = styles[index];
            if style.horizontal == styles[0].horizontal && style.vertical == styles[0].vertical { continue; }
            let r,c,ok = formula::parse_a1(xml_dom::get_attr(attrs,"r")[..]);
            if ok && ooxml_edit::sheet_element(src,tok,nest.names[..3],"") {
                model.aligned_cells.push(xlsx::AlignedCell { key: formula::cell_hash_key(sheet,r,c), alignment: style });
            }
            continue;
        }
        if depth != 1 && depth != 2 { continue; }
        let name = xml_dom::local_name(src[tok.name_start..tok.name_start+tok.name_len]);
        if depth == 1 {
            rows = name == "sheetData" && ooxml_edit::sheet_element(src,tok,nest.names[..1],"");
            cols = name == "cols" && ooxml_edit::sheet_element(src,tok,nest.names[..1],"");
            continue;
        }
        if !(rows && name == "row" || cols && name == "col") ||
           !ooxml_edit::sheet_element(src,tok,nest.names[..2],"") { continue; }
        let attrs = src[tok.data_start..tok.data_start+tok.data_len];
        if rows {
            row = ooxml::table_unsigned(attrs,"r",row+1);
            if row < 1 || row > formula::MAX_ROWS { continue; }
        }
        let hidden = xml_dom::get_attr(attrs,"hidden");
        let skip = hidden[..] == "1" || hidden[..] == "true";
        let raw = xml_dom::get_attr(attrs,if rows { "ht" } else { "width" });
        let size,ok = formula::parse_f64_strict(raw[..]);
        // Saturate oversized metadata beyond a full viewport even at 25%.
        let custom = ok && size > 0.0;
        let logical = min(size,16384.0);
        if !skip && !custom { continue; }
        if rows {
            // The desktop importer uses the 96-PPI SheetJS hpx projection.
            let pitch = if skip { 0 } else { (floor(logical+0.5) as i64)+1 };
            dimension_run(model.row_dimensions,sheet,row-1,row,pitch);
        } else {
            let lo = ooxml::table_unsigned(attrs,"min",0);
            let hi = ooxml::table_unsigned(attrs,"max",0);
            if lo < 1 || hi < lo || hi > formula::MAX_COLS { continue; }
            if custom && digit == 0.0 { digit = digit_width(logical); }
            let pitch = if skip { 0 } else { (width_px(logical,digit) as i64)+1 };
            dimension_run(model.column_dimensions,sheet,lo-1,hi,pitch);
        }
    }
    sort(model.aligned_cells[start..]) { a,b => a.key < b.key }
    sort(model.column_dimensions[col_start..]) { a,b => a.first < b.first }
    sort(model.row_dimensions[row_start..]) { a,b => a.first < b.first }
    return true;
}
