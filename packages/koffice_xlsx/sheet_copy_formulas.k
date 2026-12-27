// Resolve table identities and formula references before writing the cloned
// parts. A formula may refer to a table that appears later in the graph.
namespace xlsx_ops;
import std;
import encoding.xml;
import koffice_docx;
import koffice_formula;
import koffice_opc;
import koffice_xml;
import .sheet_copy_graph;
import .tables_refs;
import .sheet_reference;
import .tables_formula;
import .delimited;

struct CopiedTable {
    slot: i64,
    id: i64,
    start: i64,
    display: i64,
    replacement: i64,
    end: i64,
}

root struct SheetReferences {
    native: bool = false,
    deleted: bool = false,
    old: u8[>..] = [],
    name: u8[>..] = [],
    pool: u8[>..] = [],
    tables: CopiedTable[>..] = [],
}

fn plan_copy_tables(book: const opc::Book&, graph: const SheetGraph&, names: const ooxml::NamedRanges&,
                    refs: SheetReferences&) -> const u8[:] {
    var slots: i64[>..] = [];
    for item,i in graph.parts { if item.kind == COPY_TABLE { slots.push(i); } }
    if slots.len == 0 { return ""; }
    sort(slots[..]) { a,b => compare(opc::name(book,graph.parts[a].source),opc::name(book,graph.parts[b].source)) < 0 }
    var reserved: u8[>..] = [0];
    for record in names.items {
        reserved.append(formula::lower_ascii(names.pool[record.name_start..record.ref_start])[..]);
        reserved.push(0);
    }
    var maximum = 0;
    for part,i in book.parts {
        if part.deleted { continue; }
        let key = opc::name(book,i);
        if !starts_with(key,"xl/tables/") || !ends_with(key,".xml") { continue; }
        let src = opc::read(book,key);
        let root = ooxml_edit::sheet_xml_root(src);
        if root.kind != xml::TOK_START_ELEM || xml_dom::local_name(src[root.name_start..root.name_start+root.name_len]) != "table" {
            return COPY_INVALID;
        }
        let attrs = src[root.data_start..root.data_start+root.data_len];
        let id = ooxml::table_unsigned(attrs,"id",-1);
        if id < 1 || id > 4294967295 { return COPY_INVALID; }
        maximum = max(id,maximum);
        let name = xml_dom::get_attr(attrs,"name");
        let display = xml_dom::get_attr(attrs,"displayName",name[..]);
        reserved.append(formula::lower_ascii(name[..])[..]);
        reserved.push(0);
        reserved.append(formula::lower_ascii(display[..])[..]);
        reserved.push(0);
    }
    for slot in slots {
        let path = opc::name(book,graph.parts[slot].source);
        if !starts_with(path,"xl/tables/") { return COPY_REL; }
        var table = ooxml::Table { .. };
        var filter = ooxml::AutoFilter { .. };
        if !ooxml::read_table(opc::read(book,path),table,filter) || !ooxml::valid_defined_name(table.display_name[..],true) {
            return COPY_INVALID;
        }
        maximum++;
        if maximum > 4294967295 { return COPY_INVALID; }
        let display = table.display_name[..];
        let standard = starts_with(display,"Table") && ooxml::named_digits(display[5..]);
        var suffix = maximum;
        var replacement: u8[>..] = [];
        loop {
            replacement.clear();
            if standard { format(replacement,"Table",suffix); }
            else {
                format(replacement,display,"_Copy");
                if suffix > maximum { format(replacement,suffix); }
            }
            if !ooxml::valid_defined_name(replacement[..],true) { return COPY_INVALID; }
            let folded = formula::lower_ascii(replacement[..]);
            if find(reserved[..],str("\x00",folded[..],"\x00")[..]) < 0 {
                reserved.append(folded[..]);
                reserved.push(0);
                break;
            }
            suffix++;
            if suffix > 4294967295 { return COPY_INVALID; }
        }
        let start = refs.pool.len;
        refs.pool.append(table.name[..]);
        let middle = refs.pool.len;
        refs.pool.append(display);
        let end = refs.pool.len;
        refs.pool.append(replacement[..]);
        refs.tables.push(CopiedTable { slot: slot, id: maximum, start: start, display: middle,
            replacement: end, end: refs.pool.len });
    }
    return "";
}

fn copied_table_name(refs: const SheetReferences&, name: const u8[:]) -> const u8[:] {
    for table in refs.tables {
        if ooxml::sheet_equal(name,refs.pool[table.start..table.display]) ||
           ooxml::sheet_equal(name,refs.pool[table.display..table.replacement]) {
            if refs.deleted { return name; }
            return refs.pool[table.replacement..table.end];
        }
    }
    return "";
}

