// Workbook scoped and local defined-name edits. Only replace the selected
// element after checking the complete workbook identity and table inventory.
namespace xlsx_ops;
import std;
import encoding.xml;
import koffice_xml;
import koffice_opc;
import koffice_docx;
import .sheet_io;
import .delimited;

const NAME_ADD: i64 = 1;
const NAME_SET: i64 = 2;
const NAME_REMOVE: i64 = 3;
const NAME_BAD_SCOPE: const u8[:] = "use.office.spreadsheet_named_range_scope_invalid";
const NAME_BAD_NAME: const u8[:] = "use.office.spreadsheet_named_range_name_invalid";
const NAME_BAD_COMMENT: const u8[:] = "use.office.spreadsheet_named_range_comment_invalid";
const NAME_COLLISION: const u8[:] = "use.office.spreadsheet_named_range_name_collision";

root struct NamedPatch {
    name: u8[>..] = [],
    reference: u8[>..] = [],
    scope: u8[>..] = [],
    comment: u8[>..] = [],
    replace_comment: bool = false,
    volatile: i64 = -1,
}

fn named_sheet(sheets: const ooxml::SheetList&, name: const u8[:]) -> i64 {
    for i in sheets.items.len {
        if ooxml::sheet_equal(name,ooxml::sheet_name(sheets,i)) { return i; }
    }
    return -1;
}

fn named_a1(ref: const u8[:]) -> bool {
    if find(ref,"!") >= 0 { return false; }
    var bare: u8[>..] = [];
    for ch in ref { if ch != '$' { bare.push(ch); } }
    var rect = ooxml::CellRect { .. };
    return ooxml::parse_rect(bare[..],rect);
}

fn qualify_named_ref(sheets: const ooxml::SheetList&, value: ooxml::NamedValue&) -> bool {
    let split_at = find(value.reference[..],"!");
    if split_at < 0 {
        if !named_a1(value.reference[..]) { return true; }
        if value.local < 0 { return false; }
        var qualified = str("'");
        for ch in ooxml::sheet_name(sheets,value.local) {
            qualified.push(ch);
            if ch == '\'' { qualified.push('\''); }
        }
        format(qualified,"'!",value.reference[..]);
        if !ooxml::valid_named_text(qualified[..],true) { return false; }
        value.reference.clear();
        value.reference.append(qualified[..]);
        return true;
    }
    if !named_a1(value.reference[split_at+1..]) { return true; }
    return named_sheet(sheets,named_qualifier(value.reference[..split_at])[..]) >= 0;
}

fn named_qualifier(sheet: const u8[:]) -> u8[>..] {
    if sheet.len < 2 || sheet[0] != '\'' || sheet[sheet.len-1] != '\'' { return str(sheet); }
    var decoded: u8[>..] = [];
    var i = 1;
    while i < sheet.len-1 {
        decoded.push(sheet[i]);
        if sheet[i] == '\'' && i+1 < sheet.len-1 && sheet[i+1] == '\'' { i++; }
        i++;
    }
    return decoded;
}

fn patch_named_value(sheets: const ooxml::SheetList&, patch: const NamedPatch&, value: ooxml::NamedValue&) -> const u8[:] {
    if patch.name.len > 0 {
        value.name.clear();
        value.name.append(patch.name[..]);
    }
    if !ooxml::valid_defined_name(value.name[..]) { return NAME_BAD_NAME; }
    if ooxml::named_reserved(value.name[..]) { return ooxml::NAME_RESERVED; }
    if patch.reference.len > 0 {
        value.reference.clear();
        value.reference.append(patch.reference[..]);
    }
    if !ooxml::valid_named_text(value.reference[..],true) { return ooxml::NAME_REF_INVALID; }
    if patch.replace_comment {
        value.comment.clear();
        value.comment.append(patch.comment[..]);
        value.has_comment = value.comment.len > 0;
    }
    if !ooxml::valid_named_text(value.comment[..],false) { return NAME_BAD_COMMENT; }
    if patch.volatile >= 0 { value.volatile = patch.volatile == 1; }
    if patch.scope.len > 0 {
        if ooxml::sheet_equal(patch.scope[..],"workbook") { value.local = -1; }
        else {
            let explicit = patch.scope.len >= 10 && ooxml::sheet_equal(patch.scope[..10],"worksheet:");
            let name = if explicit { patch.scope[10..] } else { patch.scope[..] };
            value.local = named_sheet(sheets,name);
            if value.local < 0 { return NAME_BAD_SCOPE; }
        }
    }
    value.scope.clear();
    value.scope.append(ooxml::named_scope(sheets,value.local)[..]);
    if !qualify_named_ref(sheets,value) { return ooxml::NAME_REF_INVALID; }
    return "";
}

fn named_table_collision(book: const opc::Book&, name: const u8[:]) -> const u8[:] {
    var roots: xml_dom::Span[>..] = [];
    for i in book.parts.len {
        let part = opc::name(book,i);
        if !starts_with(part,"xl/tables/") || !ends_with(part,".xml") { continue; }
        let src = opc::read(book,part);
        if !xml_dom::find_spans_at_depth(src,"table",1,roots) || roots.len != 1 { return ooxml::NAME_INVALID; }
        let table = src[roots[0].start..roots[0].end];
        if ooxml::sheet_equal(xlsx_io::attr(table,"name")[..],name) ||
           ooxml::sheet_equal(xlsx_io::attr(table,"displayName")[..],name) { return NAME_COLLISION; }
    }
    return "";
}

