// A native array is replayed from the owning formula and one final
// recalculation. Cached children are verified by the package comparison.
namespace office_dump;
import std;
import koffice_formula;
import koffice_xml;
import .semantic;
import .formula_storage;

struct SpillCell {
    key: i64,
    owner: i64,
    anchor: bool,
}

fn spill_index(src: const u8[:], cells: const xml_dom::Span[:], sheet: const u8[:], plan: Plan&,
               spills: SpillCell[>..]&) -> bool {
    var formulas: xml_dom::Span[>..] = [];
    var values: xml_dom::Span[>..] = [];
    for span,i in cells {
        let cell = src[span.start..span.end];
        if !xml_dom::find_spans_at_depth(cell,"f",2,formulas) || formulas.len > 1 { return false; }
        if formulas.len == 0 { continue; }
        let f = cell[formulas[0].start..formulas[0].end];
        if ooxml::element_attr(f,"t").len == 0 && ooxml::element_attr(f,"ref").len == 0 { continue; }
        var area = ooxml::CellRect { .. };
        var active = false;
        if ooxml::array_area(cell,true,area,active).len > 0 || !active ||
           !xml_dom::find_spans_at_depth(cell,"v",2,values) || values.len != 1 ||
           spills.len + (area.bottom-area.top+1)*(area.right-area.left+1) > 100000 {
            format(plan.path,sheet,"/",ooxml::element_attr(cell,"r")[..]);
            return false;
        }
        for row in area.top..(area.bottom+1) {
            for col in area.left..(area.right+1) {
                spills.push(SpillCell { key:row*16384+col, owner:i, anchor:row == area.top && col == area.left });
            }
        }
    }
    if spills.len < 2 { return true; }
    sort(spills[..]) { a,b => a.key < b.key }
    for i in 1..spills.len {
        if spills[i].key != spills[i-1].key { continue; }
        let conflict = cells[max(spills[i-1].owner,spills[i].owner)];
        format(plan.path,sheet,"/",ooxml::element_attr(src[conflict.start..conflict.end],"r")[..]);
        return false;
    }
    return true;
}

fn spill_child(spills: const SpillCell[:], address: const u8[:]) -> bool {
    if spills.len == 0 { return false; }
    let row,col,ok = formula::parse_a1(address);
    if !ok { return false; }
    let key = row*16384+col;
    var lo = 0;
    var hi = spills.len;
    while lo < hi {
        let mid = (lo+hi)/2;
        if spills[mid].key < key { lo = mid+1; } else { hi = mid; }
    }
    return lo < spills.len && spills[lo].key == key && !spills[lo].anchor;
}
