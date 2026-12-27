// Project Office content into a searchable reading order. Avoid resolving
// external objects and avoid materializing empty ranges on sparse sheets.
namespace writer;
import std;
import encoding.xml;
import koffice_opc;
import koffice_xml;
import .semantic;
import .annotated_xml;

fn pdf_paragraph(src: const u8[:], text: u8[>..]&) -> bool {
    var parser = xml::parser_new(src);
    var in_text = false;
    var paragraph = false;
    loop {
        let t = xml::next_token(parser);
        if t.kind == xml::TOK_ERR { return false; }
        if t.kind == xml::TOK_EOF { return true; }
        if t.kind == xml::TOK_END_ELEM { in_text = false; continue; }
        if t.kind == xml::TOK_TEXT && in_text {
            if !xml::unescape(src[t.data_start..t.data_start+t.data_len],text) { return false; }
        } else if t.kind == xml::TOK_CDATA && in_text { text.append(src[t.data_start..t.data_start+t.data_len]); }
        if t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE { continue; }
        let tag = xml_dom::local_name(src[t.name_start..t.name_start+t.name_len]);
        in_text = t.kind == xml::TOK_START_ELEM && tag == "t";
        if tag == "p" {
            if paragraph { text.append(" / "); }
            paragraph = true;
        }
        if tag == "tab" { text.append("    "); }
        if tag == "cr" { text.push('\n'); }
        if tag == "br" || tag == "pageBreakBefore" {
            let fragment = src[xml_dom::find_tag_open(src,0,t.name_start)..parser.pos];
            if tag == "br" {
                let typ = ooxml::view_attr(fragment,"type");
                text.push(if typ[..] == "page" { 12 } else { 10 });
            } else {
                let flag = ooxml::view_attr(fragment,"val");
                if flag[..] != "0" && flag[..] != "false" && flag[..] != "off" { text.push(12); }
            }
        }
        if tag == "noBreakHyphen" { text.append("‑"); }
    }
}

recursive fn pdf_blocks(src: const u8[:], d: WriterDocument&, depth: i64) -> bool {
    if depth > 32 { return false; }
    var cursor = ooxml::view_cursor(src);
    loop {
        let item = ooxml::view_next(cursor);
        if item.len == 0 { break; }
        let tag = ooxml::view_tag(item);
        if tag == "p" {
            var text: u8[>..] = [];
            if !pdf_paragraph(item,text) { return false; }
            add_paragraph(d,text[..],24);
        } else if tag == "tr" {
            var text: u8[>..] = [];
            var cells: xml_dom::Span[>..] = [];
            if !xml_dom::find_spans_at_depth(item,"tc",2,cells) { return false; }
            for cell,i in cells {
                if i > 0 { text.append(" | "); }
                if !pdf_paragraph(item[cell.start..cell.end],text) { return false; }
            }
            add_table_block(d,text[..],36,0);
        } else if tag == "tbl" || tag == "sdt" || tag == "sdtContent" || tag == "spTree" ||
                  tag == "grpSp" || tag == "sp" || tag == "txBody" || tag == "graphicFrame" ||
                  tag == "graphic" || tag == "graphicData" || tag == "cxnSp" {
            if !pdf_blocks(item,d,depth+1) { return false; }
        }
        if d.text_pool.len > 16777216 || d.blocks.len > 262144 { return false; }
    }
    return true;
}

fn pdf_document(book: const opc::Book&, d: WriterDocument&) -> bool {
    let kind = opc::detect_kind(book);
    if kind == opc::KIND_WORD {
        let src = opc::read(book,"word/document.xml");
        if !xml_dom::validate(src) { return false; }
        let body = ooxml::view_first(src,"body");
        return body.len > 0 && pdf_blocks(body,d,0);
    }
    var units = ooxml::SheetList { .. };
    var strings: u8[>..] = [];
    var offsets: i64[>..] = [];
    var lengths: i64[>..] = [];
    if kind == opc::KIND_PRESENTATION {
        d.section = section_from_preset(PAGE_A4,ORIENT_LANDSCAPE);
        if !ooxml::list_slides(book,units) { return false; }
    } else if kind == opc::KIND_SPREADSHEET {
        if !ooxml::list_sheets(book,units) { return false; }
        ooxml::parse_shared_strings(book,strings,offsets,lengths);
    } else { return false; }
    var value: u8[>..] = [];
    var address: u8[>..] = [];
    var row: u8[>..] = [];
    for i in units.items.len {
        let src = opc::read(book,ooxml::sheet_part(units,i));
        if !xml_dom::validate(src) { return false; }
        if i > 0 { add_page_break(d); }
        if kind == opc::KIND_PRESENTATION {
            add_heading(d,1,str("Slide ",i+1));
            let slide = ooxml::view_first(src,"cSld");
            if slide.len == 0 || !pdf_blocks(slide,d,0) { return false; }
            continue;
        }
        add_heading(d,1,ooxml::sheet_name(units,i));
        var cells: ooxml::SheetCellRef[>..] = [];
        if !ooxml::sheet_cells(src,cells) { return false; }
        var previous = -1;
        row.clear();
        for node in cells {
            let cell = src[node.start..node.end];
            if !ooxml::extract_cell_value(cell,strings[..],offsets[..],lengths[..],value,address,true) { return false; }
            if value.len == 0 {
                if ooxml::view_first(cell,"v").len > 0 { continue; }
                var spans: xml_dom::Span[>..] = [];
                if !xml_dom::find_spans_at_depth(cell,"f",2,spans) { return false; }
                if spans.len == 0 { continue; }
                value.push('=');
                if spans.len != 1 || !xml::unescape(cell[spans[0].inner_start..spans[0].inner_end],value) { return false; }
            }
            if node.row != previous && row.len > 0 { add_table_block(d,row[..],36,0); row.clear(); }
            if row.len > 0 { row.append(" | "); }
            if address.len == 0 { ooxml::col_to_letters(node.col,address); format(address,node.row+1); }
            format(row,address[..],": ",value[..]);
            previous = node.row;
            if d.text_pool.len + row.len > 16777216 || d.blocks.len > 262144 { return false; }
        }
        if row.len > 0 { add_table_block(d,row[..],36,0); }
    }
    return true;
}
