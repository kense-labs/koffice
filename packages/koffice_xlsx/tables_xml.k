// Preserve extension elements and namespace bindings outside the edited records.
namespace xlsx_ops;
import std;
import encoding.xml;
import koffice_docx;
import koffice_xml;
import koffice_opc;
import .ops;
import .filters;
import .sheet_io;
import .delimited;
import .validation;

const TABLE_MAIN: const u8[:] = "http://schemas.openxmlformats.org/spreadsheetml/2006/main";
const TABLE_STRICT: const u8[:] = "http://purl.oclc.org/ooxml/spreadsheetml/main";

fn table_strict(book: const opc::Book&) -> bool {
    var name: u8[>..] = [];
    var ns: u8[>..] = [];
    return xml_dom::root_info(opc::read(book,"xl/workbook.xml"),name,ns) && ns[..] == TABLE_STRICT;
}

fn table_bit(flag: bool) -> const u8[:] {
    return if flag { "1" } else { "0" };
}

fn table_columns_xml(table: const ooxml::Table&, p: const u8[:], out: u8[>..]&) {
    format(out,"<",p,"tableColumns count=\"",table.columns.len,"\">");
    for i in table.columns.len {
        format(out,"<",p,"tableColumn id=\"",i+1,"\"");
        validation_attr(out,"name",ooxml::table_column(table,i));
        out.append("/>");
    }
    format(out,"</",p,"tableColumns>");
}

fn table_style_xml(table: const ooxml::Table&, p: const u8[:], old: const u8[:], out: u8[>..]&) -> bool {
    let keys = " name showFirstColumn showLastColumn showRowStripes showColumnStripes ";
    if table.style.len == 0 {
        if old.len == 0 { return true; }
        var parser = xml::parser_new(old);
        let t = xml::next_token(parser);
        var pos = 0;
        var key: u8[>..] = [];
        var val: u8[>..] = [];
        let attrs = old[t.data_start..t.data_start+t.data_len];
        while xml::next_attr(attrs,pos,key,val) {
            if find(keys,str(" ",key[..]," ")[..]) < 0 { return false; }
        }
        return t.kind == xml::TOK_SELF_CLOSE || trim(old[parser.pos..rfind(old,"</")]).len == 0;
    }
    format(out,"<",p,"tableStyleInfo");
    validation_attr(out,"name",table.style[..]);
    validation_attr(out,"showColumnStripes",table_bit(table.show_column_stripes));
    validation_attr(out,"showFirstColumn",table_bit(table.show_first_column));
    validation_attr(out,"showLastColumn",table_bit(table.show_last_column));
    validation_attr(out,"showRowStripes",table_bit(table.show_row_stripes));
    if old.len > 0 {
        copy_import_attrs(old,keys,out);
        var parser = xml::parser_new(old);
        let t = xml::next_token(parser);
        if t.kind == xml::TOK_START_ELEM { out.append(old[parser.pos-1..]); return true; }
    }
    out.append("/>");
    return true;
}

// A same-local-name child in a different namespace is an opaque extension.
fn table_child(src: const u8[:], root: xml_dom::Span, tag: const u8[:], target: xml_dom::Span&) -> bool {
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,tag,2,spans) { return false; }
    if spans.len == 0 { return true; }
    let body = src[root.start..root.end];
    var parser = xml::parser_new(body);
    let t = xml::next_token(parser);
    let attrs = body[t.data_start..t.data_start+t.data_len];
    let ns = ooxml::validation_namespace(body,t);
    for sp in spans {
        let child = src[sp.start..sp.end];
        var read = xml::parser_new(child);
        let item = xml::next_token(read);
        if ooxml::validation_namespace(child,item,attrs)[..] != ns[..] { continue; }
        if target.end != 0 { return false; }
        target = sp;
    }
    return true;
}

fn table_xml(src: const u8[:], table: const ooxml::Table&, criteria: const ooxml::AutoFilter&, strict: bool, out: u8[>..]&) -> const u8[:] {
    var root = xml_dom::Span { .. };
    if src.len > 0 {
        var spans: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(src,"table",1,spans) || spans.len != 1 { return TABLE_INVALID; }
        root = spans[0];
        out.append(src[..root.start]);
    } else { out.append(opc::XML); }
    let old = src[root.start..root.end];
    let p = if src.len > 0 { xlsx_io::prefix(old) } else { "" };
    format(out,"<",p,"table");
    validation_attr(out,"displayName",table.display_name[..]);
    validation_attr(out,"headerRowCount",table_bit(table.header_row));
    if src.len == 0 { validation_attr(out,"id",str(table.id)[..]); }
    validation_attr(out,"name",table.name[..]);
    validation_attr(out,"ref",table.refs[..]);
    validation_attr(out,"totalsRowCount",table_bit(table.totals_row));
    validation_attr(out,"totalsRowShown",table_bit(table.totals_row));
    if src.len == 0 {
        validation_attr(out,"xmlns",if strict { TABLE_STRICT } else { TABLE_MAIN });
        out.push('>');
        if table.header_row { filter_xml(criteria,p,out); }
        table_columns_xml(table,p,out);
        if !table_style_xml(table,p,"",out) { return TABLE_INVALID; }
        out.append("</table>");
        return "";
    }
    copy_import_attrs(old," name displayName ref headerRowCount totalsRowCount totalsRowShown ",out);
    out.push('>');
    xlsx_io::ordered_attributes(out,root.start);
    var filter = xml_dom::Span { .. };
    var columns = xml_dom::Span { .. };
    var style = xml_dom::Span { .. };
    var ext = xml_dom::Span { .. };
    if !table_child(src,root,"autoFilter",filter) || !table_child(src,root,"tableColumns",columns) ||
       !table_child(src,root,"tableStyleInfo",style) || !table_child(src,root,"extLst",ext) ||
       columns.end == 0 || filter.end > columns.start { return TABLE_INVALID; }
    if filter.end == 0 { filter.start = columns.start; filter.end = columns.start; }
    if style.end == 0 {
        style.start = if ext.end > 0 { ext.start } else { root.inner_end };
        style.end = style.start;
    }
    if style.start < columns.end { return TABLE_INVALID; }
    out.append(src[root.inner_start..filter.start]);
    if table.header_row { filter_xml(criteria,p,out); }
    out.append(src[filter.end..columns.start]);
    table_columns_xml(table,p,out);
    out.append(src[columns.end..style.start]);
    let old_style = src[style.start..style.end];
    let style_prefix = if old_style.len > 0 { xlsx_io::prefix(old_style) } else { p };
    if !table_style_xml(table,style_prefix,old_style,out) { return TABLE_UNKNOWN; }
    out.append(src[style.end..]);
    return "";
}
