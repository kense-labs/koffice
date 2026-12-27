// Direct cell alignment. Cell formats are shared, so edits clone the source xf.
namespace xlsx_ops;
import std;
import encoding.xml;
import koffice_docx;
import koffice_xml;
import koffice_opc;
import koffice_formula;
import .ops;
import .sheet_io;
import .cell_formats;
import .borders;
import .cell_fonts;
import .delimited;

const VERTICAL: const u8[:] = "top|center|bottom|justify|distributed";
const READING: const u8[:] = "context|ltr|rtl";

struct CellFormat {
    font: docx_format::RunPatch = docx_format::RunPatch { .. },
    centipoints: i64 = 0,
    border: Border = Border { .. },
    number: u8[..1020] = "",
    fill: u8[..6] = "",
    horizontal: u8[..7] = "",
    vertical: u8[..11] = "",
    wrap: i64 = -1,
    shrink: i64 = -1,
    rotation: i64 = -1,
    indent: i64 = -1,
    reading: i64 = -1,
}

fn alignment_options(a: const CellFormat&) -> bool {
    return a.vertical.len > 0 || a.wrap >= 0 || a.shrink >= 0 || a.rotation >= 0 || a.indent >= 0 || a.reading >= 0;
}

fn non_font_options(a: const CellFormat&) -> bool {
    return a.border.active || alignment_options(a) || a.number.len > 0 || a.fill.len > 0;
}

fn cell_options(a: const CellFormat&) -> bool {
    return font_options(a) || non_font_options(a);
}

fn cell_format_option(a: CellFormat&, name: const u8[:], raw: const u8[:]) -> const u8[:] {
    if starts_with(name,"border-") {
        if !border_option(a.border,name,raw) { return "use.cli.invalid_usage"; }
        return "";
    }
    if name == "number-format" {
        if !number_code(raw,a.number) { return "use.office.number_format_invalid"; }
        return "";
    }
    let v = formula::lower_ascii(raw);
    if name == "fill" {
        if v[..] == "none" { a.fill.append("none"); }
        else if !xml_dom::parse_rgb(raw,a.fill) { return "use.cli.invalid_usage"; }
        return "";
    }
    let invalid = "use.cli.invalid_usage";
    if name == "align" || name == "vertical-align" || name == "reading-order" {
        let choices = if name == "align" { docx_format::ALIGNMENTS } else if name == "vertical-align" { VERTICAL } else { READING };
        for item,i in split(choices,'|') {
            if item != v[..] { continue; }
            if name == "align" { a.horizontal.append(item); }
            else if name == "vertical-align" { a.vertical.append(item); }
            else { a.reading = i; }
            return "";
        }
        return invalid;
    }
    if name == "wrap-text" || name == "shrink-to-fit" {
        if v[..] != "true" && v[..] != "false" { return invalid; }
        let bit = if v[..] == "true" { 1 } else { 0 };
        if name == "wrap-text" { a.wrap = bit; } else { a.shrink = bit; }
        return "";
    }
    let n,ok = parse_int(raw);
    if !ok || n < 0 { return invalid; }
    if name == "text-rotation" {
        if n > 180 && n != 255 { return "use.office.text_rotation_invalid"; }
        a.rotation = n;
    } else if name == "indent" && n <= 255 { a.indent = n; }
    else { return invalid; }
    return "";
}

