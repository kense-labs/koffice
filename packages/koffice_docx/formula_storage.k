namespace ooxml;
import std;
import koffice_formula;
import koffice_xml;

const STORAGE_INVALID: const u8[:] = "use.office.spreadsheet_formula_storage_invalid";
const STORAGE_UNSUPPORTED: const u8[:] = "use.office.spreadsheet_formula_storage_unsupported";

// A range without an array owner cannot authorize clearing any neighbours.
fn array_area(cell: const u8[:], strict: bool, range: CellRect&, active: bool&) -> const u8[:] {
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(cell,"f",2,spans) || spans.len > 1 { return STORAGE_INVALID; }
    if spans.len == 0 { return ""; }
    let f = spans[0];
    let tag = cell[f.start..f.end];
    let kind = formula::lower_ascii(element_attr(tag,"t")[..]);
    let ref = element_attr(tag,"ref");
    if kind.len == 0 || kind[..] == "normal" {
        if ref.len > 0 || f.inner_start >= f.inner_end { return STORAGE_INVALID; }
        return "";
    }
    if kind[..] != "array" { return if strict { STORAGE_UNSUPPORTED } else { "" }; }
    let row,col,ok = formula::parse_a1(element_attr(cell,"r")[..]);
    if f.inner_start >= f.inner_end || !ok || !parse_rect(ref[..],range) ||
       range.top != row || range.left != col { return STORAGE_INVALID; }
    active = true;
    return "";
}
