// Removing a sheet changes zero-based workbook indexes but not stable sheet
// ids. Resolve those indexes before invalidating cross-sheet formulas.
namespace xlsx_arrange;
import std;
import encoding.xml;
import koffice_docx;
import koffice_opc;
import koffice_xml;
import .arrange;
import .arrange_owned;
import .sheet_copy_formulas;
import .sheet_copy_graph;
import .sheet_reference;
import .structure_grid;
import .tables_formula;
import .delimited;

const LAST: const u8[:] = "use.office.spreadsheet_last_sheet";

fn surviving_tab(wb: const u8[:], sheets: const ooxml::SheetList&, index: i64) -> i64 {
    var nodes: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(wb,"sheet",3,nodes) || nodes.len != sheets.items.len { return -2; }
    var next = -1;
    for span,i in nodes {
        let attrs = ooxml::validation_attrs(wb[span.start..span.end]);
        if xml_dom::get_attr(attrs,"name")[..] != ooxml::sheet_name(sheets,i) { return -2; }
        if i == index || xml_dom::get_attr(attrs,"state","visible")[..] != "visible" { continue; }
        if i < index { next = i; }
        else if next < index { return i-1; }
    }
    return next;
}

fn remove_tab(wb: const u8[:], count: i64, index: i64, next: i64, rid: u8[>..]&, out: u8[>..]&) -> const u8[:] {
    var parser = xml::parser_new(wb);
    var nest = xml_dom::Nest { .. };
    var number = 0;
    var last = 0;
    var skip = false;
    var views = false;
    var ns: u8[>..] = [];
    loop {
        let t = xml::next_token(parser);
        let depth = nest.names.len;
        if !xml_dom::step_nest(nest,wb,t) { return INVALID; }
        if t.kind == xml::TOK_EOF { break; }
        if skip {
            if t.kind == xml::TOK_END_ELEM && depth == 3 { last = parser.pos; skip = false; }
            continue;
        }
        if t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE { continue; }
        if depth == 0 { ns.append(ooxml::validation_namespace(wb,t)[..]); continue; }
        let name = xml_dom::local_name(wb[t.name_start..t.name_start+t.name_len]);
        if depth == 1 && (name == "bookViews" || name == "sheets") &&
           ooxml::filter_namespace(wb,t,nest.names[..1],"")[..] == ns[..] {
            if name == "bookViews" { views = true; }
            else if !views && index == 0 && next > 0 {
                let prefix = xml_dom::tag_prefix(wb[nest.names[0].name_start-1..]);
                last = t.name_start-1;
                format(out,wb[..last],"<",prefix,"bookViews><",prefix,"workbookView activeTab=\"",next,
                    "\" firstSheet=\"",next,"\"/></",prefix,"bookViews>");
            }
        }
        if depth != 2 || (name != "sheet" && name != "definedName" && name != "workbookView") { continue; }
        let container = nest.names[1];
        let tag = xml_dom::local_name(wb[container.name_start..container.name_start+container.name_len]);
        if (name == "sheet" && tag != "sheets") || (name == "definedName" && tag != "definedNames") ||
           (name == "workbookView" && tag != "bookViews") { continue; }
        if ooxml::filter_namespace(wb,container,nest.names[..1],"")[..] != ns[..] ||
           ooxml::filter_namespace(wb,t,nest.names[..depth],"")[..] != ns[..] { continue; }
        let attrs = wb[t.data_start..t.data_start+t.data_len];
        var edited = str(wb[t.name_start-1..parser.pos]);
        var drop = false;
        if name == "sheet" {
            number++;
            if number != index+1 { continue; }
            rid.append(ooxml::sheet_relationship_id(wb,nest.names[..depth],attrs)[..]);
            drop = true;
        } else if name == "definedName" {
            let raw = xml_dom::get_attr(attrs,"localSheetId","\x00");
            if raw[..] == "\x00" { continue; }
            let current,ok = parse_int(raw[..]);
            if !ok || current < 0 || current >= count { return "use.office.spreadsheet_defined_name_invalid"; }
            if current < index { continue; }
            if current == index { drop = true; }
            else { xlsx_ops::structure_field(edited,"localSheetId",str(current-1)[..]); }
        } else {
            let fields: const u8[:][2] = ["activeTab","firstSheet"];
            for field in fields {
                let raw = xml_dom::get_attr(attrs,field,"0");
                let n,ok = parse_int(raw[..]);
                if !ok || n < 0 || n >= count { return INVALID; }
                let target = if n == index { next } else if n > index { n-1 } else { n };
                if target != n { xlsx_ops::structure_field(edited,field,str(target)[..]); }
            }
        }
        out.append(wb[last..t.name_start-1]);
        if !drop { out.append(edited[..]); }
        else { skip = t.kind == xml::TOK_START_ELEM; }
        last = parser.pos;
    }
    if skip || rid.len == 0 || number != count { return INVALID; }
    out.append(wb[last..]);
    return "";
}

fn remove_sheet(book: const opc::Book&, stage: opc::Book&, sheets: const ooxml::SheetList&, index: i64) -> const u8[:] {
    if sheets.items.len < 2 { return LAST; }
    let wb = opc::read(book,BOOK);
    let next = surviving_tab(wb,sheets,index);
    if next < 0 { return if next == -1 { LAST } else { INVALID }; }
    var rid: u8[>..] = [];
    var tabs: u8[>..] = [];
    let issue = remove_tab(wb,sheets.items.len,index,next,rid,tabs);
    if issue.len > 0 { return issue; }
    var refs = xlsx_ops::SheetReferences { deleted:true, .. };
    refs.old.append(ooxml::sheet_name(sheets,index));
    let error = release_parts(book,stage,ooxml::sheet_part(sheets,index),rid[..],refs);
    if error.len > 0 { return error; }
    for item,i in book.parts {
        if item.deleted { continue; }
        let key = opc::name(book,i);
        let kind = xlsx_ops::sheet_formula_part(key);
        if kind == 0 || opc::index(stage,key) < 0 { continue; }
        let src = if key == BOOK { tabs[..] } else { opc::read(book,key) };
        var out: u8[>..] = [];
        if !xlsx_ops::rewrite_sheet_xml(src,refs,out,kind) { return xlsx_ops::COPY_FORMULA; }
        if key == BOOK {
            var marked: u8[>..] = [];
            if !xlsx_ops::mark_import_recalc(out[..],marked) || !opc::set_part(stage,key,marked[..]) { return INVALID; }
        } else if src != out[..] {
            if !opc::set_part(stage,key,out[..]) { return INVALID; }
            if (kind == xlsx_ops::TABLE_SHEET_PART || kind == xlsx_ops::TABLE_CHART_PART) &&
               !xlsx_ops::clear_table_caches(stage,key,kind == xlsx_ops::TABLE_CHART_PART) { return INVALID; }
        }
    }
    var updated = ooxml::SheetList { .. };
    if !xlsx_ops::discard_sheet_chain(stage) || !ooxml::list_sheets(stage,updated) ||
       updated.items.len+1 != sheets.items.len { return INVALID; }
    for i in updated.items.len {
        let original = if i < index { i } else { i+1 };
        if ooxml::sheet_name(updated,i) != ooxml::sheet_name(sheets,original) ||
           ooxml::sheet_part(updated,i) != ooxml::sheet_part(sheets,original) ||
           opc::index(stage,ooxml::sheet_part(updated,i)) < 0 { return INVALID; }
    }
    return "";
}
