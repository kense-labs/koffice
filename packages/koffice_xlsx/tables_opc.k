// An OOXML table has one owning worksheet relationship. Its worksheet index,
// relationship ID, package part number and workbook table ID are independent.
namespace xlsx_ops;
import std;
import encoding.xml;
import koffice_docx;
import koffice_opc;
import koffice_xml;
import .tables_xml;
import .sheet_io;
import .cell_formats;

const TABLE_CONTENT: const u8[:] = "application/vnd.openxmlformats-officedocument.spreadsheetml.table+xml";

fn table_relationships_valid(book: const opc::Book&, edit: const TableEdit&) -> bool {
    let owned = ooxml::table_rel_part(edit.table_part[..]);
    let expected = ooxml::table_rel_part(edit.part[..]);
    var seen = false;
    var links: xml_dom::Span[>..] = [];
    for part,i in book.parts {
        if part.deleted { continue; }
        let key = opc::name(book,i);
        if !ends_with(key,".rels") { continue; }
        let slash = rfind(key,"/");
        if slash < 5 || key[slash-5..slash] != "_rels" { continue; }
        let src = opc::read(book,key);
        if !xml_dom::find_spans_at_depth(src,"Relationship",2,links) { return false; }
        if key == owned[..] && links.len > 0 { return false; }
        let source = str(key[..slash-5],key[slash+1..key.len-5]);
        for sp in links {
            let link = src[sp.start..sp.end];
            if xlsx_io::attr(link,"TargetMode")[..] == "External" { continue; }
            let target = xlsx_io::attr(link,"Target");
            let fragment = find(target[..],"#");
            let path = if fragment < 0 { target[..] } else { target[..fragment] };
            let resolved = ooxml::table_rel_target(source[..],path);
            if resolved[..] != edit.table_part[..] { continue; }
            if seen || key != expected[..] || xlsx_io::attr(link,"Id")[..] != edit.rid[..] { return false; }
            seen = true;
        }
    }
    return seen;
}

fn table_target_path(source: const u8[:], part: const u8[:]) -> u8[>..] {
    var common = 0;
    for ch,i in source {
        if i >= part.len || part[i] != ch { break; }
        if ch == '/' { common = i+1; }
    }
    var result: u8[>..] = [];
    for ch in source[common..] { if ch == '/' { result.append("../"); } }
    result.append(part[common..]);
    return result;
}

fn table_content_types(book: const opc::Book&, edit: TableEdit&, table: ooxml::Table&, out: u8[>..]&) -> const u8[:] {
    let src = opc::read(book,"[Content_Types].xml");
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"Override",2,spans) { return TABLE_INVALID; }
    var maximum = 0;
    var roots: xml_dom::Span[>..] = [];
    if edit.add {
        for n in book.parts.len+1 {
            let name = str("xl/tables/table",n+1,".xml");
            if opc::index(book,name[..]) < 0 {
                edit.table_part.append(name[..]);
                break;
            }
        }
    }
    for sp in spans {
        let item = src[sp.start..sp.end];
        let path = xlsx_io::attr(item,"PartName");
        if opc::normalize_part_key(path[..]) == edit.table_part[..] {
            if edit.add || out.len > 0 { return TABLE_INVALID; }
            xml_dom::replace_span(src,sp,"",out);
        }
        if !edit.add || xlsx_io::attr(item,"ContentType")[..] != TABLE_CONTENT { continue; }
        let old = opc::read(book,path[..]);
        if !xml_dom::find_spans_at_depth(old,"table",1,roots) || roots.len != 1 { return TABLE_INVALID; }
        let raw = xlsx_io::attr(old[roots[0].start..roots[0].end],"id");
        let id,valid = parse_int(raw[..]);
        if !valid || id < 0 || id > 4294967295 { return TABLE_INVALID; }
        maximum = max(maximum,id);
    }
    if !edit.add { return ""; }
    if maximum == 4294967295 { return "use.office.spreadsheet_table_id_exhausted"; }
    table.id = maximum+1;
    if !xml_dom::find_spans_at_depth(src,"Types",1,roots) || roots.len != 1 { return TABLE_INVALID; }
    let root = roots[0];
    let prefix = xlsx_io::prefix(src[root.start..root.end]);
    let entry = str("<",prefix,"Override PartName=\"/",edit.table_part[..],"\" ContentType=\"",TABLE_CONTENT,"\"/>");
    xlsx_io::insert_child(src,root,root.inner_end,entry[..],out);
    return "";
}

fn table_relationship(src: const u8[:], ns: const u8[:], edit: TableEdit&, out: u8[>..]&) -> bool {
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"Relationship",2,spans) { return false; }
    var used: bool[>..] = [];
    used.resize(spans.len+2,false);
    for span in spans {
        let id = xlsx_io::attr(src[span.start..span.end],"Id");
        if !edit.add && id[..] == edit.rid[..] {
            if out.len != 0 { return false; }
            xml_dom::replace_span(src,span,"",out);
        }
        if !starts_with(id[..],"rId") { continue; }
        let n,ok = parse_int(id[3..]);
        if ok && n > 0 && n < used.len && id[..] == str("rId",n)[..] { used[n] = true; }
    }
    if !edit.add { return out.len > 0; }
    var n = 1;
    while used[n] { n++; }
    format(edit.rid,"rId",n);
    if !xml_dom::find_spans_at_depth(src,"Relationships",1,spans) || spans.len != 1 { return false; }
    let root = spans[0];
    let prefix = xlsx_io::prefix(src[root.start..root.end]);
    let path = table_target_path(edit.part[..],edit.table_part[..]);
    let link = str("<",prefix,"Relationship Id=\"",edit.rid[..],"\" Type=\"",ns,"/table\" Target=\"",path[..],"\"/>");
    xlsx_io::insert_child(src,root,root.inner_end,link[..],out);
    return true;
}

