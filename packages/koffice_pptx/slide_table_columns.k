// The same permutation is applied to the physical grid and every table row.
// Width-only writes never move cells, including those in a merged range.
namespace slide_tables;
import std;
import koffice_docx;
import koffice_opc;
import koffice_xml;

fn check_rows(src: const u8[:], grid: const Grid&, rectangular: bool) -> const u8[:] {
    var cells: xml_dom::Span[>..] = [];
    for r in grid.rows {
        let row = src[r.start..r.end];
        if !xml_dom::find_spans_at_depth(row,"tc",2,cells) { return INVALID; }
        for c in cells {
            let attrs = ooxml::validation_attrs(row[c.start..c.inner_start]);
            for name in split("gridSpan rowSpan",' ') {
                let n,ok = parse_int(xml_dom::get_attr(attrs,name,"1")[..]);
                if !ok || n < 1 { return INVALID; }
                if n > 1 { return MERGED; }
            }
            for name in split("hMerge vMerge",' ') {
                let flag = xml_dom::get_attr(attrs,name,"0");
                if flag[..] == "1" || flag[..] == "true" || flag[..] == "on" { return MERGED; }
                if flag[..] != "0" && flag[..] != "false" && flag[..] != "off" { return INVALID; }
            }
        }
        if rectangular && cells.len != grid.cols.len { return "use.office.presentation_table_grid_mismatch"; }
    }
    return "";
}

fn column_order(count: i64, pos: ooxml::SlideTablePath, op: Edit, order: i64[>..]&, result: u8[>..]&) -> const u8[:] {
    let parent = str("/slide[",pos.slide,"]/table[",pos.table,"]");
    let source = pos.col-1;
    if op.parent.len > 0 && op.parent != parent[..] { return PARENT; }
    if op.kind == REMOVE && count == 1 { return "use.office.presentation_last_table_column"; }
    for i in 0..count {
        if i != source || (op.kind != REMOVE && op.kind != MOVE) { order.push(i); }
    }
    if op.kind == REMOVE { return ""; }
    var at = op.position.index;
    if op.position.anchor.len > 0 {
        var dest = ooxml::SlideTablePath { .. };
        if !ooxml::slide_table_path(op.position.anchor,dest) || dest.col < 1 { return MISSING; }
        if dest.slide != pos.slide || dest.table != pos.table { return PARENT; }
        if dest.col > count { return MISSING; }
        at = dest.col-1;
        if op.kind == MOVE && at == source { at = source; }
        else {
            if op.kind == MOVE && at > source { at--; }
            if op.position.after { at++; }
        }
    } else if at < 0 { at = if op.kind == COPY { source+1 } else { order.len }; }
    if at > order.len {
        return if op.kind == ADD_COLUMN { "use.office.presentation_table_column_index_invalid" } else { "use.office.position_invalid" };
    }
    if op.kind == SWAP {
        if at >= count { return MISSING; }
        order[source] = at;
        order[at] = source;
    } else {
        order.push(0);
        var j = order.len-1;
        while j > at { order[j] = order[j-1]; j--; }
        order[at] = source;
    }
    format(result,parent[..],"/col[",at+1,"]");
    return "";
}

fn edit_columns(src: const u8[:], grid: Grid&, pos: ooxml::SlideTablePath, op: Edit,
                out: u8[>..]&, result: u8[>..]&) -> const u8[:] {
    if op.kind == ADD_COLUMN {
        if pos.row != 0 || pos.col != 0 { return UNSUPPORTED; }
    } else if pos.col == 0 || (op.kind != MOVE && op.kind != COPY && op.kind != SWAP &&
               op.kind != REMOVE && op.kind != SET_WIDTH) { return UNSUPPORTED; }
    if op.kind != SET_WIDTH {
        let error = check_rows(src,grid,true);
        if error.len > 0 { return error; }
    }
    let data = src[grid.grid.start..grid.grid.end];
    var widths: i64[>..] = [];
    var total = 0;
    for c in grid.cols {
        let n,ok = parse_int(ooxml::element_attr(data[c.start..c.inner_start],"w")[..]);
        if !ok || n < 1 { return INVALID; }
        if n > MAX_EMU-total { return LIMIT; }
        total += n;
        widths.push(n);
    }
    if op.kind == SET_WIDTH {
        let col = grid.cols[pos.col-1];
        let left = total-widths[pos.col-1];
        if op.width > MAX_EMU-left { return WIDTH; }
        grid.width = left+op.width;
        out.append(src[..grid.grid.start+col.start]);
        if !coordinate(data[col.start..col.end],"w",op.width,out) { return INVALID; }
        out.append(src[grid.grid.start+col.end..]);
        return "";
    }
    var order: i64[>..] = [];
    let failure = column_order(grid.cols.len,pos,op,order,result);
    if failure.len > 0 { return failure; }
    let invalid = dimensions(grid.rows.len,order.len);
    if invalid.len > 0 { return invalid; }
    let average = total/grid.cols.len;
    var width = 0;
    for i in order {
        let w = if i < 0 { average } else { widths[i] };
        if w > MAX_EMU-width { return LIMIT; }
        width += w;
    }
    if op.kind != MOVE && op.kind != SWAP { grid.width = width; }
    if op.kind == ADD_COLUMN && op.text.len > opc::MAX_INFLATED/grid.rows.len { return LIMIT; }
    var extra: u8[>..] = [];
    if op.kind == ADD_COLUMN { format(extra,"<",xml_dom::tag_prefix(data),"gridCol w=\"",average,"\"/>"); }
    out.append(src[..grid.grid.start]);
    emit_order(data,grid.cols[..],order[..],extra[..],out);
    var end = grid.grid.end;
    var cells: xml_dom::Span[>..] = [];
    for row in grid.rows {
        if row.start < end { return INVALID; }
        out.append(src[end..row.start]);
        let body = src[row.start..row.end];
        if !xml_dom::find_spans_at_depth(body,"tc",2,cells) || cells.len != grid.cols.len { return INVALID; }
        extra.clear();
        if op.kind == ADD_COLUMN { new_cell(xml_dom::tag_prefix(body),op.text,extra); }
        emit_order(body,cells[..],order[..],extra[..],out);
        if out.len > opc::MAX_INFLATED { return LIMIT; }
        end = row.end;
    }
    out.append(src[end..]);
    return "";
}

fn emit_order(src: const u8[:], spans: const xml_dom::Span[:], order: const i64[:],
              extra: const u8[:], out: u8[>..]&) {
    var cursor = 0;
    for i in 0..spans.len {
        let span = spans[i];
        out.append(src[cursor..span.start]);
        if i < order.len {
            let from = order[i];
            if from < 0 { out.append(extra); }
            else { out.append(src[spans[from].start..spans[from].end]); }
        }
        cursor = span.end;
    }
    if order.len > spans.len {
        let last = order[spans.len];
        if last < 0 { out.append(extra); }
        else { out.append(src[spans[last].start..spans[last].end]); }
    }
    out.append(src[cursor..]);
}