fn alignment_xml(old: const u8[:], patch: const CellFormat&, out: u8[>..]&) -> bool {
    out.append("<alignment");
    if old.len > 0 {
        var parser = xml::parser_new(old);
        let t = xml::next_token(parser);
        if old[t.name_start..t.name_start+t.name_len] != "alignment" { return false; }
        let attrs = old[t.data_start..t.data_start+t.data_len];
        var key: u8[>..] = [];
        var val: u8[>..] = [];
        var pos = 0;
        loop {
            let before = pos;
            if !xml::next_attr(attrs,pos,key,val) { if pos != attrs.len { return false; } break; }
            let k = key[..];
            if (k == "horizontal" && patch.horizontal.len > 0) || (k == "vertical" && patch.vertical.len > 0) ||
               (k == "wrapText" && patch.wrap >= 0) || (k == "shrinkToFit" && patch.shrink >= 0) ||
               (k == "indent" && patch.indent >= 0) || (k == "textRotation" && patch.rotation >= 0) ||
               (k == "readingOrder" && patch.reading >= 0) { continue; }
            out.push(' ');
            out.append(trim(attrs[before..pos]));
        }
    }
    if patch.horizontal.len > 0 { format(out," horizontal=\"",patch.horizontal[..],"\""); }
    if patch.vertical.len > 0 { format(out," vertical=\"",patch.vertical[..],"\""); }
    if patch.wrap >= 0 { format(out," wrapText=\"",patch.wrap,"\""); }
    if patch.shrink >= 0 { format(out," shrinkToFit=\"",patch.shrink,"\""); }
    if patch.rotation >= 0 { format(out," textRotation=\"",patch.rotation,"\""); }
    if patch.indent >= 0 { format(out," indent=\"",patch.indent,"\""); }
    if patch.reading > 0 { format(out," readingOrder=\"",patch.reading,"\""); }
    out.append("/>");
    return true;
}

fn update_style_attr(tag: u8[>..]&, key: const u8[:], n: i64) -> bool {
    var result: u8[>..] = [];
    if !style_attr(tag[..],key,n,result) { return false; }
    tag.clear();
    tag.append(result[..]);
    return true;
}

fn cell_xf(src: const u8[:], base: i64, patch: const CellFormat&, number: i64, fill: i64, border: i64, font: i64, out: u8[>..]&, ordered: bool = false) -> i64 {
    var groups: xml_dom::Span[>..] = [];
    var styles: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"cellXfs",2,groups) || groups.len != 1 { return -1; }
    let g = groups[0];
    let list = src[g.start..g.end];
    if !starts_with(list,"<cellXfs") || !xml_dom::find_spans_at_depth(list,"xf",2,styles) ||
       base < 0 || base >= styles.len { return -1; }
    let xf = styles[base];
    let old = list[xf.start..xf.end];
    if !starts_with(old,"<xf") { return -1; }
    var candidate = str(list[xf.start..xf.inner_start]);
    if number >= 0 && (!update_style_attr(candidate,"numFmtId",number) || !update_style_attr(candidate,"applyNumberFormat",1)) { return -1; }
    if fill >= 0 && (!update_style_attr(candidate,"fillId",fill) || !update_style_attr(candidate,"applyFill",1)) { return -1; }
    if font >= 0 && (!update_style_attr(candidate,"fontId",font) || !update_style_attr(candidate,"applyFont",1)) { return -1; }
    if border >= 0 && (!update_style_attr(candidate,"borderId",border) || !update_style_attr(candidate,"applyBorder",1)) { return -1; }
    if patch.horizontal.len == 0 && !alignment_options(patch) {
        candidate.append(list[xf.inner_start..xf.end]);
    } else {
        var children: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(old,"alignment",2,children) || children.len > 1 { return -1; }
        let empty = xf.inner_start == xf.end;
        if !update_style_attr(candidate,"applyAlignment",1) { return -1; }
        if empty {
            candidate.resize(candidate.len-2,0);
            candidate.push('>');
        }
        let start = if children.len == 0 { xf.inner_start-xf.start } else { children[0].start };
        let end = if children.len == 0 { start } else { children[0].end };
        candidate.append(old[xf.inner_start-xf.start..start]);
        if !alignment_xml(old[start..end],patch,candidate) { return -1; }
        if empty { candidate.append("</xf>"); } else { candidate.append(old[end..]); }
    }
    if ordered { xlsx_io::ordered_attributes(candidate); }
    for span,i in styles {
        if list[span.start..span.end] == candidate[..] { return i; }
    }
    if !append_record(src,g,"cellXfs",styles.len,candidate[..],out) { return -1; }
    return styles.len;
}