fn named_fragment(value: const ooxml::NamedValue&, p: const u8[:], old: const u8[:], out: u8[>..]&, native: bool) {
    let start = out.len;
    format(out,"<",p,"definedName");
    if old.len > 0 { copy_import_attrs(old," name localSheetId comment function ",out); }
    out.append(" name=\"");
    xml::escape_attr(value.name[..],out);
    out.push('"');
    if value.local >= 0 { format(out," localSheetId=\"",value.local,"\""); }
    if value.has_comment {
        out.append(" comment=\"");
        xml::escape_attr(value.comment[..],out);
        out.push('"');
    }
    if value.volatile { out.append(" function=\"1\""); }
    out.push('>');
    if native {
        xlsx_io::ordered_attributes(out,start);
        ooxml_rich::escape_xml(value.reference[..],out,true);
    } else { xml::escape_text(value.reference[..],out); }
    format(out,"</",p,"definedName>");
}

fn add_defined_name(src: const u8[:], table: const ooxml::NamedRanges&, value: const ooxml::NamedValue&, out: u8[>..]&, native: bool) -> bool {
    var fragment: u8[>..] = [];
    let group = table.group;
    if group.end > 0 {
        named_fragment(value,xlsx_io::prefix(src[group.start..group.end]),"",fragment,native);
        xlsx_io::insert_child(src,group,group.inner_end,fragment[..],out);
        return true;
    }
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"sheets",2,spans) || spans.len != 1 { return false; }
    var at = spans[0].end;
    let earlier: const u8[:][2] = ["functionGroups","externalReferences"];
    for tag in earlier {
        if !xml_dom::find_spans_at_depth(src,tag,2,spans) || spans.len > 1 { return false; }
        if spans.len > 0 { at = max(at,spans[0].end); }
    }
    if native {
        while at < table.workbook.inner_end && contains(" \t\r\n",src[at]) { at++; }
    }
    let p = xlsx_io::prefix(src[table.workbook.start..table.workbook.end]);
    format(fragment,"<",p,"definedNames>");
    named_fragment(value,p,"",fragment,native);
    format(fragment,"</",p,"definedNames>");
    xlsx_io::insert_child(src,table.workbook,at,fragment[..],out);
    return true;
}

fn edit_named_range(book: opc::Book&, action: i64, path: const u8[:], patch: const NamedPatch&,
                    selected: ooxml::NamedSelector&, value: ooxml::NamedValue&) -> const u8[:] {
    if opc::detect_kind(book) != opc::KIND_SPREADSHEET { return "use.office.mutation_type_unsupported"; }
    if action != NAME_ADD && action != NAME_SET && action != NAME_REMOVE { return "use.cli.invalid_usage"; }
    var sheets = ooxml::SheetList { .. };
    if !ooxml::list_sheets(book,sheets) { return ooxml::NAME_INVALID; }
    var table = ooxml::NamedRanges { .. };
    let read_error = ooxml::read_named_ranges(book,sheets,table);
    if read_error.len > 0 { return read_error; }
    if table.unknown { return ooxml::NAME_UNKNOWN; }
    let src = opc::read(book,"xl/workbook.xml");
    var target = xml_dom::Span { .. };
    if action == NAME_ADD {
        if table.items.len >= ooxml::NAME_LIMIT { return ooxml::NAME_LIMIT_ERROR; }
    } else {
        if !ooxml::named_selector(path,selected) { return "use.office.path_invalid"; }
        let error = ooxml::resolve_named_range(table,sheets,selected);
        if error.len > 0 { return error; }
        if selected.position == 0 { return if action == NAME_SET { "use.cli.invalid_usage" } else { ooxml::NAME_MISSING }; }
        target = table.items[selected.position-1].span;
        ooxml::named_record(table,sheets,selected.position-1,value);
        if ooxml::named_reserved(value.name[..]) { return ooxml::NAME_RESERVED; }
        if find(src[target.inner_start..target.inner_end],"<") >= 0 { return ooxml::NAME_UNKNOWN; }
    }
    var edited: u8[>..] = [];
    if action == NAME_REMOVE {
        if table.items.len == 1 {
            target = table.group;
            if trim(ooxml::validation_attrs(src[target.start..target.end])).len > 0 { return ooxml::NAME_UNKNOWN; }
        }
        xml_dom::replace_span(src,target,"",edited);
    } else {
        let issue = patch_named_value(sheets,patch,value);
        if issue.len > 0 { return issue; }
        for record,i in table.items {
            if i+1 != selected.position && record.local == value.local &&
               ooxml::sheet_equal(table.pool[record.name_start..record.ref_start],value.name[..]) { return ooxml::NAME_DUPLICATE; }
        }
        let collision = named_table_collision(book,value.name[..]);
        if collision.len > 0 { return collision; }
        if action == NAME_ADD {
            if !add_defined_name(src,table,value,edited,native_template::matches(book)) { return ooxml::NAME_INVALID; }
        } else {
            let old = src[target.start..target.end];
            var fragment: u8[>..] = [];
            named_fragment(value,xlsx_io::prefix(old),old,fragment,native_template::matches(book));
            xml_dom::replace_span(src,target,fragment[..],edited);
        }
    }
    var workbook: u8[>..] = [];
    if !mark_import_recalc(edited[..],workbook) || !xml_dom::validate(workbook[..]) ||
       !opc::set_part(book,"xl/workbook.xml",workbook[..]) { return ooxml::NAME_INVALID; }
    return "";
}