fn copy_table_identity(src: const u8[:], slot: i64, refs: const SheetReferences&, out: u8[>..]&) -> bool {
    let root = ooxml_edit::sheet_xml_root(src);
    if root.kind != xml::TOK_START_ELEM { return false; }
    for table in refs.tables {
        if table.slot != slot { continue; }
        let name = refs.pool[table.replacement..table.end];
        out.append(src[..root.name_start+root.name_len]);
        copy_import_attrs(src[root.name_start-1..]," id name displayName ",out);
        format(out," id=\"",table.id,"\" name=\"",name,"\" displayName=\"",name,"\"");
        var parser = xml::parser_new(src);
        parser.pos = root.name_start-1;
        xml::next_token(parser);
        out.append(src[parser.pos-1..]);
        return true;
    }
    return false;
}

fn copy_formula(src: const u8[:], refs: const SheetReferences&, out: u8[>..]&) -> bool {
    var cursor = formula::Syntax { .. };
    var last = 0;
    while cursor.pos < src.len {
        let ch = src[cursor.pos];
        if ch == '"' {
            if !formula::quoted_token(src,cursor,ch) { return false; }
            continue;
        }
        if ch == '#' {
            if starts_with(src[cursor.pos..],"#REF!") { cursor.pos += 5; continue; }
        }
        if ch == ']' { return false; }
        if ch != '\'' && ch != '[' && ch != '$' && !formula::name_start(ch) && !ascii::is_digit(ch) {
            cursor.pos++;
            continue;
        }
        let start = cursor.pos;
        var qualifier: u8[>..] = [];
        if !table_qualifier(src,cursor,qualifier) { return false; }
        let external = contains(qualifier[..],'[');
        if !external && contains(qualifier[..],':') { return false; }
        let current = ooxml::sheet_equal(qualifier[..],refs.old[..]);
        if current && qualifier.len > 0 {
            out.append(src[last..start]);
            if refs.deleted { out.append("#REF!"); }
            else {
                out.push('\'');
                for c in refs.name {
                    out.push(c);
                    if c == '\'' { out.push(c); }
                }
                out.append("'!");
            }
            last = cursor.pos;
        }
        let token = cursor.pos;
        formula::identifier(src,cursor);
        let structured = cursor.pos < src.len && src[cursor.pos] == '[';
        if cursor.pos > token && (qualifier.len == 0 || current) && refs.tables.len > 0 {
            let replacement = copied_table_name(refs,src[token..cursor.pos]);
            if replacement.len > 0 && (cursor.pos == src.len || src[cursor.pos] != '(') {
                if refs.deleted { return false; }
                out.append(src[last..token]);
                out.append(replacement);
                last = cursor.pos;
            }
        }
        if structured && !skip_table_selector(src,cursor) { return false; }
        if cursor.pos <= start { return false; }
    }
    out.append(src[last..]);
    return true;
}

// Native replay fingerprints the XML bytes. A rename of a plain sheet
// emits the relationship before sheetId. Keep extensions in their source order.
fn rename_identity(tag: const u8[:], attrs: const u8[:], refs: const SheetReferences&, out: u8[>..]&) -> bool {
    if refs.native && starts_with(tag,"<sheet ") && ends_with(tag,"/>") {
        let id = xml_dom::get_attr(attrs,"sheetId");
        let link = xml_dom::get_attr(attrs,"r:id");
        if id.len > 0 && link.len > 0 {
            var key: u8[>..] = [];
            var value: u8[>..] = [];
            var cursor = 0;
            var plain = true;
            while xml::next_attr(attrs,cursor,key,value) {
                if key[..] != "name" && key[..] != "sheetId" && key[..] != "r:id" { plain = false; }
            }
            if plain {
                out.append("<sheet name=\"");
                xml::escape_attr(refs.name[..],out);
                out.append("\" r:id=\"");
                xml::escape_attr(link[..],out);
                out.append("\" sheetId=\"");
                xml::escape_attr(id[..],out);
                out.append("\"/>");
                return true;
            }
        }
    }
    return copy_attribute(tag,"name",refs.name[..],out);
}