fn derive_format(source: const u8[:], original: i64, patch: const CellFormat&, styles: u8[>..]&, ordered: bool = false) -> i64 {
    var numbers: u8[>..] = [];
    var fills: u8[>..] = [];
    var number = -1;
    var fill = -1;
    if patch.number.len > 0 {
        number = number_id(source,patch.number[..],numbers);
        if number < 0 { return -1; }
    }
    let numbered = if numbers.len > 0 { numbers[..] } else { source };
    if patch.fill.len > 0 {
        fill = fill_id(numbered,patch.fill[..],fills);
        if fill < 0 { return -1; }
    }
    let painted = if fills.len > 0 { fills[..] } else { numbered };
    var borders: u8[>..] = [];
    var border = -1;
    if patch.border.active {
        border = border_id(painted,original,patch.border,borders);
        if border < 0 { return -1; }
    }
    let decorated = if borders.len > 0 { borders[..] } else { painted };
    var fonts: u8[>..] = [];
    var font = -1;
    if font_options(patch) {
        font = font_id(decorated,original,patch,fonts);
        if font < 0 { return -1; }
    }
    let formatted = if fonts.len > 0 { fonts[..] } else { decorated };
    let index = cell_xf(formatted,original,patch,number,fill,border,font,styles,ordered);
    if styles.len == 0 && (numbers.len > 0 || fills.len > 0 || borders.len > 0 || fonts.len > 0) { styles.append(formatted); }
    return index;
}

// A newly materialized c/@s hides its row and column defaults. Derive from
// those defaults only for coordinates without a direct style (including
// explicit s="0"). Distinct intersecting defaults cannot safely be combined.
fn inherit_cell_formats(sheet: const u8[:], area: ooxml::CellRect, table: ImportTable&) -> bool {
    if find(sheet,"customFormat") < 0 && find(sheet,"style") < 0 { return true; }
    var rows: i64[>..] = [];
    var cols: i64[>..] = [];
    rows.resize(area.bottom-area.top+1,-1);
    cols.resize(table.width,-1);
    var parser = xml::parser_new(sheet);
    var nest = xml_dom::Nest { .. };
    var in_rows = false;
    var in_cols = false;
    var row = 0;
    loop {
        let depth = nest.names.len;
        let tok = xml::next_token(parser);
        if !xml_dom::step_nest(nest,sheet,tok) { return false; }
        if tok.kind == xml::TOK_EOF { break; }
        if tok.kind != xml::TOK_START_ELEM && tok.kind != xml::TOK_SELF_CLOSE { continue; }
        if depth != 1 && depth != 2 { continue; }
        let name = xml_dom::local_name(sheet[tok.name_start..tok.name_start+tok.name_len]);
        if depth == 1 {
            in_rows = name == "sheetData" && ooxml_edit::sheet_element(sheet,tok,nest.names[..1],"");
            in_cols = name == "cols" && ooxml_edit::sheet_element(sheet,tok,nest.names[..1],"");
            continue;
        }
        let attrs = sheet[tok.data_start..tok.data_start+tok.data_len];
        if in_rows && name == "row" && ooxml_edit::sheet_element(sheet,tok,nest.names[..2],"") {
            row = ooxml::table_unsigned(attrs,"r",row+1);
            if row <= area.top || row > area.bottom+1 { continue; }
            let custom = xml_dom::get_attr(attrs,"customFormat");
            if custom[..] != "1" && custom[..] != "true" { continue; }
            let index = ooxml::table_unsigned(attrs,"s",0);
            rows[row-area.top-1] = if index < 0 { -2 } else { index };
        } else if in_cols && name == "col" && ooxml_edit::sheet_element(sheet,tok,nest.names[..2],"") {
            let low = ooxml::table_unsigned(attrs,"min",0);
            let high = ooxml::table_unsigned(attrs,"max",0);
            if low < 1 || low > area.right+1 || high < low || high <= area.left { continue; }
            let index = ooxml::table_unsigned(attrs,"style",0);
            if index == 0 { continue; }
            for col in max(area.left,low-1)..min(area.right+1,high) {
                let old = cols[col-area.left];
                cols[col-area.left] = if index < 0 || (old != -1 && old != index) { -2 } else { index };
            }
        }
    }
    for i in table.fields.len {
        if table.fields[i].style >= 0 { continue; }
        let r = rows[i/table.width];
        let c = cols[i%table.width];
        if r < -1 || c < -1 || (r >= 0 && c >= 0 && r != c) { return false; }
        table.fields[i].style = max(r,c);
    }
    return true;
}

