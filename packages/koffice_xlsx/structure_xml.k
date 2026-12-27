// Walk source XML once. Edits are limited to complete tokens in SpreadsheetML
// (or chart formulas), so opaque attributes and unrelated elements survive.
namespace xlsx_ops;
import std;
import encoding.xml;
import koffice_docx;
import koffice_xml;
import .structure_grid;
import .structure_refs;
import .tables_formula;
import .sheet_reference;

const STRUCTURE_COMMENTS: i64 = 5;

fn shift_element(name: const u8[:], parent: const u8[:], depth: i64, attrs: const u8[:],
                 edit: AxisShift, kind: i64, grid: ShiftGrid&, opening: u8[>..]&, remove: bool&) -> const u8[:] {
    if kind == TABLE_SHEET_PART {
        if name == "sheetData" && depth == 1 {
            if grid.data { return STRUCTURE_SHEET; }
            grid.data = true;
        }
        if depth == 2 && name == "row" && parent == "sheetData" {
            return shift_grid_row(attrs,edit,grid,opening,remove);
        }
        if depth == 3 && name == "c" && parent == "row" {
            return shift_grid_cell(attrs,edit,grid,opening,remove);
        }
        if !edit.rows && depth == 2 && name == "col" && parent == "cols" {
            return shift_column_definition(attrs,edit,opening,remove);
        }
    }
    return shift_owned_area(name,attrs,edit,grid,opening,remove);
}

fn shift_xml(src: const u8[:], target: const u8[:], edit: AxisShift, kind: i64, own: bool,
             sheet_id: i64, out: u8[>..]&) -> const u8[:] {
    var parser = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    var grid = ShiftGrid { .. };
    var last = 0;
    var skip = 0;
    var ignored = 0;
    let sheet = kind == TABLE_SHEET_PART;
    let chart = kind == TABLE_CHART_PART;
    let workbook = kind == TABLE_BOOK_PART;
    var result: u8[>..] = [];
    loop {
        let t = xml::next_token(parser);
        let depth = nest.names.len;
        if !xml_dom::step_nest(nest,src,t) { return STRUCTURE_SHEET; }
        if t.kind == xml::TOK_EOF { break; }
        if skip > 0 {
            if nest.names.len < skip { skip = 0; last = parser.pos; }
            continue;
        }
        if ignored > 0 {
            if nest.names.len < ignored { ignored = 0; }
            continue;
        }
        if t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE { continue; }
        let tag = xml_dom::local_name(src[t.name_start..t.name_start+t.name_len]);
        let ns = ooxml::filter_namespace(src,t,nest.names[..depth],"");
        let spreadsheet = ns[..] == markup::XL_NS || ns[..] == "http://purl.oclc.org/ooxml/spreadsheetml/main";
        let drawing = ns[..] == "http://schemas.openxmlformats.org/drawingml/2006/chart" ||
                      ns[..] == "http://purl.oclc.org/ooxml/drawingml/chart";
        if (chart && !drawing) || (!chart && !spreadsheet) {
            if depth == 0 { return STRUCTURE_SHEET; }
            // These extensions store targets in nested xm:sqref text instead of attributes.
            if sheet && ns[..] == "http://schemas.microsoft.com/office/spreadsheetml/2009/9/main" &&
               (tag == "dataValidations" || tag == "conditionalFormattings" || tag == "sparklineGroups") {
                return STRUCTURE_UNSUPPORTED;
            }
            if t.kind == xml::TOK_START_ELEM { ignored = depth+1; }
            continue;
        }
        let parent = if depth == 0 { "" } else { xml_dom::local_name(src[nest.names[depth-1].name_start..
            nest.names[depth-1].name_start+nest.names[depth-1].name_len]) };
        let attrs = src[t.data_start..t.data_start+t.data_len];
        let start = t.name_start-1;
        let self_closed = t.kind == xml::TOK_SELF_CLOSE;
        if sheet && tag == "c" && parent == "row" { grid.formula = false; }
        if sheet && tag == "f" && parent == "c" {
            if xml_dom::get_attr(attrs,"t","normal")[..] != "normal" ||
               xml_dom::get_attr(attrs,"ref").len > 0 { return STRUCTURE_UNSUPPORTED; }
            grid.formula = true;
        }
        var remove = sheet && tag == "v" && parent == "c" && grid.formula;
        var opening = str(src[start..parser.pos]);
        if own && !remove && !workbook && !chart {
            let error = shift_element(tag,parent,depth,attrs,edit,kind,grid,opening,remove);
            if error.len > 0 { return error; }
        }
        if remove {
            result.append(src[last..start]);
            if self_closed { last = parser.pos; } else { skip = depth+1; }
            continue;
        }
        if sheet && tag == "hyperlink" && parent == "hyperlinks" {
            let location = xml_dom::get_attr(attrs,"location");
            let offset = sheet_link_address(location[..],target,own,false);
            var key: u8[>..] = [];
            if offset >= 0 && ooxml::sheet_relationship_field(src,nest.names[..depth],attrs,key).len == 0 {
                var updated = str(location[..offset]);
                if !shift_area(location[offset..],edit,updated) { return STRUCTURE_FORMULA; }
                if updated[..] != location[..] { structure_field(opening,"location",updated[..]); }
            }
        }
        if tag == "cfvo" && xml_dom::get_attr(attrs,"type")[..] == "formula" {
            let old = xml_dom::get_attr(attrs,"val");
            var replacement: u8[>..] = [];
            if !structure_formula(old[..],target,own,edit,replacement) { return STRUCTURE_FORMULA; }
            if old[..] != replacement[..] { structure_field(opening,"val",replacement[..]); }
        }
        if opening[..] != src[start..parser.pos] {
            result.append(src[last..start]);
            result.append(opening[..]);
            last = parser.pos;
        }
        if self_closed || !table_formula_carrier(tag,kind) { continue; }
        let local = if workbook { ooxml::table_unsigned(attrs,"localSheetId",-1) == sheet_id } else { own };
        let content = parser.pos;
        let len = find(src[content..],"<");
        if len < 0 || !starts_with(src[content+len..],"</") { return STRUCTURE_FORMULA; }
        var old: u8[>..] = [];
        var replacement: u8[>..] = [];
        if !xml::unescape(src[content..content+len],old) ||
           !structure_formula(old[..],target,local,edit,replacement) { return STRUCTURE_FORMULA; }
        if replacement[..] != old[..] {
            result.append(src[last..content]);
            xml::escape_text(replacement[..],result);
            last = content+len;
        }
    }
    result.append(src[last..]);
    if sheet && own {
        if !grid.data { return "use.office.spreadsheet_sheet_data_missing"; }
        if !finish_shift_grid(result[..],grid,out) { return STRUCTURE_SHEET; }
    } else { out.append(result[..]); }
    return "";
}