fn rewrite_sheet_xml(src: const u8[:], refs: const SheetReferences&, out: u8[>..]&, rename_kind: i64 = 0) -> bool {
    let copying = rename_kind == 0;
    let workbook = rename_kind == TABLE_BOOK_PART;
    var renamed = false;
    var parser = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    var last = 0;
    loop {
        let token = xml::next_token(parser);
        let depth = nest.names.len;
        if !xml_dom::step_nest(nest,src,token) { return false; }
        if token.kind == xml::TOK_EOF { break; }
        if token.kind != xml::TOK_START_ELEM && token.kind != xml::TOK_SELF_CLOSE { continue; }
        let tag = xml_dom::local_name(src[token.name_start..token.name_start+token.name_len]);
        let identity = workbook && !refs.deleted && tag == "sheet" && depth == 2;
        let carrier = table_formula_carrier(tag,rename_kind);
        let view = copying && (tag == "sheetView" || tag == "sheetPr");
        // A copy retains the original link destination. A rename changes its identity.
        let link_target = rename_kind == TABLE_SHEET_PART && tag == "hyperlink";
        if !identity && !carrier && !view && tag != "cfvo" && !link_target { continue; }
        let ns = ooxml::filter_namespace(src,token,nest.names[..depth],"");
        if ns[..] != markup::XL_NS && ns[..] != "http://purl.oclc.org/ooxml/spreadsheetml/main" &&
           ns[..] != "http://schemas.microsoft.com/office/excel/2006/main" &&
           ns[..] != "http://schemas.openxmlformats.org/drawingml/2006/chart" &&
           ns[..] != "http://purl.oclc.org/ooxml/drawingml/chart" { continue; }
        let attrs = src[token.data_start..token.data_start+token.data_len];
        if tag == "sheetPr" {
            if xml_dom::get_attr(attrs,"codeName").len > 0 { return false; }
            continue;
        }
        let start = token.name_start-1;
        if identity {
            let parent = nest.names[1];
            if xml_dom::local_name(src[parent.name_start..parent.name_start+parent.name_len]) != "sheets" ||
               xml_dom::get_attr(attrs,"name")[..] != refs.old[..] { continue; }
            if renamed || (ns[..] != markup::XL_NS && ns[..] != "http://purl.oclc.org/ooxml/spreadsheetml/main") {
                return false;
            }
            renamed = true;
            out.append(src[last..start]);
            if !rename_identity(src[start..parser.pos],attrs,refs,out) { return false; }
            last = parser.pos;
            continue;
        }
        if tag == "sheetView" {
            let selected = xml_dom::get_attr(attrs,"tabSelected");
            if selected[..] == "1" || selected[..] == "true" {
                out.append(src[last..start]);
                if !copy_attribute(src[start..parser.pos],"tabSelected","0",out) { return false; }
                last = parser.pos;
            }
            continue;
        }
        var edited: u8[>..] = [];
        if tag == "cfvo" || tag == "hyperlink" {
            let link = tag == "hyperlink";
            let field = if link { "location" } else { "val" };
            let raw = xml_dom::get_attr(attrs,field);
            if link {
                var key: u8[>..] = [];
                if sheet_link_address(raw[..],refs.old[..],false,true) < 0 ||
                   ooxml::sheet_relationship_field(src,nest.names[..depth],attrs,key).len > 0 { continue; }
            } else if xml_dom::get_attr(attrs,"type")[..] != "formula" { continue; }
            if !copy_formula(raw[..],refs,edited) { return false; }
            if edited[..] != raw[..] {
                out.append(src[last..start]);
                if !copy_attribute(src[start..parser.pos],field,edited[..],out) { return false; }
                last = parser.pos;
            }
            continue;
        }
        if token.kind == xml::TOK_SELF_CLOSE { continue; }
        let content = parser.pos;
        let n = find(src[content..],"<");
        if n < 0 || !starts_with(src[content+n..],"</") { return false; }
        var decoded: u8[>..] = [];
        if !xml::unescape(src[content..content+n],decoded) || !copy_formula(decoded[..],refs,edited) { return false; }
        if edited[..] != decoded[..] {
            out.append(src[last..content]);
            xml::escape_text(edited[..],out);
            last = content+n;
        }
    }
    out.append(src[last..]);
    return !workbook || refs.deleted || renamed;
}

// Keep the original definitions in place. Only copied worksheet-local records
// receive a new scope, and all extension attributes travel with their records.
fn copy_sheet_names(wb: const u8[:], names: const ooxml::NamedRanges&, refs: const SheetReferences&,
                    source: i64, at: i64, out: u8[>..]&) -> const u8[:] {
    var count = names.items.len;
    for item in names.items {
        if item.local != source { continue; }
        count++;
        if count > ooxml::NAME_LIMIT { return ooxml::NAME_LIMIT_ERROR; }
        let span = item.span;
        let raw = wb[span.inner_start..span.inner_end];
        let old = names.pool[item.ref_start..item.comment_start];
        var edited: u8[>..] = [];
        if !copy_formula(old,refs,edited) || !ooxml::valid_named_text(edited[..],true) { return COPY_FORMULA; }
        if !copy_attribute(wb[span.start..span.inner_start],"localSheetId",str(at)[..],out) { return COPY_INVALID; }
        if old == edited[..] { out.append(raw); }
        else {
            if contains(raw,'<') { return COPY_FORMULA; }
            xml::escape_text(edited[..],out);
        }
        out.append(wb[span.inner_end..span.end]);
    }
    return "";
}
