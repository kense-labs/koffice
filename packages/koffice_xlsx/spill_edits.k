// Editing an array anchor owns the previous spill, never the surrounding
// rectangle. Preserve unrelated styles, extensions and neighbouring cells.
namespace xlsx_ops;
import std;
import encoding.xml;
import koffice_docx;
import koffice_formula;
import koffice_opc;
import koffice_xml;
import .delimited;
import .ops;
import .sheet_io;
import .recalculate_cache;
import .sheet_reference;

fn clear_spill_cell(old: const u8[:], anchor: bool, out: u8[>..]&) -> bool {
    var formulas: xml_dom::Span[>..] = [];
    var values: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(old,"f",2,formulas) ||
       !xml_dom::find_spans_at_depth(old,"v",2,values) || values.len > 1 ||
       formulas.len != (if anchor { 1 } else { 0 }) { return false; }
    if values.len == 0 && !xml_dom::find_spans_at_depth(old,"is",2,values) { return false; }
    if values.len > 1 { return false; }
    var parser = xml::parser_new(old);
    let token = xml::next_token(parser);
    let p = xml_dom::tag_prefix(old);
    var attrs: u8[>..] = [];
    copy_import_attrs(old," r t ",attrs);
    var keep: u8[>..] = [];
    if token.kind == xml::TOK_START_ELEM {
        var cursor = parser.pos;
        if anchor {
            keep.append(old[cursor..formulas[0].start]);
            cursor = formulas[0].end;
        }
        if values.len > 0 {
            if values[0].start < cursor { return false; }
            keep.append(old[cursor..values[0].start]);
            cursor = values[0].end;
        }
        let end = rfind(old,"</");
        if end < cursor { return false; }
        keep.append(old[cursor..end]);
    }
    if attrs.len > 0 || trim(keep[..]).len > 0 {
        format(out,"<",p,"c r=\"",xlsx_io::attr(old,"r")[..],"\"",attrs[..],">",keep[..],"</",p,"c>");
    }
    return true;
}

fn prepare_spill_edit(src: const u8[:], target: ooxml::CellRect, remove: bool, out: u8[>..]&) -> const u8[:] {
    var formulas: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"f",5,formulas) { return STORAGE_INVALID; }
    var arrays = false;
    for f in formulas {
        if formula::lower_ascii(xlsx_io::attr(src[f.start..f.end],"t")[..])[..] == "array" { arrays = true; break; }
    }
    if !arrays { return ""; }
    if !valid_cache_grid(src) { return STORAGE_INVALID; }
    var cells: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"c",4,cells) { return STORAGE_INVALID; }
    var found = false;
    var selected = ooxml::CellRect { .. };
    for sp in cells {
        var area = ooxml::CellRect { .. };
        var active = false;
        let issue = array_area(src[sp.start..sp.end],false,area,active);
        if issue.len > 0 { return issue; }
        if !active || !ooxml::overlaps(area,target) { continue; }
        if found || target.top != area.top || target.left != area.left ||
           (!remove && (target.bottom != area.top || target.right != area.left)) ||
           target.bottom > area.bottom || target.right > area.right { return SPILL_READ_ONLY; }
        selected = area;
        found = true;
    }
    if !found { return ""; }
    if (selected.bottom-selected.top+1)*(selected.right-selected.left+1) > formula::MAX_SPILL_CELLS { return formula::SPILL_LIMIT; }
    var cursor = 0;
    for sp in cells {
        let old = src[sp.start..sp.end];
        let row,col,ok = formula::parse_a1(xlsx_io::attr(old,"r")[..]);
        if !ok { return STORAGE_INVALID; }
        if !ooxml::contains_cell(selected,row,col) { continue; }
        out.append(src[cursor..sp.start]);
        if !clear_spill_cell(old,row == selected.top && col == selected.left,out) { return STORAGE_INVALID; }
        cursor = sp.end;
    }
    out.append(src[cursor..]);
    if !update_spill_bounds(out) || !xml_dom::validate(out[..]) { return STORAGE_INVALID; }
    return "";
}

fn remove_spill_anchor(book: opc::Book&, path: const u8[:], handled: bool&) -> const u8[:] {
    handled = false;
    let slash = if starts_with(path,"/") { find(path[1..],"/")+1 } else { 0 };
    var area = ooxml::CellRect { .. };
    if slash <= 1 || !ooxml::parse_rect(path[slash+1..],area) { return ""; }
    var part: u8[>..] = [];
    if find_sheet_part(book,path[..slash],part) < 0 { return ""; }
    var sheet: u8[>..] = [];
    let issue = prepare_spill_edit(opc::read(book,part[..]),area,true,sheet);
    if issue.len > 0 || sheet.len == 0 { return issue; }
    var staged = opc::Book { .. };
    opc::clone_book(book,staged);
    var workbook: u8[>..] = [];
    if !mark_import_recalc(opc::read(book,"xl/workbook.xml"),workbook) ||
       !opc::set_part(staged,part[..],sheet[..]) || !opc::set_part(staged,"xl/workbook.xml",workbook[..]) ||
       !discard_sheet_chain(staged) { return STORAGE_INVALID; }
    opc::clone_book(staged,book);
    handled = true;
    return "";
}