fn table_worksheet_link(src: const u8[:], ns: const u8[:], edit: const TableEdit&, out: u8[>..]&) -> const u8[:] {
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"worksheet",1,spans) || spans.len != 1 { return TABLE_INVALID; }
    let root = spans[0];
    let prefix = xlsx_io::prefix(src[root.start..root.end]);
    let item = str("<",prefix,"tablePart xmlns:r=\"",ns,"\" r:id=\"",edit.rid[..],"\"/>");
    var group = xml_dom::Span { .. };
    if !table_child(src,root,"tableParts",group) { return TABLE_INVALID; }
    if group.end == 0 {
        if !edit.add { return TABLE_INVALID; }
        var ext = xml_dom::Span { .. };
        if !table_child(src,root,"extLst",ext) { return TABLE_INVALID; }
        let entry = str("<",prefix,"tableParts count=\"1\">",item[..],"</",prefix,"tableParts>");
        xlsx_io::insert_child(src,root,if ext.end > 0 { ext.start } else { root.inner_end },entry[..],out);
        return "";
    }
    let body = src[group.start..group.end];
    if !xml_dom::find_spans_at_depth(body,"tablePart",2,spans) { return TABLE_INVALID; }
    let root_attrs = ooxml::validation_attrs(src[root.start..root.end]);
    let scope = ooxml::validation_attrs(body);
    var local: u8[>..] = [];
    var main: u8[>..] = [];
    if !xml_dom::root_info(src,local,main) { return TABLE_INVALID; }
    var last = group.inner_start-group.start;
    var clean = true;
    var count = 0;
    var target = xml_dom::Span { .. };
    for sp in spans {
        let child = body[sp.start..sp.end];
        var parser = xml::parser_new(child);
        let token = xml::next_token(parser);
        if ooxml::validation_namespace(child,token,root_attrs,scope)[..] != main[..] { continue; }
        if trim(body[last..sp.start]).len > 0 { clean = false; }
        last = sp.end;
        count++;
        if count == edit.index { target = sp; }
    }
    if trim(body[last..group.inner_end-group.start]).len > 0 { clean = false; }
    var changed: u8[>..] = [];
    if edit.add {
        if !clean || edit.index != count+1 { return TABLE_UNKNOWN; }
        xlsx_io::insert_child(src,group,group.inner_end,item[..],changed);
        count++;
    } else {
        if target.end == 0 { return TABLE_INVALID; }
        if count == 1 {
            var pos = 0;
            var key: u8[>..] = [];
            var value: u8[>..] = [];
            while xml::next_attr(scope,pos,key,value) {
                if key[..] != "count" { return TABLE_UNKNOWN; }
            }
            if !clean { return TABLE_UNKNOWN; }
            xml_dom::replace_span(src,group,"",out);
            return "";
        }
        format(changed,src[..group.start+target.start],src[group.start+target.end..]);
        count--;
    }
    out.append(changed[..group.start]);
    if !style_attr(changed[group.start..], "count",count,out) { return TABLE_INVALID; }
    return "";
}

fn change_table_links(book: opc::Book&, edit: TableEdit&, table: ooxml::Table&, remove: bool) -> const u8[:] {
    var types: u8[>..] = [];
    let issue = table_content_types(book,edit,table,types);
    if issue.len > 0 { return issue; }
    let rel_part = ooxml::table_rel_part(edit.part[..]);
    let src = opc::read(book,rel_part[..]);
    let blank = opc::relations("");
    let ns = if table_strict(book) { "http://purl.oclc.org/ooxml/officeDocument/relationships" } else { opc::R };
    var rels: u8[>..] = [];
    if !table_relationship(if src.len == 0 { blank[..] } else { src },ns,edit,rels) { return TABLE_INVALID; }
    var sheet: u8[>..] = [];
    let error = table_worksheet_link(opc::read(book,edit.part[..]),ns,edit,sheet);
    if error.len > 0 { return error; }
    if remove {
        let owned = ooxml::table_rel_part(edit.table_part[..]);
        if !opc::delete_part(book,edit.table_part[..]) { return TABLE_INVALID; }
        if opc::index(book,owned[..]) >= 0 && !opc::delete_part(book,owned[..]) { return TABLE_INVALID; }
    }
    if (types.len > 0 && !opc::set_part(book,"[Content_Types].xml",types[..])) ||
       !opc::set_part(book,rel_part[..],rels[..]) || !opc::set_part(book,edit.part[..],sheet[..]) { return TABLE_INVALID; }
    return "";
}
