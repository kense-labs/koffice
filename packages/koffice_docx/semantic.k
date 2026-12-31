// Unified bounded OOXML semantic reader & view renderer (DOCX / XLSX / PPTX).
namespace ooxml;
import std;
import json;
import encoding.xml;
import crypto;
import hex;
import koffice_policy;
import .semantic_view;
import koffice_opc;
import koffice_xml;
import .format_runs;
import .cell_range;
import .formula_storage;
import .sheet_views;
import .sheet_query;
import .cell_font;
import .named_ranges;
import .validation;
import .conditional_nodes;
import .filters;
import .tables_nodes;
import .tables_selector;
import .hyperlinks;
import .comment_nodes;
import .image_nodes;
import .word_links;
import .word_table_nodes;
import .word_query;
import .slide_links;
import .slide_shape_nodes;
import .slide_objects;
import .slide_select;
import .selector_nodes;
import .slide_tables;
import .hyperlinks_sheet;
import koffice_formula;

struct SheetRef {
    name_off: i64 = 0,
    name_len: i64 = 0,
    part_off: i64 = 0,
    part_len: i64 = 0,
    id_off: i64 = 0,
    id_len: i64 = 0,
}

root struct SheetList {
    pool: u8[>..] = [],
    items: SheetRef[>..] = [],
}

fn sheet_name(sl: const SheetList&, i: i64) -> const u8[:] {
    let it = sl.items[i];
    return sl.pool[it.name_off..it.name_off + it.name_len];
}

fn sheet_part(sl: const SheetList&, i: i64) -> const u8[:] {
    let it = sl.items[i];
    return sl.pool[it.part_off..it.part_off + it.part_len];
}

fn resolve_rel_target(rels_xml: const u8[:], rid: const u8[:], prefix: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var parser = xml::parser_new(rels_xml);
    loop {
        let tok = xml::next_token(parser);
        if tok.kind == xml::TOK_ERR || tok.kind == xml::TOK_EOF { return false; }
        if tok.kind != xml::TOK_START_ELEM && tok.kind != xml::TOK_SELF_CLOSE { continue; }
        if xml_dom::local_name(rels_xml[tok.name_start..tok.name_start + tok.name_len]) != "Relationship" { continue; }
        let attrs = rels_xml[tok.data_start..tok.data_start + tok.data_len];
        if xml_dom::get_attr(attrs, "Id")[..] != rid { continue; }
        if xml_dom::get_attr(attrs, "TargetMode")[..] == "External" { return false; }
        let tgt = xml_dom::get_attr(attrs, "Target");
        if tgt.len == 0 || find(tgt[..], "..") >= 0 || contains(tgt[..], ':') { return false; }
        if tgt[0] == '/' { out.append(tgt[1..]); }
        else { format(out, prefix, tgt[..]); }
        return true;
    }
}

// Relationship prefixes are scoped XML aliases. A serializer may change r:id to ns1:id.
fn sheet_relationship_id(wb: const u8[:], parents: const xml::Token[:], attrs: const u8[:]) -> u8[>..] {
    var field: u8[>..] = [];
    return sheet_relationship_field(wb,parents,attrs,field);
}

fn sheet_relationship_field(wb: const u8[:], parents: const xml::Token[:], attrs: const u8[:], field: u8[>..]&) -> u8[>..] {
    var pos = 0;
    var key: u8[>..] = [];
    var value: u8[>..] = [];
    var id: u8[>..] = [];
    while xml::next_attr(attrs,pos,key,value) {
        if !ends_with(key[..],":id") || key.len <= 3 { continue; }
        let declaration = str("xmlns:",key[..key.len-3]);
        var uri = xml_dom::get_attr(attrs,declaration[..]);
        var n = parents.len;
        while uri.len == 0 && n > 0 {
            n--;
            let parent = parents[n];
            uri = xml_dom::get_attr(wb[parent.data_start..parent.data_start+parent.data_len],declaration[..]);
        }
        if uri[..] != opc::R && uri[..] != "http://purl.oclc.org/ooxml/officeDocument/relationships" { continue; }
        if id.len > 0 { id.clear(); field.clear(); return id; }
        field.append(key[..]);
        id.append(value[..]);
    }
    return id;
}

fn list_sheets(book: const opc::Book&, out: SheetList&) -> bool {
    out.pool.clear();
    out.items.clear();
    let wb = opc::read(book, "xl/workbook.xml");
    let rels = opc::read(book, "xl/_rels/workbook.xml.rels");
    if wb.len == 0 || rels.len == 0 { return false; }
    var parser = xml::parser_new(wb);
    var part: u8[>..] = [];
    var nest = xml_dom::Nest { .. };
    loop {
        let tok = xml::next_token(parser);
        if !xml_dom::step_nest(nest,wb,tok) { return false; }
        if tok.kind == xml::TOK_EOF { return true; }
        if tok.kind != xml::TOK_START_ELEM && tok.kind != xml::TOK_SELF_CLOSE { continue; }
        let parent_count = nest.names.len - (if tok.kind == xml::TOK_START_ELEM { 1 } else { 0 });
        if parent_count != 2 || xml_dom::local_name(wb[tok.name_start..tok.name_start + tok.name_len]) != "sheet" { continue; }
        let parent = nest.names[1];
        if xml_dom::local_name(wb[parent.name_start..parent.name_start+parent.name_len]) != "sheets" { continue; }
        let attrs = wb[tok.data_start..tok.data_start + tok.data_len];
        let sname = xml_dom::get_attr(attrs, "name");
        let rid = sheet_relationship_id(wb,nest.names[..parent_count],attrs);
        if sname.len == 0 || rid.len == 0 { return false; }
        if !resolve_rel_target(rels, rid[..], "xl/", part) { return false; }
        let noff = out.pool.len;
        out.pool.append(sname[..]);
        let poff = out.pool.len;
        out.pool.append(part[..]);
        let id = xml_dom::get_attr(attrs,"sheetId");
        let id_off = out.pool.len;
        out.pool.append(id[..]);
        out.items.push(SheetRef { name_off: noff, name_len: sname.len, part_off: poff, part_len: part.len,
                                  id_off: id_off, id_len: id.len });
    }
}

fn list_slides(book: const opc::Book&, out: SheetList&) -> bool {
    out.pool.clear();
    out.items.clear();
    let pres = opc::read(book, "ppt/presentation.xml");
    let rels = opc::read(book, "ppt/_rels/presentation.xml.rels");
    if pres.len == 0 || rels.len == 0 { return false; }
    var parser = xml::parser_new(pres);
    var part: u8[>..] = [];
    var idx = 0;
    var nest = xml_dom::Nest { .. };
    loop {
        let tok = xml::next_token(parser);
        if !xml_dom::step_nest(nest,pres,tok) { return false; }
        if tok.kind == xml::TOK_EOF { return true; }
        if tok.kind != xml::TOK_START_ELEM && tok.kind != xml::TOK_SELF_CLOSE { continue; }
        let parent_count = nest.names.len - (if tok.kind == xml::TOK_START_ELEM { 1 } else { 0 });
        if parent_count != 2 || xml_dom::local_name(pres[tok.name_start..tok.name_start + tok.name_len]) != "sldId" { continue; }
        let parent = nest.names[1];
        if xml_dom::local_name(pres[parent.name_start..parent.name_start+parent.name_len]) != "sldIdLst" { continue; }
        let attrs = pres[tok.data_start..tok.data_start + tok.data_len];
        let rid = sheet_relationship_id(pres,nest.names[..parent_count],attrs);
        if rid.len == 0 { return false; }
        if !resolve_rel_target(rels, rid[..], "ppt/", part) { return false; }
        idx++;
        let sname = str("slide[", idx, "]");
        let noff = out.pool.len;
        out.pool.append(sname[..]);
        let poff = out.pool.len;
        out.pool.append(part[..]);
        let slide_id = xml_dom::get_attr(attrs,"id");
        let id_off = out.pool.len;
        out.pool.append(slide_id[..]);
        out.items.push(SheetRef { name_off: noff, name_len: sname.len, part_off: poff, part_len: part.len,
                                  id_off: id_off, id_len: slide_id.len });
    }
}

