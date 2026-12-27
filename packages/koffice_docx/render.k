// Standalone semantic previews. Only document text, locations and unit labels
// enter the output. Relationships and embedded objects are never dereferenced.
namespace ooxml;
import std;
import json;
import encoding.xml;
import koffice_grapheme;
import koffice_opc;
import koffice_xml;
import .semantic;

const RENDER_LIMIT: i64 = 16777216;
const RENDER_LARGE: const u8[:] = "use.office.render_output_too_large";
const RENDER_INVALID: const u8[:] = "use.office.view_failed";

root struct Preview {
    svg: bool = false,
    body: u8[>..] = [],
    units: i64 = 0,
    y: i64 = 24,
    offsets: i64[>..] = [],
}

fn preview_text(view: Preview&, path: const u8[:], text: const u8[:], heading: bool = false) -> bool {
    if view.body.len + text.len > RENDER_LIMIT { return false; }
    if !view.svg {
        let tag = if heading { "h2" } else { "p" };
        format(view.body,"<",tag," data-path=\"");
        xml::escape_attr(path,view.body);
        view.body.append("\">");
        xml::escape_text(text,view.body);
        format(view.body,"</",tag,">");
        return view.body.len <= RENDER_LIMIT;
    }
    if heading { view.y += 16; }
    view.body.append("<g data-path=\"");
    xml::escape_attr(path,view.body);
    view.body.append(if heading { "\" fill=\"#174c63\" font-size=\"21\" font-weight=\"600\">" } else { "\">" });
    grapheme::offsets(text,view.offsets);
    var start = 0;
    var width = 0;
    for pos,i in view.offsets {
        let last = i+1 == view.offsets.len;
        let newline = !last && (text[pos] == '\n' || text[pos] == '\r');
        if last || newline || width >= (if heading { 60 } else { 78 }) {
            view.y += if heading { 32 } else { 24 };
            format(view.body,"<text x=\"36\" y=\"",view.y,"\">");
            xml::escape_text(text[start..pos],view.body);
            view.body.append("</text>");
            if view.body.len > RENDER_LIMIT { return false; }
            if last { break; }
            start = if newline { view.offsets[i+1] } else { pos };
            width = 0;
        }
        if !newline { width += if text[pos] < 128 { 1 } else { 2 }; }
    }
    view.body.append("</g>");
    return view.body.len <= RENDER_LIMIT;
}

fn preview_word(src: const u8[:], view: Preview&) -> const u8[:] {
    var paragraphs: xml_dom::Span[>..] = [];
    var tables: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"p",3,paragraphs) ||
       !xml_dom::find_spans_at_depth(src,"tbl",3,tables) { return RENDER_INVALID; }
    view.units = 1;
    var p = 0;
    var t = 0;
    var value: u8[>..] = [];
    while p < paragraphs.len || t < tables.len {
        if p < paragraphs.len && (t == tables.len || paragraphs[p].start < tables[t].start) {
            let span = paragraphs[p];
            p++;
            if !xml_dom::extract_t_text(src[span.start..span.end],value) { return RENDER_INVALID; }
            if !preview_text(view,str("/body/p[",p,"]"),value[..]) { return RENDER_LARGE; }
            continue;
        }
        let span = tables[t];
        t++;
        let table = src[span.start..span.end];
        var rows: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(table,"tr",2,rows) { return RENDER_INVALID; }
        for row,i in rows {
            let data = table[row.start..row.end];
            var cells: xml_dom::Span[>..] = [];
            if !xml_dom::find_spans_at_depth(data,"tc",2,cells) { return RENDER_INVALID; }
            var line: u8[>..] = [];
            for cell,c in cells {
                if !xml_dom::extract_t_text(data[cell.start..cell.end],value) { return RENDER_INVALID; }
                if c > 0 { line.append("   |   "); }
                line.append(value[..]);
            }
            if !preview_text(view,str("/body/tbl[",t,"]/tr[",i+1,"]"),line[..]) { return RENDER_LARGE; }
        }
    }
    return "";
}

