// Row reordering is restricted to a dense grid without row-addressed metadata.
// Structural insert/delete has separate semantics for formula migration.
namespace xlsx_arrange;
import std;
import encoding.xml;
import koffice_opc;
import koffice_docx;
import koffice_xml;
import koffice_formula;
import .arrange;
import .structure_grid;
import .recalculate_cache;
import .ops;
import .delimited;
import .sheet_reference;

const ROW_UNSUPPORTED: const u8[:] = "use.office.spreadsheet_row_arrange_unsupported";
const ROW_COPY: const u8[:] = "use.office.spreadsheet_row_copy_unsupported";

fn row_dependencies(book: const opc::Book&, key: const u8[:]) -> bool {
    let links = opc::read(book,ooxml::table_rel_part(key)[..]);
    if links.len > 0 {
        var entries: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(links,"Relationship",2,entries) || entries.len > 0 { return true; }
    }
    for item,i in book.parts {
        if item.deleted { continue; }
        let part = opc::name(book,i);
        if !starts_with(part,"xl/") || !ends_with(part,".xml") { continue; }
        let src = opc::read(book,part);
        var parser = xml::parser_new(src);
        var field: u8[>..] = [];
        var value: u8[>..] = [];
        var in_data = false;
        loop {
            let t = xml::next_token(parser);
            if t.kind == xml::TOK_EOF { break; }
            if t.kind == xml::TOK_ERR { return true; }
            if t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE && t.kind != xml::TOK_END_ELEM { continue; }
            let name = xml_dom::local_name(src[t.name_start..t.name_start+t.name_len]);
            if name == "sheetData" { in_data = t.kind == xml::TOK_START_ELEM; continue; }
            if t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE { continue; }
            if name == "f" || name == "formula" || name == "calculatedColumnFormula" ||
               name == "totalsRowFormula" || (part == BOOK && name == "definedName") { return true; }
            if part != key || in_data { continue; }
            if name == "rowBreaks" || name == "mergeCells" || name == "conditionalFormatting" ||
               name == "dataValidations" || name == "autoFilter" || name == "hyperlinks" ||
               name == "sortState" || name == "protectedRanges" || name == "ignoredErrors" ||
               name == "pivotTableDefinition" { return true; }
            var pos = 0;
            let attrs = src[t.data_start..t.data_start+t.data_len];
            while xml::next_attr(attrs,pos,field,value) {
                let local = xml_dom::local_name(field[..]);
                if local == "sqref" || local == "activeCell" || local == "topLeftCell" ||
                   (name != "dimension" && ends_with(local,"ref")) { return true; }
            }
        }
    }
    return false;
}

fn copyable_row(row: const u8[:]) -> bool {
    var parser = xml::parser_new(row);
    var field: u8[>..] = [];
    var value: u8[>..] = [];
    loop {
        let t = xml::next_token(parser);
        if t.kind == xml::TOK_EOF { return true; }
        if t.kind == xml::TOK_ERR { return false; }
        if t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE { continue; }
        let name = xml_dom::local_name(row[t.name_start..t.name_start+t.name_len]);
        if name == "extLst" { return false; }
        var pos = 0;
        let attrs = row[t.data_start..t.data_start+t.data_len];
        while xml::next_attr(attrs,pos,field,value) {
            let local = xml_dom::local_name(field[..]);
            if local == "cm" || local == "vm" || local == "id" || local == "embed" || local == "link" ||
               (name == "c" && local == "t" && value[..] == "s") { return false; }
        }
    }
}

fn write_row(row: const u8[:], before: i64, after: i64, out: u8[>..]&) -> bool {
    var cells: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(row,"c",2,cells) { return false; }
    var parser = xml::parser_new(row);
    let root = xml::next_token(parser);
    if root.kind != xml::TOK_START_ELEM && root.kind != xml::TOK_SELF_CLOSE { return false; }
    var tag = str(row[..parser.pos]);
    xlsx_ops::structure_field(tag,"r",str(after)[..]);
    out.append(tag[..]);
    var last = parser.pos;
    for cell in cells {
        let ref = ooxml::element_attr(row[cell.start..cell.inner_start],"r");
        let r,c,valid = formula::parse_a1(ref[..]);
        if !valid || r+1 != before { return false; }
        var canonical: u8[>..] = [];
        xlsx_ops::make_a1(r,c,canonical);
        if canonical[..] != ref[..] { return false; }
        var updated: u8[>..] = [];
        xlsx_ops::make_a1(after-1,c,updated);
        out.append(row[last..cell.start]);
        var opening = str(row[cell.start..cell.inner_start]);
        xlsx_ops::structure_field(opening,"r",updated[..]);
        out.append(opening[..]);
        last = cell.inner_start;
    }
    out.append(row[last..]);
    return true;
}