fn sha256_hex(data: const u8[:]) -> u8[>..] {
    var st = crypto::sha256_init();
    crypto::sha256_update(st, data);
    let dig = crypto::sha256_final(st);
    var out: u8[>..] = [];
    hex::encode(out, dig[..]);
    return out;
}

fn append_node_json(
    out: u8[>..]&,
    path: const u8[:],
    tag: const u8[:],
    kind: const u8[:],
    text: const u8[:],
    child_count: i64,
    children_json: const u8[:] = "",
    format_json: const u8[:] = "",
    preview: const u8[:] = "",
    style: const u8[:] = "\x00"
) {
    out.append("{\"path\":");
    json::format_string(out, path);
    out.append(",\"tag\":");
    json::format_string(out, tag);
    out.append(",\"type\":");
    json::format_string(out, kind);
    out.append(",\"text\":");
    json::format_string(out, text);
    if style != "\x00" {
        out.append(",\"style\":");
        json::format_string(out,style);
    }
    format(out, ",\"childCount\":", child_count);
    if preview.len > 0 {
        out.append(",\"preview\":");
        json::format_string(out,preview);
    }
    if format_json.len > 0 { format(out, ",\"format\":", format_json); }
    if children_json.len > 0 { format(out, ",\"children\":[", children_json, "]"); }
    out.push('}');
}

fn parse_one_based_index(segment: const u8[:], prefix: const u8[:]) -> i64 {
    if !starts_with(segment, prefix) || !ends_with(segment, "]") { return -1; }
    let inner = segment[prefix.len..segment.len - 1];
    let n, ok = parse_int(inner);
    if !ok || n < 1 { return -1; }
    return n;
}

// Direct runs use the same paragraph numbering as /body/p[N] readback.
fn paragraph_run(path: const u8[:]) -> i64, i64 {
    let slash = find(path,"/r[");
    if slash < 0 { return -1,-1; }
    let paragraph = parse_one_based_index(path[..slash],"/body/p[");
    let run = parse_one_based_index(path[slash..],"/r[");
    if paragraph < 1 || run < 1 { return -1,-1; }
    for ch in path[8..slash-1] { if !ascii::is_digit(ch) { return -1,-1; } }
    for ch in path[slash+3..path.len-1] { if !ascii::is_digit(ch) { return -1,-1; } }
    return paragraph,run;
}

fn parse_shared_strings(book: const opc::Book&, out_pool: u8[>..]&, out_offs: i64[>..]&, out_lens: i64[>..]&) {
    out_pool.clear();
    out_offs.clear();
    out_lens.clear();
    let ss = opc::read(book, "xl/sharedStrings.xml");
    if ss.len == 0 { return; }
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(ss, "si", 2, spans) { return; }
    var txt: u8[>..] = [];
    for sp in spans {
        xml_dom::extract_t_text(ss[sp.start..sp.end], txt);
        out_offs.push(out_pool.len);
        out_lens.push(txt.len);
        out_pool.append(txt[..]);
    }
}

fn extract_cell_value(cell_xml: const u8[:], ss_pool: const u8[:], ss_offs: const i64[:], ss_lens: const i64[:], out_text: u8[>..]&, out_ref: u8[>..]&, infer_address: bool = false) -> bool {
    out_text.clear();
    out_ref.clear();
    var parser = xml::parser_new(cell_xml);
    var ctype: u8[>..] = [];
    var in_v = false;
    var in_t = false;
    var val: u8[>..] = [];
    loop {
        let tok = xml::next_token(parser);
        if tok.kind == xml::TOK_ERR { return false; }
        if tok.kind == xml::TOK_EOF { break; }
        let loc = xml_dom::local_name(cell_xml[tok.name_start..tok.name_start + tok.name_len]);
        if (tok.kind == xml::TOK_START_ELEM || tok.kind == xml::TOK_SELF_CLOSE) && loc == "c" {
            let attrs = cell_xml[tok.data_start..tok.data_start + tok.data_len];
            let r = xml_dom::get_attr(attrs, "r");
            let t = xml_dom::get_attr(attrs, "t");
            out_ref.append(r[..]);
            ctype.append(t[..]);
        } else if tok.kind == xml::TOK_START_ELEM {
            if loc == "v" { in_v = true; }
            else if loc == "t" { in_t = true; }
        } else if tok.kind == xml::TOK_END_ELEM {
            if loc == "v" { in_v = false; }
            else if loc == "t" { in_t = false; }
        } else if (in_v || in_t) && tok.kind == xml::TOK_TEXT {
            xml::unescape(cell_xml[tok.data_start..tok.data_start + tok.data_len], val);
        }
    }
    if ctype[..] == "b" {
        if val[..] == "1" || val[..] == "true" { out_text.append("true"); }
        else if val[..] == "0" || val[..] == "false" { out_text.append("false"); }
        else { return false; }
        return infer_address || out_ref.len > 0;
    }
    if ctype[..] == "s" {
        let idx, ok = parse_int(trim(val[..]));
        if ok && idx >= 0 && idx < ss_offs.len {
            out_text.append(ss_pool[ss_offs[idx]..ss_offs[idx] + ss_lens[idx]]);
            return true;
        }
    }
    out_text.append(val[..]);
    return infer_address || out_ref.len > 0;
}

// SpreadsheetML permits omitting r on both rows and cells. Materialized
// addresses advance from the preceding row/column, including explicit jumps.
struct SheetCellRef {
    start: i64,
    end: i64,
    row: i64,
    col: i64,
}

fn sheet_cells(src: const u8[:], cells: SheetCellRef[>..]&, row_depth: i64 = 3) -> bool {
    cells.clear();
    var rows: xml_dom::Span[>..] = [];
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"row",row_depth,rows) { return false; }
    var row = -1;
    for sp in rows {
        let record = src[sp.start..sp.end];
        let number = xml_dom::get_attr(validation_attrs(record),"r");
        row = if number.len > 0 { conditional_uint(number[..],1048576)-1 } else { row+1 };
        if row < 0 || row >= 1048576 || !xml_dom::find_spans_at_depth(record,"c",2,spans) { return false; }
        var col = 0;
        for cell in spans {
            let ref = xml_dom::get_attr(validation_attrs(record[cell.start..cell.end]),"r");
            var r = row;
            if ref.len > 0 {
                let y,x,ok = formula::parse_a1(ref[..]);
                if !ok { return false; }
                r = y;
                col = x;
            }
            if col >= 16384 { return false; }
            cells.push(SheetCellRef { start: sp.start+cell.start, end: sp.start+cell.end, row: r, col: col });
            col++;
        }
    }
    return true;
}