fn preview_sheet(book: const opc::Book&, view: Preview&) -> const u8[:] {
    var sheets = SheetList { .. };
    if !list_sheets(book,sheets) { return RENDER_INVALID; }
    view.units = sheets.items.len;
    var strings: u8[>..] = [];
    var offsets: i64[>..] = [];
    var lengths: i64[>..] = [];
    parse_shared_strings(book,strings,offsets,lengths);
    for i in sheets.items.len {
        let name = sheet_name(sheets,i);
        let src = opc::read(book,sheet_part(sheets,i));
        if !preview_text(view,str("/",name),name,true) { return RENDER_LARGE; }
        // Iterate actual cells. The last used coordinate can be XFD1048576.
        var cells: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(src,"c",4,cells) { return RENDER_INVALID; }
        var addr: u8[>..] = [];
        var value: u8[>..] = [];
        for span in cells {
            let cell = src[span.start..span.end];
            if !extract_cell_value(cell,strings[..],offsets[..],lengths[..],value,addr,true) { return RENDER_INVALID; }
            if value.len == 0 {
                var expr: xml_dom::Span[>..] = [];
                if !xml_dom::find_spans_at_depth(cell,"f",2,expr) { return RENDER_INVALID; }
                if expr.len == 1 {
                    value.push('=');
                    if !xml::unescape(cell[expr[0].inner_start..expr[0].inner_end],value) { return RENDER_INVALID; }
                }
            }
            if !preview_text(view,str("/",name,"/",addr[..]),str(addr[..],"    ",value[..])) { return RENDER_LARGE; }
        }
    }
    return "";
}

fn preview_deck(book: const opc::Book&, view: Preview&) -> const u8[:] {
    var slides = SheetList { .. };
    if !list_slides(book,slides) { return RENDER_INVALID; }
    view.units = slides.items.len;
    for i in slides.items.len {
        let path = str("/slide[",i+1,"]");
        if !preview_text(view,path[..],str("Slide ",i+1),true) { return RENDER_LARGE; }
        let src = opc::read(book,sheet_part(slides,i));
        var text: u8[>..] = [];
        if !xml_dom::extract_t_text(src,text) { return RENDER_INVALID; }
        if !preview_text(view,path[..],text[..]) { return RENDER_LARGE; }
    }
    return "";
}

fn render_document(book: const opc::Book&, mode: const u8[:], dest: const u8[:],
                   content: u8[>..]&, out: u8[>..]&) -> const u8[:] {
    content.clear();
    out.clear();
    let kind = opc::detect_kind(book);
    let label = opc::kind_name(kind);
    var view = Preview { svg: mode == "svg", .. };
    let error = if kind == opc::KIND_WORD { preview_word(opc::read(book,"word/document.xml"),view) }
                else if kind == opc::KIND_SPREADSHEET { preview_sheet(book,view) }
                else if kind == opc::KIND_PRESENTATION { preview_deck(book,view) }
                else { RENDER_INVALID };
    if error.len > 0 { return error; }
    if view.svg {
        let height = view.y + 40;
        format(content,"<?xml version=\"1.0\" encoding=\"UTF-8\"?><svg xmlns=\"http://www.w3.org/2000/svg\" data-document-kind=\"",label,
               "\" width=\"1000\" height=\"",height,"\" viewBox=\"0 0 1000 ",height,"\"><rect width=\"100%\" height=\"100%\" fill=\"#fff\"/>",
               "<g font-family=\"sans-serif\" font-size=\"16\" fill=\"#192f3b\" xml:space=\"preserve\">",view.body[..],"</g></svg>");
    } else {
        content.append("""<!doctype html><html><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'"><meta name="viewport" content="width=device-width,initial-scale=1"><title>KOffice</title><style>body{background:#f1f4f5;color:#192f3b;font:16px/1.55 system-ui,sans-serif}main{max-width:54rem;margin:2rem auto;background:white;padding:2rem 5%;overflow-wrap:anywhere}p,h2{white-space:pre-wrap}h2{color:#174c63;border-bottom:1px solid #dce4e8}p{min-height:1.55em;margin:.4rem 0}</style></head><body>""");
        format(content,"<main data-document-kind=\"",label,"\">",view.body[..],"</main></body></html>");
    }
    if content.len > RENDER_LIMIT { return RENDER_LARGE; }
    let mime = if view.svg { "image/svg+xml" } else { "text/html; charset=utf-8" };
    let digest = sha256_hex(content[..]);
    format(out,"{\"kind\":\"",label,"\",\"format\":\"",mode,"\",\"mediaType\":\"",mime,"\",\"unitCount\":",view.units,
           ",\"byteLength\":",content.len,",\"sha256\":\"",digest[..],"\",");
    if dest.len > 0 {
        out.append("\"outputPath\":");
        json::format_string(out,dest);
    } else {
        out.append("\"content\":");
        json::format_string(out,content[..]);
    }
    out.push('}');
    return "";
}

fn view_html_json(book: const opc::Book&, out: u8[>..]&) -> bool {
    var content: u8[>..] = [];
    return render_document(book,"html","",content,out).len == 0;
}

fn view_svg_json(book: const opc::Book&, out: u8[>..]&) -> bool {
    var content: u8[>..] = [];
    return render_document(book,"svg","",content,out).len == 0;
}