// Resolve each original style once, even when a large rectangle shares a style.
fn prepare_formats(book: opc::Book&, part: const u8[:], area: ooxml::CellRect, patch: const CellFormat&, table: ImportTable&) -> bool {
    let sheet = opc::read(book,part);
    var cells: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(sheet,"c",4,cells) { return false; }
    for sp in cells {
        let item = sheet[sp.start..sp.end];
        let r,c,ok = formula::parse_a1(xlsx_io::attr(item,"r")[..]);
        if !ok || !ooxml::contains_cell(area,r,c) { continue; }
        let s = xlsx_io::attr(item,"s");
        if s.len == 0 { continue; }
        let n,valid = parse_int(s[..]);
        if !valid || n < 0 || n >= 65535 { return false; }
        table.fields[(r-area.top)*table.width+c-area.left].style = n;
    }
    if !inherit_cell_formats(sheet,area,table) { return false; }
    var max_style = 0;
    for field in table.fields { max_style = max(max_style,field.style); }
    if max_style >= 65535 { return false; }
    var styles: u8[>..] = [];
    var rels: u8[>..] = [];
    var types: u8[>..] = [];
    let native = native_template::matches(book);
    // Match the shared date XF emitted by CSV/TSV imports on either template.
    table.ordered_style = native || (patch.number[..] == "yyyy-mm-dd" && !patch.border.active &&
        !font_options(patch) && patch.fill.len == 0 && !alignment_options(patch) && patch.horizontal.len == 0);
    if opc::index(book,"xl/styles.xml") < 0 {
        if !add_style_links(book,rels,types) { return false; }
        styles = markup::default_xlsx_styles(native);
    } else { styles.append(opc::read(book,"xl/styles.xml")); }
    var groups: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(styles[..],"cellXfs",2,groups) || groups.len != 1 { return false; }
    let group = groups[0];
    if !xml_dom::find_spans_at_depth(styles[group.start..group.end],"xf",2,groups) || max_style >= groups.len { return false; }
    var mapped: i64[>..] = [];
    mapped.resize(max_style+1,-1);
    for i in table.fields.len {
        let base = max(0,table.fields[i].style);
        if mapped[base] < 0 {
            var next: u8[>..] = [];
            let index = derive_format(styles[..],base,patch,next,table.ordered_style);
            if index < 0 || next.len > opc::MAX_INFLATED { return false; }
            mapped[base] = index;
            if next.len > 0 { styles.clear(); styles.append(next[..]); }
        }
        table.fields[i].style = mapped[base];
    }
    if !xml_dom::validate(styles[..]) { return false; }
    if rels.len > 0 && (!xml_dom::validate(rels[..]) || !xml_dom::validate(types[..]) ||
       !opc::set_part(book,"xl/_rels/workbook.xml.rels",rels[..]) ||
       !opc::set_part(book,"[Content_Types].xml",types[..])) { return false; }
    if styles[..] == opc::read(book,"xl/styles.xml") { return true; }
    return opc::set_part(book,"xl/styles.xml",styles[..]);
}