// Direct OOXML format codes, independent of the locale used for display.
fn builtin_code(id: i64) -> const u8[:] {
    let codes: const u8[:][23] = ["General","0","0.00","#,##0","#,##0.00","","","","",
        "0%","0.00%","0.00E+00","# ?/?","# ??/??","mm-dd-yy","d-mmm-yy","d-mmm","mmm-yy",
        "h:mm AM/PM","h:mm:ss AM/PM","h:mm","h:mm:ss","m/d/yy h:mm"];
    if id == 49 { return "@"; }
    if id >= 0 && id < codes.len { return codes[id]; }
    return "";
}

fn element_attr(src: const u8[:], name: const u8[:]) -> u8[>..] {
    var parser = xml::parser_new(src);
    let t = xml::next_token(parser);
    return xml_dom::get_attr(src[t.data_start..t.data_start+t.data_len],name);
}

fn cell_border(src: const u8[:], xf: const u8[:], info: u8[>..]&) {
    let raw = element_attr(xf,"borderId");
    let index,ok = parse_int(raw[..]);
    if !ok || index < 0 { return; }
    format_property(info,"borderId",raw[..]);
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"borders",2,spans) || spans.len != 1 { return; }
    let group = src[spans[0].start..spans[0].end];
    if !xml_dom::find_spans_at_depth(group,"border",2,spans) || index >= spans.len { return; }
    let border = group[spans[index].start..spans[index].end];
    let keys: const u8[:][5] = ["borderLeft","borderRight","borderTop","borderBottom","borderDiagonal"];
    for tag,i in split("left right top bottom diagonal",' ') {
        if !xml_dom::find_spans_at_depth(border,tag,2,spans) || spans.len != 1 { continue; }
        let line = border[spans[0].start..spans[0].end];
        let style = element_attr(line,"style");
        if style.len == 0 || style[..] == "none" { continue; }
        format_property(info,keys[i],style[..]);
        if !xml_dom::find_spans_at_depth(line,"color",2,spans) || spans.len != 1 { continue; }
        let rgb = element_attr(line[spans[0].start..spans[0].end],"rgb");
        if rgb.len == 8 || rgb.len == 6 { format_property(info,str(keys[i],"Color"),rgb[rgb.len-6..]); }
    }
    for tag,i in split("diagonalUp diagonalDown",' ') {
        let value = element_attr(border,tag);
        if value.len > 0 {
            format_property(info,if i == 0 { "borderDiagonalUp" } else { "borderDiagonalDown" },
                            if value[..] == "1" || value[..] == "true" { "true" } else { "false" });
        }
    }
}

fn direct_cell_format(src: const u8[:], xf: const u8[:], info: u8[>..]&) {
    var spans: xml_dom::Span[>..] = [];
    let number = element_attr(xf,"numFmtId");
    let id,ok = parse_int(number[..]);
    if ok && id >= 0 {
        format_property(info,"numberFormatId",number[..]);
        if id < 164 { format_property(info,"numberFormat",builtin_code(id)); }
        else if xml_dom::find_spans_at_depth(src,"numFmt",3,spans) {
            for sp in spans {
                let item = src[sp.start..sp.end];
                if element_attr(item,"numFmtId")[..] == number[..] {
                    format_property(info,"numberFormat",element_attr(item,"formatCode")[..]);
                    break;
                }
            }
        }
    }
    let fill = element_attr(xf,"fillId");
    let index,valid = parse_int(fill[..]);
    if !valid || index < 0 { return; }
    format_property(info,"fillId",fill[..]);
    if !xml_dom::find_spans_at_depth(src,"fills",2,spans) || spans.len != 1 { return; }
    let list = src[spans[0].start..spans[0].end];
    if !xml_dom::find_spans_at_depth(list,"fill",2,spans) || index >= spans.len { return; }
    let item = list[spans[index].start..spans[index].end];
    if !xml_dom::find_spans_at_depth(item,"patternFill",2,spans) || spans.len != 1 { return; }
    let pattern = item[spans[0].start..spans[0].end];
    if element_attr(pattern,"patternType")[..] != "solid" ||
       !xml_dom::find_spans_at_depth(pattern,"fgColor",2,spans) || spans.len != 1 { return; }
    let rgb = element_attr(pattern[spans[0].start..spans[0].end],"rgb");
    if rgb.len == 8 || rgb.len == 6 { format_property(info,"fill",rgb[rgb.len-6..]); }
}
fn cell_style_info(book: const opc::Book&, index: const u8[:], info: u8[>..]&) {
    let n,valid = parse_int(index);
    if !valid || n < 0 { return; }
    let src = opc::read(book,"xl/styles.xml");
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"cellXfs",2,spans) || spans.len != 1 { return; }
    let group = src[spans[0].start..spans[0].end];
    if !xml_dom::find_spans_at_depth(group,"xf",2,spans) || n >= spans.len { return; }
    let xf = group[spans[n].start..spans[n].end];
    format_property(info,"styleIndex",index);
    cell_font(src,xf,info);
    direct_cell_format(src,xf,info);
    cell_border(src,xf,info);
    if !xml_dom::find_spans_at_depth(xf,"alignment",2,spans) || spans.len != 1 { return; }
    let item = xf[spans[0].start..spans[0].end];
    var parser = xml::parser_new(item);
    let token = xml::next_token(parser);
    let attrs = item[token.data_start..token.data_start+token.data_len];
    for key in split("horizontal vertical wrapText shrinkToFit textRotation indent readingOrder",' ') {
        let value = xml_dom::get_attr(attrs,key);
        if value.len == 0 { continue; }
        if key == "readingOrder" {
            if value[..] == "1" { format_property(info,key,"ltr"); }
            if value[..] == "2" { format_property(info,key,"rtl"); }
        } else if key == "wrapText" || key == "shrinkToFit" {
            if value[..] == "1" || value[..] == "true" { format_property(info,key,"true"); }
            if value[..] == "0" || value[..] == "false" { format_property(info,key,"false"); }
        } else {
            let name = if key == "horizontal" { "alignment" } else if key == "vertical" { "verticalAlignment" } else { key };
            format_property(info,name,value[..]);
        }
    }
}

fn freeze_node(src: const u8[:], path: const u8[:], out: u8[>..]&) -> bool {
    var view = SheetView { .. };
    if sheet_view(src,view).len > 0 || view.pane.end == 0 { return false; }
    var pane = FrozenPane { .. };
    if !frozen_values(src,view,pane) { return false; }
    let rows = pane.rows;
    let cols = pane.cols;
    var info: u8[>..] = [];
    info.append("{\"activePane\":");
    json::format_string(info,pane.active[..]);
    format(info,",\"frozenColumns\":\"",cols,"\",\"frozenRows\":\"",rows,
        "\",\"nativeMutable\":\"true\",\"state\":\"frozen\",\"topLeftCell\":");
    json::format_string(info,pane.top[..]);
    info.push('}');
    let text = str(rows," frozen row(s), ",cols," frozen column(s)");
    append_node_json(out,path,"freeze","frozen-pane",text[..],0,"",info[..]);
    return true;
}

fn format_property(info: u8[>..]&, key: const u8[:], value: const u8[:]) {
    if value.len == 0 { return; }
    info.push(if info.len == 0 { '{' } else { ',' });
    format(info,"\"",key,"\":");
    json::format_string(info,value);
}

