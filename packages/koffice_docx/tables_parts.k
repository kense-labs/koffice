// Resolve each tablePart through the owning worksheet's internal relationships.
namespace ooxml;
import std;
import archive.zip;
import encoding.xml;
import koffice_opc;
import koffice_xml;
import .validation;

struct TablePart {
    start: i64,
    target: i64,
    end: i64,
}

root struct TableParts {
    pool: u8[>..] = [],
    items: TablePart[>..] = [],
}

fn table_part(parts: const TableParts&, index: i64) -> const u8[:] {
    let item = parts.items[index];
    return parts.pool[item.target..item.end];
}

fn table_rid(parts: const TableParts&, index: i64) -> const u8[:] {
    let item = parts.items[index];
    return parts.pool[item.start..item.target];
}

fn table_rel_part(part: const u8[:]) -> u8[>..] {
    let at = rfind(part,"/")+1;
    return str(part[..at],"_rels/",part[at..],".rels");
}

fn table_rel_target(part: const u8[:], target: const u8[:]) -> u8[>..] {
    var path: u8[>..] = [];
    if target.len == 0 || contains(target,'#') || contains(target,'?') || contains(target,':') { return path; }
    let root = target[0] == '/';
    if !root { path.append(part[..rfind(part,"/")+1]); }
    var start = if root { 1 } else { 0 };
    for i in target.len+1 {
        if i < start || (i < target.len && target[i] != '/') { continue; }
        let segment = target[start..i];
        start = i+1;
        if segment == "." && i < target.len { continue; }
        if segment == ".." && path.len > 0 && i < target.len {
            let n = rfind(path[..path.len-1],"/")+1;
            path.resize(n,0);
        } else {
            if segment.len == 0 || segment == ".." || segment == "." { path.clear(); return path; }
            path.append(segment);
            if i < target.len { path.push('/'); }
        }
    }
    if !zip::is_safe_path(path[..]) { path.clear(); }
    return path;
}

fn table_links(book: const opc::Book&, part: const u8[:], links: TableParts&, order: i64[>..]&) -> bool {
    let src = opc::read(book,table_rel_part(part)[..]);
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"Relationship",2,spans) { return false; }
    for span in spans {
        let attrs = validation_attrs(src[span.start..span.end]);
        if !ends_with(xml_dom::get_attr(attrs,"Type")[..],"/table") { continue; }
        if links.items.len >= opc::MAX_PARTS || xml_dom::get_attr(attrs,"TargetMode","Internal")[..] != "Internal" { return false; }
        let rid = xml_dom::get_attr(attrs,"Id");
        let path = table_rel_target(part,xml_dom::get_attr(attrs,"Target")[..]);
        if rid.len == 0 || path.len == 0 { return false; }
        let start = links.pool.len;
        links.pool.append(rid[..]);
        links.pool.append(path[..]);
        order.push(links.items.len);
        links.items.push(TablePart { start: start, target: start+rid.len, end: links.pool.len });
    }
    sort(order[..]) { a,b => compare(table_rid(links,a),table_rid(links,b)) < 0 }
    for i in order.len {
        if i > 0 && table_rid(links,order[i-1]) == table_rid(links,order[i]) { return false; }
    }
    return true;
}

fn read_table_parts(book: const opc::Book&, sheet_part: const u8[:], parts: TableParts&) -> bool {
    let src = opc::read(book,sheet_part);
    if find(src,"tableParts") < 0 { return src.len > 0; }
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"tableParts",2,spans) || spans.len > 1 { return false; }
    if spans.len == 0 { return true; }
    let group = spans[0];
    var parser = xml::parser_new(src);
    var root = xml::next_token(parser);
    while root.kind != xml::TOK_START_ELEM {
        if root.kind == xml::TOK_EOF || root.kind == xml::TOK_ERR { return false; }
        root = xml::next_token(parser);
    }
    let ns = validation_namespace(src,root);
    let attrs = src[root.data_start..root.data_start+root.data_len];
    var tags = xml::parser_new(src[group.start..]);
    var container = xml::next_token(tags);
    container.name_start += group.start;
    container.data_start += group.start;
    if validation_namespace(src,container,attrs)[..] != ns[..] { return true; }
    let parents: xml::Token[2] = [root,container];
    let scope = src[container.data_start..container.data_start+container.data_len];
    let collection = src[group.start..group.end];
    if !xml_dom::find_spans_at_depth(collection,"tablePart",2,spans) { return false; }
    var links = TableParts { .. };
    var order: i64[>..] = [];
    if spans.len > 0 && !table_links(book,sheet_part,links,order) { return false; }
    var used: bool[>..] = [];
    used.resize(links.items.len,false);
    for span in spans {
        let fragment = collection[span.start..span.end];
        var child = xml::parser_new(fragment);
        let token = xml::next_token(child);
        if validation_namespace(fragment,token,attrs,scope)[..] != ns[..] { continue; }
        let rid = sheet_relationship_id(src,parents[..],validation_attrs(fragment));
        var low = 0;
        var high = order.len;
        while low < high {
            let mid = (low+high)/2;
            if compare(table_rid(links,order[mid]),rid[..]) < 0 { low = mid+1; }
            else { high = mid; }
        }
        if low >= order.len || table_rid(links,order[low]) != rid[..] || used[low] { return false; }
        used[low] = true;
        let target = table_part(links,order[low]);
        let offset = parts.pool.len;
        parts.pool.append(rid[..]);
        parts.pool.append(target);
        parts.items.push(TablePart { start: offset, target: offset+rid.len, end: parts.pool.len });
    }
    let count = xml_dom::get_attr(scope,"count",str(parts.items.len)[..]);
    let n,ok = parse_int(count[..]);
    return ok && n == parts.items.len;
}