fn commit_grid(stage: opc::Book&, key: const u8[:], out: u8[>..]&) -> const u8[:] {
    var workbook: u8[>..] = [];
    if !xlsx_ops::update_spill_bounds(out) || !xml_dom::validate(out[..]) ||
       !xlsx_ops::mark_import_recalc(opc::read(stage,BOOK),workbook) ||
       !opc::set_part(stage,key,out[..]) || !opc::set_part(stage,BOOK,workbook[..]) ||
       !xlsx_ops::discard_sheet_chain(stage) { return INVALID; }
    return "";
}

fn arrange_rows(book: const opc::Book&, stage: opc::Book&, key: const u8[:], sheet: const u8[:],
                op: const u8[:], selected: i64, parent: const u8[:], pos: ooxml_rich::BlockPosition,
                other: const u8[:], result: u8[>..]&, second: u8[>..]&, changed: bool&) -> const u8[:] {
    let copy = op == "copy";
    let swap = op == "swap";
    if !copy && !swap && op != "move" { return UNSUPPORTED; }
    if parent.len > 0 && !ooxml::sheet_equal(parent,sheet) { return PARENT; }
    if swap && !ooxml::sheet_equal(other[..rfind(other,"/")],sheet) { return PARENT; }
    let src = opc::read(book,key);
    if !xlsx_ops::valid_cache_grid(src) || row_dependencies(book,key) { return ROW_UNSUPPORTED; }
    var data: xml_dom::Span[>..] = [];
    var rows: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"sheetData",2,data) || data.len != 1 {
        return "use.office.spreadsheet_sheet_data_missing";
    }
    if !xml_dom::find_spans_at_depth(src,"row",3,rows) { return INVALID; }
    if rows.len == 0 { return MISSING; }
    var last = data[0].inner_start;
    for row,i in rows {
        if row.start < last || row.end > data[0].inner_end || trim(src[last..row.start]).len > 0 ||
           ooxml::element_attr(src[row.start..row.inner_start],"r")[..] != str(i+1)[..] { return ROW_UNSUPPORTED; }
        last = row.end;
    }
    if trim(src[last..data[0].inner_end]).len > 0 { return ROW_UNSUPPORTED; }
    if selected > rows.len { return MISSING; }
    let index = selected-1;
    if copy {
        if !copyable_row(src[rows[index].start..rows[index].end]) { return ROW_COPY; }
        if rows.len >= formula::MAX_ROWS { return "use.office.spreadsheet_structure_overflow"; }
    }
    var order: i64[>..] = [];
    for i in rows.len { if copy || swap || i != index { order.push(i); } }
    var slot = pos.index;
    if swap {
        slot = row_number(other)-1;
        if slot < 0 || slot >= rows.len { return MISSING; }
        order[index] = slot;
        order[slot] = index;
        format(second,sheet,"/row[",selected,"]");
    } else {
        if pos.anchor.len > 0 {
            slot = row_number(pos.anchor)-1;
            if slot < 0 { return MISSING; }
            if !ooxml::sheet_equal(pos.anchor[..rfind(pos.anchor,"/")],sheet) { return "use.office.position_parent_mismatch"; }
            if slot >= rows.len { return MISSING; }
            if copy || slot != index {
                if !copy && slot > index { slot--; }
                if pos.after { slot++; }
            }
        } else if slot < 0 { slot = if copy { index+1 } else { order.len }; }
        if slot > order.len { return "use.office.position_invalid"; }
        order.push(index);
        var j = order.len-1;
        while j > slot { order[j] = order[j-1]; j--; }
        order[slot] = index;
    }
    format(result,sheet,"/row[",slot+1,"]");
    if !copy && index == slot { return ""; }
    var rebuilt = str(src[..rows[0].start]);
    for at,i in order {
        let row = rows[at];
        if !write_row(src[row.start..row.end],at+1,i+1,rebuilt) { return ROW_UNSUPPORTED; }
        if i+1 < rows.len { rebuilt.append(src[rows[i].end..rows[i+1].start]); }
    }
    rebuilt.append(src[last..]);
    changed = true;
    return commit_grid(stage,key,rebuilt);
}