// An unprefixed attribute never inherits the default element namespace.
fn word_run_attr(attrs: const u8[:], scope: const u8[:], local: const u8[:]) -> u8[>..] {
    var pos = 0;
    var key: u8[>..] = [];
    var value: u8[>..] = [];
    while xml::next_attr(attrs,pos,key,value) {
        let colon = find(key[..],":");
        if colon <= 0 || key[..colon] == "xmlns" || key[colon+1..] != local { continue; }
        let uri = xml_dom::get_attr(scope,str("xmlns:",key[..colon])[..]);
        if uri[..] == markup::WORD_NS || uri[..] == PART_WORD_STRICT ||
           (uri.len == 0 && key[..colon] == "w") { return value; }
    }
    return str("");
}

fn run_format(fragment: const u8[:], info: u8[>..]&, inherited: const u8[:] = "") -> bool {
    let src = trim(fragment);
    var properties: xml_dom::Span[>..] = [];
    if !word_fragment(src,inherited) { return true; }
    var scope = str(inherited);
    inherit_word_attrs(scope,src);
    if !word_children(src,scope[..],"rPr",properties) { return false; }
    if properties.len == 0 { return true; }
    let props = src[properties[0].start..properties[0].end];
    inherit_word_attrs(scope,props);
    var parser = view_cursor(props);
    var seen = 0;
    var text_case = -1;
    loop {
        let item = view_next(parser);
        if item.len == 0 { break; }
        if !word_fragment(item,scope[..]) { continue; }
        let canonical = str("w:",view_tag(item));
        let tag = canonical[..];
        let attrs = validation_attrs(item);
        let prefix = inherit_word_attrs(scope,item);
        let key = docx_format::word_val_key(attrs,scope[..]);
        let enabled = key.len == 0 || docx_format::enabled_value(attrs,key[..]);
        let value = xml_dom::get_attr(attrs,key[..]);
        if tag == "w:caps" || tag == "w:smallCaps" {
            if text_case < 0 { text_case = 0; }
            if enabled { text_case = max(text_case,if tag == "w:caps" { 2 } else { 1 }); }
            restore_word_attrs(scope,prefix);
            continue;
        }
        let tags: const u8[:][11] = ["w:b","w:i","w:u","w:strike","w:dstrike","w:color","w:highlight",
                                      "w:vertAlign","w:sz","w:rFonts","w:lang"];
        let keys: const u8[:][11] = ["bold","italic","underline","strike","doubleStrike","color","highlight",
                                      "script","size","font","language"];
        for name,i in tags {
            if name != tag || (seen & (1 << i)) != 0 { continue; }
            seen = seen | (1 << i);
            if tag == "w:rFonts" || tag == "w:lang" {
                let font = tag == "w:rFonts";
                if font { format_property(info,"font",word_run_attr(attrs,scope[..],"ascii")[..]); }
                else { format_property(info,"language",value[..]); }
                format_property(info,str(keys[i],".eastAsia"),word_run_attr(attrs,scope[..],"eastAsia")[..]);
                format_property(info,str(keys[i],".complexScript"),word_run_attr(attrs,scope[..],if font { "cs" } else { "bidi" })[..]);
            } else if tag == "w:highlight" {
                let label = docx_format::normalized_label(value[..]);
                for name in split(docx_format::HIGHLIGHTS,'|') {
                    if label[..] == docx_format::normalized_label(name)[..] {
                        format_property(info,"highlight",name);
                        break;
                    }
                }
            } else if tag == "w:sz" {
                let n,ok = parse_int(value[..]);
                if ok && n > 0 { format_property(info,"size",str(n/2,if n%2 == 0 { "pt" } else { ".5pt" })); }
            } else if tag == "w:u" {
                format_property(info,"underline",if key.len == 0 { "single" } else { value[..] });
            } else if docx_format::flag(tag) != 0 {
                format_property(info,keys[i],if enabled { "true" } else { "false" });
            } else {
                format_property(info,keys[i],value[..]);
            }
            break;
        }
        restore_word_attrs(scope,prefix);
    }
    if text_case >= 0 {
        format_property(info,"textCase",if text_case == 2 { "all-caps" } else if text_case == 1 { "small-caps" } else { "none" });
    }
    if info.len > 0 { info.push('}'); }
    return true;
}

fn direct_xml_text(src: const u8[:], out: u8[>..]&) -> bool {
    var parser = xml::parser_new(src);
    loop {
        let t = xml::next_token(parser);
        if t.kind == xml::TOK_EOF { return true; }
        let data = src[t.data_start..t.data_start+t.data_len];
        if t.kind == xml::TOK_TEXT {
            if !xml::unescape(data,out) { return false; }
        } else if t.kind == xml::TOK_CDATA { out.append(data); }
        else if t.kind != xml::TOK_COMMENT && t.kind != xml::TOK_PI { return false; }
    }
}

fn next_sheet_filter(filters: const u8[:], cursor: i64&, key: u8[>..]&, expected: u8[>..]&, presence: bool&) -> bool {
    if cursor >= filters.len || filters[cursor] != '[' { return false; }
    let rest = filters[cursor+1..];
    var close = 0;
    var nesting = 0;
    var quote: u8 = 0;
    while close < rest.len {
        let ch = rest[close];
        if quote != 0 {
            if ch == quote { quote = 0; }
        } else if ch == '"' || ch == '\'' { quote = ch; }
        else if ch == '[' { nesting++; }
        else if ch == ']' {
            if nesting == 0 { break; }
            nesting--;
        }
        close++;
    }
    if close == 0 || close >= rest.len { return false; }
    let token = trim(rest[..close]);
    let eq = find(token,"=");
    presence = eq < 0;
    key.clear();
    key.append(if presence { token } else { trim(token[..eq]) });
    expected.clear();
    if !presence {
        let value = trim(token[eq+1..]);
        if value.len == 0 { return false; }
        if value.len >= 2 && (value[0] == '"' || value[0] == '\'') && value[0] == value[value.len-1] {
            expected.append(value[1..value.len-1]);
        } else { expected.append(value); }
    }
    cursor += close + 2;
    return key.len > 0;
}

fn valid_sheet_filters(filters: const u8[:]) -> bool {
    var cursor = 0;
    var key: u8[>..] = [];
    var expected: u8[>..] = [];
    var presence = false;
    while cursor < filters.len {
        if !next_sheet_filter(filters,cursor,key,expected,presence) { return false; }
    }
    return true;
}

fn validation_index(segment: const u8[:]) -> i64 {
    let key = formula::lower_ascii(segment);
    if starts_with(key[..],"validation[") { return parse_one_based_index(key[..],"validation["); }
    return parse_one_based_index(key[..],"datavalidation[");
}

fn validation_node(sheet: const u8[:], index: i64, rule: const ValidationRule&, out: u8[>..]&) {
    var info: u8[>..] = [];
    format_property(info,"allowBlank",str(rule.blank)[..]);
    format_property(info,"error",rule.message[..]);
    format_property(info,"errorStyle",rule.style[..]);
    format_property(info,"errorTitle",rule.error_title[..]);
    format_property(info,"formula1",rule.first[..]);
    format_property(info,"formula2",rule.second[..]);
    format_property(info,"inCellDropdown",str(rule.dropdown)[..]);
    format_property(info,"operator",rule.op[..]);
    format_property(info,"prompt",rule.prompt[..]);
    format_property(info,"promptTitle",rule.prompt_title[..]);
    format_property(info,"ref",rule.refs[..]);
    format_property(info,"showError",str(rule.alert)[..]);
    format_property(info,"showInput",str(rule.input)[..]);
    format_property(info,"type",rule.kind[..]);
    info.push('}');
    append_node_json(out,str("/",sheet,"/dataValidation[",index,"]"),"dataValidation","data-validation",
                     rule.refs[..],0,"",info[..],str(rule.kind[..]," (",rule.refs[..],")"));
}

