// Differential formats are shared by worksheet rules. Reuse owned formats by
// value and append new records without ever renumbering existing references.
namespace xlsx_ops;
import std;
import encoding.xml;
import koffice_docx;
import koffice_xml;
import koffice_opc;
import .cell_formats;
import .sheet_io;

const CF_STYLES_INVALID: const u8[:] = "use.office.spreadsheet_styles_invalid";
const CF_STYLES_UNKNOWN: const u8[:] = "use.office.spreadsheet_conditional_format_unknown_styles";

fn cf_dxf_xml(p: const u8[:], rule: const ooxml::ConditionalRule&, out: u8[>..]&) {
    format(out,"<",p,"dxf>");
    if rule.bold >= 0 || rule.font_color.len > 0 {
        format(out,"<",p,"font>");
        if rule.bold >= 0 { format(out,"<",p,"b val=\"",rule.bold,"\"/>"); }
        if rule.font_color.len > 0 { format(out,"<",p,"color rgb=\"FF",rule.font_color[..],"\"/>"); }
        format(out,"</",p,"font>");
    }
    if rule.fill.len > 0 {
        format(out,"<",p,"fill><",p,"patternFill patternType=\"solid\"><",p,"fgColor rgb=\"FF",rule.fill[..],
               "\"/><",p,"bgColor indexed=\"64\"/></",p,"patternFill></",p,"fill>");
    }
    format(out,"</",p,"dxf>");
}

fn cf_dxf_gap(src: const u8[:]) -> bool {
    if trim(src).len == 0 { return true; }
    var parser = xml::parser_new(src);
    loop {
        let t = xml::next_token(parser);
        if t.kind == xml::TOK_EOF { return true; }
        if t.kind == xml::TOK_COMMENT || t.kind == xml::TOK_PI { continue; }
        if t.kind != xml::TOK_TEXT || trim(src[t.data_start..t.data_start+t.data_len]).len > 0 { return false; }
    }
}

fn cf_dxf_records(src: const u8[:], rule: ooxml::ConditionalRule&, styles: u8[>..]&) -> const u8[:] {
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"styleSheet",1,spans) || spans.len != 1 { return CF_STYLES_INVALID; }
    let root = spans[0];
    let sheet = src[root.start..root.end];
    let p = xlsx_io::prefix(sheet);
    if !xml_dom::find_spans_at_depth(src,"dxfs",2,spans) || spans.len > 1 { return CF_STYLES_INVALID; }
    var entry: u8[>..] = [];
    if spans.len == 0 {
        var at = root.inner_end;
        for name in split("tableStyles colors extLst",' ') {
            if !xml_dom::find_spans_at_depth(src,name,2,spans) { return CF_STYLES_INVALID; }
            if spans.len > 0 { at = min(at,spans[0].start); }
        }
        format(entry,"<",p,"dxfs count=\"1\">");
        cf_dxf_xml(p,rule,entry);
        format(entry,"</",p,"dxfs>");
        xlsx_io::insert_child(src,root,at,entry[..],styles);
        rule.dxf_id = 0;
        return "";
    }
    let group = spans[0];
    let collection = src[group.start..group.end];
    let attrs = ooxml::validation_attrs(sheet);
    let scope = ooxml::validation_attrs(collection);
    var root_parser = xml::parser_new(sheet);
    var group_parser = xml::parser_new(collection);
    let ns = ooxml::validation_namespace(sheet,xml::next_token(root_parser));
    if ooxml::validation_namespace(collection,xml::next_token(group_parser),attrs)[..] != ns[..] { return CF_STYLES_UNKNOWN; }
    if !xml_dom::find_spans_at_depth(collection,"dxf",2,spans) { return CF_STYLES_INVALID; }
    var cursor = group.inner_start-group.start;
    for sp,i in spans {
        if !cf_dxf_gap(collection[cursor..sp.start]) { return CF_STYLES_UNKNOWN; }
        cursor = sp.end;
        let dxf = collection[sp.start..sp.end];
        var parser = xml::parser_new(dxf);
        if ooxml::validation_namespace(dxf,xml::next_token(parser),attrs,scope)[..] != ns[..] { return CF_STYLES_UNKNOWN; }
        if rule.dxf_id >= 0 { continue; }
        var old = ooxml::ConditionalRule { .. };
        if !ooxml::read_dxf(dxf,old) { return CF_STYLES_INVALID; }
        if old.mutable && old.fill[..] == rule.fill[..] && old.font_color[..] == rule.font_color[..] && old.bold == rule.bold {
            rule.dxf_id = i;
        }
    }
    if !cf_dxf_gap(collection[cursor..group.inner_end-group.start]) { return CF_STYLES_UNKNOWN; }
    if rule.dxf_id >= 0 { return ""; }
    if spans.len >= 65000 { return "use.office.spreadsheet_conditional_format_dxf_limit"; }
    let prefix = xlsx_io::prefix(collection);
    cf_dxf_xml(prefix,rule,entry);
    if !append_record(src,group,str(prefix,"dxfs")[..],spans.len,entry[..],styles) { return CF_STYLES_INVALID; }
    rule.dxf_id = spans.len;
    return "";
}

fn conditional_dxf(book: opc::Book&, rule: ooxml::ConditionalRule&) -> const u8[:] {
    rule.dxf_id = -1;
    if rule.kind[..] == "dataBar" || rule.kind[..] == "colorScale" || rule.kind[..] == "iconSet" ||
       (rule.bold < 0 && rule.font_color.len == 0 && rule.fill.len == 0) { return ""; }
    var rels: u8[>..] = [];
    var types: u8[>..] = [];
    var styles: u8[>..] = [];
    var defaults: u8[>..] = [];
    if opc::index(book,"xl/styles.xml") < 0 {
        if !add_style_links(book,rels,types) { return CF_STYLES_INVALID; }
        defaults = markup::default_xlsx_styles(native_template::matches(book));
    }
    let src = if defaults.len > 0 { defaults[..] } else { opc::read(book,"xl/styles.xml") };
    let issue = cf_dxf_records(src,rule,styles);
    if issue.len > 0 || styles.len == 0 { return issue; }
    if !xml_dom::validate(styles[..]) { return CF_STYLES_INVALID; }
    if rels.len > 0 && (!xml_dom::validate(rels[..]) || !xml_dom::validate(types[..]) ||
       !opc::set_part(book,"xl/_rels/workbook.xml.rels",rels[..]) ||
       !opc::set_part(book,"[Content_Types].xml",types[..])) { return CF_STYLES_INVALID; }
    if !opc::set_part(book,"xl/styles.xml",styles[..]) { return CF_STYLES_INVALID; }
    return "";
}