fn merge_node(name: const u8[:], index: i64, rect: CellRect, out: u8[>..]&) {
    let ref = rect_ref(rect);
    let info = str("{\"merge\":\"true\",\"ref\":\"",ref[..],"\"}");
    append_node_json(out,str("/",name,"/mergeCell[",index,"]"),"mergeCell","range",ref[..],0,"",info[..]);
}

root struct CellMembership {
    merges: CellRect[>..] = [],
    rules: xml_dom::Span[>..] = [],
    areas: ValidationArea[>..] = [],
}

fn read_cell_membership(src: const u8[:], membership: CellMembership&) -> bool {
    var groups: xml_dom::Span[>..] = [];
    if !read_merges(src,membership.merges) || !validation_spans(src,groups,membership.rules) { return false; }
    membership.areas.clear();
    for item,j in membership.rules {
        let attrs = validation_attrs(src[item.start..item.end]);
        if validation_refs(xml_dom::get_attr(attrs,"sqref")[..],j+1,membership.areas).len > 0 { return false; }
    }
    return true;
}

fn membership_info(sheet: const u8[:], src: const u8[:], membership: const CellMembership&,
                   r: i64, c: i64, info: u8[>..]&) {
    for area in membership.merges {
        if !contains_cell(area,r,c) { continue; }
        format_property(info,"merge",rect_ref(area)[..]);
        format_property(info,"mergeAnchor",if r == area.top && c == area.left { "true" } else { "false" });
        break;
    }
    for area in membership.areas {
        if !contains_cell(area.rect,r,c) { continue; }
        let part = membership.rules[area.index-1];
        let attrs = validation_attrs(src[part.start..part.end]);
        format_property(info,"dataValidation",str("/",sheet,"/dataValidation[",area.index,"]")[..]);
        format_property(info,"validationType",xml_dom::get_attr(attrs,"type","none")[..]);
        break;
    }
}

fn cell_node(book: const opc::Book&, cell: const u8[:], sheet: const u8[:], cref: const u8[:],
             value: const u8[:], info: u8[>..]&, out: u8[>..]&, count: i64 = 0, children: const u8[:] = "") -> bool {
    var parser = xml::parser_new(cell);
    let token = xml::next_token(parser);

    let kind = xml_dom::get_attr(cell[token.data_start..token.data_start+token.data_len],"t");
    var formulas: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(cell,"f",2,formulas) || formulas.len > 1 { return false; }
    let style = xml_dom::get_attr(cell[token.data_start..token.data_start+token.data_len],"s");
    if style.len > 0 { cell_style_info(book,style[..],info); }
    var split = 0;
    while split < cref.len && cref[split] >= 'A' && cref[split] <= 'Z' { split++; }
    var column: u8[>..] = [];
    var row: u8[>..] = [];
    json::format_string(column,cref[..split]);
    json::format_string(row,cref[split..]);
    let value_type = if kind[..] == "b" { "Boolean" } else if kind[..] == "e" { "Error" }
        else if kind[..] == "str" || kind[..] == "inlineStr" || kind[..] == "s" { "String" } else { "Number" };
    info.push(if info.len == 0 { '{' } else { ',' });
    format(info,"\"column\":",column[..],",\"row\":",row[..]);
    var present = value.len > 0 || kind[..] == "inlineStr";
    if formulas.len == 1 {
        let f = formulas[0];
        var expr: u8[>..] = [];
        if !xml::unescape(cell[f.inner_start..f.inner_end],expr) { return false; }
        if !xml_dom::find_spans_at_depth(cell,"v",2,formulas) { return false; }
        present = formulas.len == 1;
        info.append(",\"formula\":");
        json::format_string(info,expr[..]);
        format(info,",\"formulaCached\":\"",present,"\"");
        format_property(info,"formulaType",element_attr(cell[f.start..f.end],"t")[..]);
        format_property(info,"formulaRef",element_attr(cell[f.start..f.end],"ref")[..]);
    }
    format(info,",\"empty\":\"",value.len == 0,"\",\"valuePresent\":\"",present,
           "\",\"valueType\":\"",value_type,"\"}");
    append_node_json(out,str("/",sheet,"/",cref),"cell","cell",value,count,children,info[..]);
    return true;
}

fn worksheet_node(book: const opc::Book&, sheets: const SheetList&, i: i64, depth: i64,
                  ss_pool: const u8[:], ss_offs: const i64[:], ss_lens: const i64[:],
                  text: u8[>..]&, out: u8[>..]&, wanted_row: i64 = 0) -> bool {
    var plan = SelectorPlan { .. };
    var tree = SelectorTree { .. };
    var total = 0;
    var view = SemanticView { .. };
    return visit_worksheet(book,sheets,i,depth,ss_pool,ss_offs,ss_lens,text,out,wanted_row,plan,tree,-1,total,true,view);
}

fn visit_worksheet(book: const opc::Book&, sheets: const SheetList&, i: i64, depth: i64,
                   ss_pool: const u8[:], ss_offs: const i64[:], ss_lens: const i64[:],
                   text: u8[>..]&, out: u8[>..]&, wanted_row: i64, plan: const SelectorPlan&, tree: SelectorTree&,
                   limit: i64, total_matches: i64&, read_rows: bool, view: SemanticView&) -> bool {
    let query = limit >= 0;
    let cells_only = query && plan.branches.len == 1 && plan.chain.len == 1 && sheet_equal(plan.text[..],"cell");
    let name = sheet_name(sheets,i);
    let part = sheet_part(sheets,i);
    let src = opc::read(book,part);
    var data: xml_dom::Span[>..] = [];
    var rows: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"sheetData",2,data) || data.len > 1 { return false; }
    let body = if data.len == 1 { src[data[0].start..data[0].end] } else { "<sheetData/>" };
    if !xml_dom::find_spans_at_depth(body,"row",2,rows) { return false; }
    var members = CellMembership { .. };
    var links = SheetLinks { .. };
    var notes = SheetNotes { .. };
    if depth >= 0 && (!read_cell_membership(src,members) || !visible_sheet_links(book,part,links) ||
                      !read_sheet_notes(book,part,notes)) { return false; }
    var children: u8[>..] = [];
    var row_number = 0;
    var spans: xml_dom::Span[>..] = [];
    var value: u8[>..] = [];
    var address: u8[>..] = [];
    for sp,j in rows {
        if !read_rows { break; }
        let row = body[sp.start..sp.end];
        let attrs = validation_attrs(row);
        let number = xml_dom::get_attr(attrs,"r");
        row_number = if number.len == 0 { row_number+1 } else { conditional_uint(number[..],1048576) };
        if row_number <= 0 || row_number > 1048576 { return false; }
        if wanted_row > 0 && wanted_row != row_number { continue; }
        if !xml_dom::find_spans_at_depth(row,"c",2,spans) { return false; }
        if cells_only && total_matches >= limit { total_matches += spans.len; continue; }
        if j > 0 && !query { text.push('\n'); }
        let start = text.len;
        var cells: u8[>..] = [];
        var column = 0;
        for c,k in spans {
            if cells_only && total_matches >= limit { total_matches += spans.len-k; break; }
            let cell = row[c.start..c.end];
            if !extract_cell_value(cell,ss_pool,ss_offs,ss_lens,value,address,true) { return false; }
            if k > 0 { text.push('\t'); }
            text.append(value[..]);
            if depth < 2 && notes.order.len == 0 { continue; }
            if address.len == 0 {
                col_to_letters(column,address);
                format(address,row_number);
            }
            let r,x,ok = formula::parse_a1(address[..]);
            if !ok { return false; }
            column = x+1;
            if depth < 2 {
                var matched = 0;
                if !attach_sheet_notes(book,part,name,notes,r*16384+x,false,cells,matched) { return false; }
                continue;
            }
            var info: u8[>..] = [];
            membership_info(name,src,members,r,x,info);
            if cells_only {
                if out.len > 0 { out.push(','); }
                if !annotated_cell_node(book,part,cell,name,address[..],value[..],info,links,notes,0,out) { return false; }
                total_matches++;
                continue;
            }
            if k > 0 { cells.push(','); }
            if !annotated_cell_node(book,part,cell,name,address[..],value[..],info,links,notes,depth-2,cells) { return false; }
        }
        if cells_only { text.clear(); continue; }
        if depth > 0 {
            var props: u8[>..] = [];
            format_property(props,"height",xml_dom::get_attr(attrs,"ht")[..]);
            format_property(props,"hidden",xml_dom::get_attr(attrs,"hidden")[..]);
            format_property(props,"outlineLevel",xml_dom::get_attr(attrs,"outlineLevel")[..]);
            if props.len > 0 { props.push('}'); }
            if children.len > 0 { children.push(','); }
            append_node_json(children,str("/",name,"/row[",row_number,"]"),"row","row",text[start..],spans.len,cells[..],props[..]);
            if wanted_row > 0 { out.append(children[..]); return true; }
            if query {
                if !selector_index(children[..],tree,1) { return false; }
                tree.nodes[2].last = if j+1 == rows.len { 1 } else { 0 };
                if !collect_semantics(children[..],tree,plan,limit,out,total_matches,2,view) { return false; }
                selector_reset(tree,2);
                text.clear();
                children.clear();
            }
        }
    }
    if wanted_row > 0 { return false; }
    if depth < 0 || cells_only || view.mode == TEXT_VIEW || view.mode == OUTLINE_VIEW { return true; }
    var groups: xml_dom::Span[>..] = [];
    var rules: xml_dom::Span[>..] = [];
    if !conditional_spans(src,groups,rules,false) { return false; }
    if depth > 0 {
        for area,j in members.merges {
            if children.len > 0 { children.push(','); }
            merge_node(name,j+1,area,children);
        }
        var styles = DifferentialStyles { .. };
        var total = 0;
        if !append_conditional_rules(book,name,src,groups[..],rules[..],styles,"",rules.len,children,total) { return false; }
        for item,j in members.rules {
            var rule = ValidationRule { .. };
            if !read_validation(src[item.start..item.end],rule) { return false; }
            if children.len > 0 { children.push(','); }
            validation_node(name,j+1,rule,children);
        }
    }
    var props: u8[>..] = [];
    var auto = AutoFilter { .. };
    if !read_filter(src,auto) { return false; }
    if auto.refs.len > 0 {
        format_property(props,"autoFilterRef",auto.refs[..]);
        if depth > 0 {
            if children.len > 0 { children.push(','); }
            filter_node(auto,str("/",name,"/autofilter")[..],depth-1,children);
        }
    }
    var freeze: u8[>..] = [];
    if find(src,"pane") >= 0 && freeze_node(src,str("/",name,"/freeze")[..],freeze) && depth > 0 {
        if children.len > 0 { children.push(','); }
        children.append(freeze[..]);
    }
    var parts = TableParts { .. };
    if !read_table_parts(book,part,parts) { return false; }
    if parts.items.len > 0 { format_property(props,"tableCount",str(parts.items.len)[..]); }
    if depth > 0 {
        for j in parts.items.len {
            var table = Table { .. };
            var filter = AutoFilter { .. };
            if !read_table(opc::read(book,table_part(parts,j)),table,filter) { return false; }
            if children.len > 0 { children.push(','); }
            sheet_table_node(table,filter,str("/",name,"/table[",j+1,"]")[..],depth-1,children);
        }
    }
    if depth > 0 && links.count > 0 {
        for j in links.order {
            if links.items[j].fallback == 0 { continue; }
            if children.len > 0 { children.push(','); }
            if !sheet_link_node(book,part,name,links,j,"",children) { return false; }
        }
    }
    var extras = 0;
    if read_rows {
        for item in notes.comments {
            if item.emitted { continue; }
            extras++;
            if depth > 0 && !sheet_comment_node(book,part,name,notes,item,children) { return false; }
        }
    }
    if !owner_picture_nodes(book,name,part,true,"","",if depth > 0 { opc::MAX_INFLATED } else { 0 },children,extras) { return false; }
    if freeze.len > 0 { extras++; }
    let ref = sheets.items[i];
    format_property(props,"part",part);
    format_property(props,"sheetId",sheets.pool[ref.id_off..ref.id_off+ref.id_len]);
    if members.merges.len > 0 { format_property(props,"mergeCount",str(members.merges.len)[..]); }
    if rules.len > 0 { format_property(props,"conditionalFormatCount",str(rules.len)[..]); }
    if members.rules.len > 0 { format_property(props,"dataValidationCount",str(members.rules.len)[..]); }
    props.push('}');
    let count = extras + (if auto.refs.len > 0 { 1 } else { 0 }) + parts.items.len + links.count + rows.len + members.merges.len + rules.len + members.rules.len;
    if query {
        if children.len == 0 { return true; }
        var tail: u8[>..] = [];
        append_node_json(tail,str("/",name),"sheet","worksheet",selector_get(tree,1,"text"),count,children[..],props[..]);
        selector_reset(tree,1);
        if !selector_index(tail[..],tree,0) { return false; }
        tree.nodes[1].last = if i+1 == sheets.items.len { 1 } else { 0 };
        if !collect_semantics(tail[..],tree,plan,limit,out,total_matches,2,view) { return false; }
    } else { append_node_json(out,str("/",name),"sheet","worksheet",text[..],count,children[..],props[..]); }
    return true;
}

// Get one semantic node by path and depth (0..64), matching aster-office JSON shape.
fn get_node_json(book: const opc::Book&, path: const u8[:], depth: i64, out: u8[>..]&) -> bool {
    out.clear();
    if !policy::query_depth_ok(depth) { return false; }
    if picture_path(path) && !(starts_with(path,"/slide[") && find(path,"/group[") > 0) {
        var count = 0;
        return picture_nodes(book,path,"picture",1,out,count);
    }
    if comment_path(path) {
        var count = 0;
        return comment_nodes(book,path,"",1,out,count);
    }
    let kind = opc::detect_kind(book);
    if kind == opc::KIND_WORD {
        let doc_xml = opc::read(book, "word/document.xml");
        if find(path,"/p[") >= 0 { return word_paragraph_get(book,path,depth,out); }
        if starts_with(path,"/header[") || starts_with(path,"/footer[") {
            if find(path,"/tbl[") > 0 { return word_table_get(book,path,depth,out); }
            let owner = word_story_part(book,path);
            return owner.len > 0 && word_story_node(book,owner[..],path,depth,out);
        }
        if starts_with(path, "/body/tbl[") { return word_table_get(book,path,depth,out); }

        var p_spans: xml_dom::Span[>..] = [];
        var t_spans: xml_dom::Span[>..] = [];
        if !word_body_spans(doc_xml,"p",p_spans) { return false; }
        if !word_body_spans(doc_xml,"tbl",t_spans) { return false; }

        // Paths count paragraphs and tables separately. Readback follows XML order.
        var all_txt: u8[>..] = [];
        var body_children: u8[>..] = [];
        var text: u8[>..] = [];
        let child_depth = depth - (if path == "/" { 2 } else { 1 });
        var pi = 0;
        var ti = 0;
        while pi < p_spans.len || ti < t_spans.len {
            if pi+ti > 0 { all_txt.push('\n'); }
            if body_children.len > 0 { body_children.push(','); }
            if ti < t_spans.len && (pi == p_spans.len || t_spans[ti].start < p_spans[pi].start) {
                let sp = t_spans[ti];
                ti++;
                if !table_node(book,"word/document.xml",doc_xml[sp.start..sp.end],str("/body/tbl[",ti,"]")[..],child_depth,text,body_children) { return false; }
            } else {
                let sp = p_spans[pi];
                pi++;
                if !word_paragraph_node(book,"word/document.xml",doc_xml[sp.start..sp.end],str("/body/p[",pi,"]")[..],"",child_depth,text,body_children) { return false; }
            }
            all_txt.append(text[..]);
        }
        let body_count = p_spans.len + t_spans.len;
        if path == "/body" {
            append_node_json(out, "/body", "body", "body", all_txt[..], body_count, body_children[..], "{\"part\":\"word/document.xml\"}");
            return true;
        }
        if path == "/" {
            var root_children: u8[>..] = [];
            if depth >= 1 {
                append_node_json(root_children, "/body", "body", "body", all_txt[..], body_count, body_children[..], "{\"part\":\"word/document.xml\"}");
            }
            var comments = 0;
            if !comment_nodes(book,"","",if depth > 0 { opc::MAX_INFLATED } else { 0 },root_children,comments) { return false; }
            var count = 1+comments;
            if !word_extra_stories(book,"",0,depth-1,root_children,count) { return false; }
            append_node_json(out, "/", "document", "document", all_txt[..], count, root_children[..]);
            return true;
        }
        return false;
    }

    if kind == opc::KIND_SPREADSHEET {
        var sl = SheetList { .. };
        if !list_sheets(book, sl) { return false; }
        if named_target(path) {
            var selected = NamedSelector { .. };
            return get_named_range(book,sl,path,depth,selected,out).len == 0;
        }
        var ss_pool: u8[>..] = [];
        var ss_offs: i64[>..] = [];
        var ss_lens: i64[>..] = [];
        parse_shared_strings(book, ss_pool, ss_offs, ss_lens);

        if path == "/" {
            var wb_txt: u8[>..] = [];
            var sh_children: u8[>..] = [];
            for i in sl.items.len {
                var text: u8[>..] = [];
                if depth > 0 && sh_children.len > 0 { sh_children.push(','); }
                if !worksheet_node(book,sl,i,depth-1,ss_pool[..],ss_offs[..],ss_lens[..],text,sh_children) { return false; }
                if wb_txt.len > 0 && text.len > 0 { wb_txt.push('\n'); }
                wb_txt.append(text[..]);
            }
            var names = NamedRanges { .. };
            if read_named_ranges(book,sl,names).len > 0 { return false; }
            var count = sl.items.len;
            if names.items.len > 0 {
                count++;
                if depth >= 1 {
                    if sh_children.len > 0 { sh_children.push(','); }
                    named_collection(names,sl,depth-1,sh_children);
                }
            }
            append_node_json(out, "/", "workbook", "workbook", wb_txt[..], count, sh_children[..]);
            return true;
        }

        // Match /SheetName or /SheetName/A1
        if !starts_with(path, "/") { return false; }
        let rest = path[1..];
        let slash = find(rest, "/");
        let requested_sheet = if slash < 0 { rest } else { rest[..slash] };
        let target_cell = if slash < 0 { "" } else { rest[slash + 1..] };
        for i in sl.items.len {
            let target_sheet = sheet_name(sl,i);
            if formula::lower_ascii(target_sheet)[..] != formula::lower_ascii(requested_sheet)[..] { continue; }
            let spart = sheet_part(sl, i);
            let sxml = opc::read(book, spart);
            if sheet_hyperlink_path(path) {
                return get_sheet_link(book,spart,target_sheet,path,ss_pool[..],ss_offs[..],ss_lens[..],out);
            }
            if target_cell.len >= 6 && sheet_equal(target_cell[..6],"table[") {
                return get_sheet_table(book,spart,target_sheet,target_cell,depth,out);
            }
            if target_cell.len >= 3 && sheet_equal(target_cell[..3],"cf[") {
                let index = conditional_index(target_cell);
                if index < 1 || !sheet_equal(target_cell,str("cf[",index,"]")[..]) { return false; }
                return get_conditional(book,target_sheet,sxml,index,out);
            }
            if target_cell == "freeze" { return freeze_node(sxml,path,out); }
            let split = find(target_cell,"/");
            if sheet_equal(if split < 0 { target_cell } else { target_cell[..split] },"autofilter") {
                var filter = AutoFilter { .. };
                if !read_filter(sxml,filter) { return false; }
                let tail = if split < 0 { "" } else { target_cell[split+1..] };
                return get_filter_node(filter,str("/",target_sheet,"/autofilter")[..],tail,depth,out);
            }
            let wanted_row = parse_one_based_index(target_cell,"row[");
            if target_cell.len == 0 || wanted_row > 0 {
                var text: u8[>..] = [];
                let levels = if wanted_row > 0 { depth+1 } else { depth };
                return worksheet_node(book,sl,i,levels,ss_pool[..],ss_offs[..],ss_lens[..],text,out,max(0,wanted_row));
            }
            var c_spans: SheetCellRef[>..] = [];
            if !sheet_cells(sxml,c_spans) { return false; }
            var cval: u8[>..] = [];
            var cref: u8[>..] = [];
            var membership = CellMembership { .. };
            if !read_cell_membership(sxml,membership) { return false; }
            let validation = validation_index(target_cell);
            if validation > 0 {
                if validation > membership.rules.len { return false; }
                let item = membership.rules[validation-1];
                var rule = ValidationRule { .. };
                if !read_validation(sxml[item.start..item.end],rule) { return false; }
                validation_node(target_sheet,validation,rule,out);
                return true;
            }
            let merge = parse_one_based_index(target_cell,"mergeCell[");
            if merge > 0 {
                if merge > membership.merges.len { return false; }
                merge_node(target_sheet,merge,membership.merges[merge-1],out);
                return true;
            }
            var area = CellRect { .. };
            var column: u8[>..] = [];
            if !column_request(target_cell,area,column) && !parse_rect(target_cell,area) { return false; }
            var links = SheetLinks { .. };
            var notes = SheetNotes { .. };
            if !visible_sheet_links(book,spart,links) || !read_sheet_notes(book,spart,notes) { return false; }
            let address = formula::upper_ascii(target_cell);
            let multi = column.len > 0 || find(target_cell,":") >= 0;
            var text: u8[>..] = [];
            var children: u8[>..] = [];
            var count = 0;
            for csp in c_spans {
                let cell = sxml[csp.start..csp.end];
                let r = csp.row;
                let c = csp.col;
                if !contains_cell(area,r,c) { continue; }
                if !extract_cell_value(cell,ss_pool[..],ss_offs[..],ss_lens[..],cval,cref,true) { continue; }
                if cref.len == 0 { col_to_letters(c,cref); format(cref,r+1); }
                var info: u8[>..] = [];
                if !multi || depth > 0 {
                    membership_info(target_sheet,sxml,membership,r,c,info);
                }
                if !multi { return annotated_cell_node(book,spart,cell,target_sheet,cref[..],cval[..],info,links,notes,depth,out); }
                if count > 0 { text.push('\n'); }
                if column.len > 0 { text.append(cval[..]); }
                else { format(text,"/",target_sheet,"/",cref[..],"=",cval[..]); }
                count++;
                if depth > 0 {
                    if children.len > 0 { children.push(','); }
                    if !annotated_cell_node(book,spart,cell,target_sheet,cref[..],cval[..],info,links,notes,depth-1,children) { return false; }
                }
            }
            var info: u8[>..] = [];
            if column.len > 0 {
                format_property(info,"column",column[..]);
                info.push('}');
                append_node_json(out,str("/",target_sheet,"/col[",column[..],"]"),"col","column",text[..],count,children[..],info[..]);
            } else if multi {
                var merged = false;
                for range in membership.merges { if same_rect(area,range) { merged = true; break; } }
                format(info,"{\"merge\":\"",merged,"\",\"normalizedRef\":\"",rect_ref(area,true)[..],"\"}");
                append_node_json(out,str("/",target_sheet,"/",address[..]),"range","range",text[..],count,children[..],info[..]);
            } else {
                membership_info(target_sheet,sxml,membership,area.top,area.left,info);
                if info.len > 0 {
                    var col: u8[>..] = [];
                    col_to_letters(area.left,col);
                    format(info,",\"column\":\"",col[..],"\",\"row\":\"",area.top+1,"\",\"empty\":\"true\"}");
                }
                append_node_json(out,str("/",target_sheet,"/",address[..]),"cell","cell","",0,"",info[..]);
            }
            return true;
        }
        return false;
    }

    if kind == opc::KIND_PRESENTATION {
        var sl = SheetList { .. };
        if !list_slides(book, sl) { return false; }
        if path == "/" { return get_presentation_tree(book,sl,depth,out); }
        if find(path,"/group[") >= 0 || find(path,"/placeholder[") >= 0 || find(path,"/col[") >= 0 || ends_with(path,"/notes") {
            return selected_drawing(book,sl,path,depth,out);
        }
        if find(path,"/chart[") >= 0 || find(path,"/connector[") >= 0 {
            return get_drawing_node(book,sl,path,depth,out);
        }
        if find(path,"/table[") >= 0 { return get_slide_table(book,sl,path,depth,out); }
        if find(path,"/shape[") >= 0 { return get_slide_shape(book,sl,path,depth,out); }
        let sidx = slide_table_ordinal(path,"/slide[");
        if sidx >= 1 && sidx <= sl.items.len {
            var text: u8[>..] = [];
            return slide_tree_node(book,sl,sidx-1,depth,out,text);
        }
        return false;
    }
    return false;
}

// Semantic selector query: supports "paragraph", "table", "sheet", "worksheet", "cell", "slide", "shape".
fn query_json(book: const opc::Book&, selector: const u8[:], limit: i64, out_array: u8[>..]&, total_matches: i64&) -> bool {
    out_array.clear();
    total_matches = 0;
    if !policy::query_limit_ok(limit) { return false; }
    let kind = opc::detect_kind(book);
    if kind == opc::KIND_WORD { return query_word(book,selector,limit,out_array,total_matches); }
    if kind == opc::KIND_PRESENTATION { return query_presentation(book,selector,limit,out_array,total_matches); }
    let family = named_base(selector);
    if kind == opc::KIND_SPREADSHEET {
        var sl = SheetList { .. };
        if !list_sheets(book, sl) { return false; }
        if !valid_sheet_selector(selector) { return false; }
        // Keep direct lookups for standalone metadata queries on large sheets.
        if family.len == selector.len && !contains(selector,',') && !contains(selector,'>') && !contains(selector,':') {
            if named_query(selector) { return query_named_ranges(book,sl,selector,limit,out_array,total_matches); }
            if filter_selector(selector) { return query_filters(book,sl,selector,limit,out_array,total_matches); }
            if sheet_equal(family,"conditionalFormatting") {
                return query_conditional(book,sl,selector[family.len..],limit,out_array,total_matches);
            }
            if table_query(selector) {
                for i in sl.items.len {
                    if !query_table_nodes(book,sheet_part(sl,i),sheet_name(sl,i),selector,limit,out_array,total_matches) { return false; }
                }
                return true;
            }
        }
        return query_workbook(book,sl,selector,limit,out_array,total_matches);
    }
    return false;
}

fn view_issues_json(book: const opc::Book&, out: u8[>..]&) -> bool {
    out.clear();
    let kind = opc::detect_kind(book);
    if kind == opc::KIND_UNKNOWN { return false; }
    format(out, "{\"kind\":\"", opc::kind_name(kind), "\",\"count\":0,\"returned\":0,\"truncated\":false,\"issues\":[]}");
    return true;
}

fn inspect_xml_part(book: const opc::Book&, part: const u8[:], inline_xml: bool, decoded: u8[>..]&, out: u8[>..]&, mcp: bool = false) -> const u8[:] {
    out.clear();
    let clean = opc::normalize_part_key(part);
    if opc::index(book,part) < 0 { return "use.office.package_part_missing"; }
    let data = opc::read(book,part);
    let encoding = xml_dom::xml_encoding(data,decoded);
    if encoding.len == 0 { return "use.office.xml_encoding_invalid"; }
    var root_loc: u8[>..] = [];
    var root_ns: u8[>..] = [];
    if !xml_dom::validate(decoded[..]) || !xml_dom::root_info(decoded[..],root_loc,root_ns) {
        return "use.office.xml_invalid";
    }
    if mcp && !policy::raw_xml_size_ok(data.len) { return "use.office.mcp_raw_result_too_large"; }
    if !mcp && inline_xml && !policy::raw_xml_size_ok(decoded.len) { return "use.office.raw_output_too_large"; }
    let dig = sha256_hex(data);
    if mcp { out.append("{\"part\":"); }
    else { out.append("{\"part\":{\"name\":"); }
    json::format_string(out, str("/",clean));
    format(out,",\"byteLength\":",data.len,",\"sha256\":\"",dig[..],"\",\"encoding\":\"",encoding,"\",\"root\":{\"namespace\":");
    if root_ns.len == 0 { out.append("null"); }
    else { json::format_string(out,root_ns[..]); }
    out.append(",\"localName\":");
    json::format_string(out,root_loc[..]);
    out.push('}');
    if !mcp { out.push('}'); }
    if inline_xml {
        out.append(",\"xml\":");
        json::format_string(out,decoded[..]);
    }
    out.push('}');
    return "";
}

fn raw_part_json(book: const opc::Book&, part: const u8[:], out: u8[>..]&) -> bool {
    var decoded: u8[>..] = [];
    return inspect_xml_part(book,part,true,decoded,out).len == 0;
}
