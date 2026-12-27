// Resolve worksheet XML through the workbook's relationships at the call site.
// No worksheet path is synthesized from the tab index.
namespace xlsx_io;
import std;
import encoding.xml;
import koffice_xml;
import koffice_formula;
import koffice_policy;
import .shared_strings;
import .ops;

fn attr(fragment: const u8[:], key: const u8[:]) -> u8[>..] {
    var parser = xml::parser_new(fragment);
    let tok = xml::next_token(parser);
    return xml_dom::get_attr(fragment[tok.data_start..tok.data_start + tok.data_len], key);
}

struct WorkbookAttribute {
    start: i64,
    name: i64,
    size: i64,
    end: i64,
}

// Aster serializes the attributes of an edited opening tag in key order.
// Replay fingerprints include the exact bytes. Keep namespaces, quoting,
// children and every unedited tag intact.
fn ordered_attributes(out: u8[>..]&, start: i64 = 0) {
    var parser = xml::parser_new(out[start..]);
    let t = xml::next_token(parser);
    let at = start+t.data_start;
    let attrs = out[at..at+t.data_len];
    var spans: WorkbookAttribute[>..] = [];
    var key: u8[>..] = [];
    var value: u8[>..] = [];
    var before = 0;
    var pos = 0;
    while xml::next_attr(attrs,pos,key,value) {
        var name = before;
        while name < pos && is_space(attrs[name]) { name++; }
        spans.push(WorkbookAttribute { start:before, name:name, size:key.len, end:pos });
        before = pos;
    }
    if spans.len < 2 || pos != attrs.len { return; }
    sort(spans[..]) { a,b => compare(attrs[a.name..a.name+a.size],attrs[b.name..b.name+b.size]) < 0 }
    var sorted: u8[>..] = [];
    for a in spans { sorted.append(attrs[a.start..a.end]); }
    for ch,i in sorted { out[at+i] = ch; }
}

fn read_cells(src: const u8[:], calc: formula::Workbook&, sheet_id: i64,
    sst: const xlsx_ops::SharedStringTable&, require_full_text: bool = false,
    automatic: bool = false, manual: bool = false) -> bool {
    var cells: xml_dom::Span[>..] = [];
    var values: xml_dom::Span[>..] = [];
    var decoded: u8[>..] = [];
    if !xml_dom::find_spans_at_depth(src, "c", 4, cells) { return false; }
    for sp in cells {
        if sp.inner_end <= sp.inner_start { continue; }
        let cell = src[sp.start..sp.end];
        let addr = attr(cell, "r");
        let row, col, valid = formula::parse_a1(addr[..]);
        if !valid || !policy::spreadsheet_coord_ok(row, col) { return false; }
        var preserved = -1;
        let kind = attr(cell, "t");
        if !xml_dom::find_spans_at_depth(cell, "f", 2, values) { return false; }
        if values.len > 0 && values[0].inner_end > values[0].inner_start {
            decoded.clear();
            if !xml::unescape(cell[values[0].inner_start..values[0].inner_end], decoded) ||
               !formula::set_cell_formula(calc, sheet_id, row, col, decoded[..]) { return false; }
            if !automatic { continue; }
            let storage = attr(cell[values[0].start..values[0].end],"t");
            if !manual && (storage.len == 0 || storage[..] == "normal") { continue; }
            preserved = formula::find_cell(calc,sheet_id,row,col);
            calc.cells[preserved].preserve_cache = true;
            calc.cells[preserved].state = 2;
            calc.cells[preserved].cached = formula::val_blank();
        }
        var val = formula::val_blank();
        if kind[..] == "inlineStr" {
            if !xml_dom::extract_t_text(cell, decoded) { return false; }
            // Never compute and export dependent caches from a clipped value.
            if require_full_text && decoded.len > 256 { return false; }
            val = formula::val_text(decoded[..]);
        } else {
            if !xml_dom::find_spans_at_depth(cell, "v", 2, values) { return false; }
            if values.len == 0 { continue; }
            decoded.clear();
            if !xml::unescape(cell[values[0].inner_start..values[0].inner_end], decoded) { return false; }
            if require_full_text && decoded.len > 256 { return false; }
            if kind[..] == "s" {
                let idx, ok = parse_int(trim(decoded[..]));
                if !ok { return false; }
                let text, found = xlsx_ops::sst_get(sst, idx);
                if !found || (require_full_text && text.len > 256) { return false; }
                val = formula::val_text(text);
            } else if kind[..] == "b" { val = formula::val_bool(decoded[..] == "1" || decoded[..] == "true"); }
            else if kind[..] == "e" { val = formula::val_err(decoded[..]); }
            else {
                let num, numeric = formula::parse_f64_strict(trim(decoded[..]));
                val = if numeric && kind[..] != "str" { formula::val_num(num) } else { formula::val_text(decoded[..]) };
            }
        }
        if preserved >= 0 { calc.cells[preserved].cached = val; }
        else if !formula::set_cell_value(calc, sheet_id, row, col, val) { return false; }
    }
    return true;
}

fn prefix(src: const u8[:]) -> const u8[:] {
    var parser = xml::parser_new(src);
    let tok = xml::next_token(parser);
    let n = src[tok.name_start..tok.name_start + tok.name_len];
    let colon = find(n, ":");
    return n[..colon + 1];
}

// Keep the original row, cell style, custom attributes and extension list.
// Only the value/type/formula payload of the edited cell is replaced.
fn make_cell(old: const u8[:], ns: const u8[:], calc: const formula::Workbook&,
    index: i64, cache_only: bool, out: u8[>..]&) -> bool {
    if calc.invalid_text || index < 0 || index >= calc.cells.len || calc.cells[index].cached.invalid_text { return false; }
    let entry = calc.cells[index];
    let val = entry.cached;
    let p = if old.len > 0 { prefix(old) } else { ns };
    format(out, "<", p, "c r=\"");
    xlsx_ops::make_a1(entry.row, entry.col, out);
    out.push('"');
    if old.len > 0 {
        var parser = xml::parser_new(old);
        let tok = xml::next_token(parser);
        let attrs = old[tok.data_start..tok.data_start + tok.data_len];
        var pos = 0;
        var key: u8[>..] = [];
        var value: u8[>..] = [];
        var before = 0;
        while xml::next_attr(attrs, pos, key, value) {
            if key[..] != "r" && key[..] != "t" {
                out.push(' ');
                out.append(trim(attrs[before..pos]));
            }
            before = pos;
        }
    }
    if !entry.has_formula && !entry.is_spill_child && val.kind == formula::VAL_BLANK {
        out.push('>');
    } else if !entry.has_formula && !entry.is_spill_child && val.kind == formula::VAL_TEXT {
        format(out, " t=\"inlineStr\"><", p, "is><", p, "t xml:space=\"preserve\">");
        xml::escape_text(val.text[..], out);
        format(out, "</", p, "t></", p, "is>");
    } else {
        let kind = if val.kind == formula::VAL_TEXT { "str" } else if val.kind == formula::VAL_BOOL { "b" }
            else if val.kind == formula::VAL_ERROR { "e" } else { "n" };
        if entry.is_spill_child && kind == "n" { out.push('>'); }
        else { format(out, " t=\"", kind, "\">"); }
        if cache_only {
            // Recalculation may change a dependent formula on another sheet.
            // Keep its exact expression, formula attributes and reference range.
            var expr: xml_dom::Span[>..] = [];
            if !xml_dom::find_spans_at_depth(old, "f", 2, expr) || expr.len != 1 { return false; }
            out.append(old[expr[0].start..expr[0].end]);
        } else if entry.has_formula {
            format(out, "<", p, "f>");
            xml::escape_text(calc.formulas[entry.formula_off..entry.formula_off + entry.formula_len], out);
            format(out, "</", p, "f>");
        }
        format(out, "<", p, "v>");
        write_cached_value(val,entry.is_spill_child,out);
        format(out, "</", p, "v>");
    }
    if old.len > 0 {
        var ext: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(old, "extLst", 2, ext) { return false; }
        for x in ext { out.append(old[x.start..x.end]); }
    }
    format(out, "</", p, "c>");
    return true;
}

fn write_cached_value(val: const formula::Value&, native: bool, out: u8[>..]&) {
    if val.kind == formula::VAL_BOOL { out.push(if val.flag { '1' } else { '0' }); }
    else if val.kind == formula::VAL_TEXT || val.kind == formula::VAL_ERROR { xml::escape_text(val.text[..],out); }
    else if native && val.kind == formula::VAL_NUMBER { formula::native_number(val.num,out); }
    else { formula::format_val(val,out); }
}

// Re-evaluation alone cannot detect a clipped <v>. Read the serialized
// formula, result type and cached text independently from the worksheet.
fn cache_matches(src: const u8[:], calc: const formula::Workbook&, index: i64) -> bool {
    if calc.invalid_text || index < 0 || index >= calc.cells.len { return false; }
    let entry = calc.cells[index];
    let val = entry.cached;
    if !entry.has_formula || val.invalid_text { return false; }
    let kind = if val.kind == formula::VAL_TEXT { "str" } else if val.kind == formula::VAL_BOOL { "b" }
        else if val.kind == formula::VAL_ERROR { "e" } else { "n" };
    var cells: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"c",4,cells) { return false; }
    var found = false;
    for part in cells {
        let frag = src[part.start..part.end];
        let address = attr(frag,"r");
        let row,col,ok = formula::parse_a1(address[..]);
        if !ok || row != entry.row || col != entry.col { continue; }
        if found || attr(frag,"t")[..] != kind { return false; }
        found = true;
        var spans: xml_dom::Span[>..] = [];
        var decoded: u8[>..] = [];
        if !xml_dom::find_spans_at_depth(frag,"f",2,spans) || spans.len != 1 ||
           !xml::unescape(frag[spans[0].inner_start..spans[0].inner_end],decoded) ||
           decoded[..] != calc.formulas[entry.formula_off..entry.formula_off+entry.formula_len] { return false; }
        decoded.clear();
        if !xml_dom::find_spans_at_depth(frag,"v",2,spans) || spans.len != 1 ||
           !xml::unescape(frag[spans[0].inner_start..spans[0].inner_end],decoded) { return false; }
        var expected: u8[>..] = [];
        if val.kind == formula::VAL_BOOL { expected.push(if val.flag { '1' } else { '0' }); }
        else { formula::format_val(val,expected); }
        if decoded[..] != expected[..] { return false; }
    }
    return found;
}

fn insert_child(src: const u8[:], parent: xml_dom::Span, pos: i64, child: const u8[:], out: u8[>..]&) {
    if parent.inner_end == parent.end {
        let frag = src[parent.start..parent.end];
        var parser = xml::parser_new(frag);
        let tok = xml::next_token(parser);
        out.append(src[..parent.end - 2]);
        format(out, ">", child, "</", frag[tok.name_start..tok.name_start + tok.name_len], ">");
        out.append(src[parent.end..]);
    } else {
        out.append(src[..pos]);
        out.append(child);
        out.append(src[pos..]);
    }
}

fn patch_cell(src: const u8[:], calc: const formula::Workbook&, index: i64, cache_only: bool, out: u8[>..]&) -> bool {
    let entry = calc.cells[index];
    var data: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src, "sheetData", 2, data) || data.len != 1 { return false; }
    let sd = data[0];
    let ns = prefix(src[sd.start..sd.end]);
    var rows: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src, "row", 3, rows) { return false; }
    var at = sd.inner_end;
    var node: u8[>..] = [];
    for row in rows {
        if row.start < sd.inner_start || row.end > sd.inner_end { continue; }
        let frag = src[row.start..row.end];
        let ref = attr(frag, "r");
        let row_no, valid = parse_int(ref[..]);
        if !valid { return false; }
        if row_no < entry.row + 1 { continue; }
        if row_no > entry.row + 1 { at = row.start; break; }
        var cells: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(frag, "c", 2, cells) { return false; }
        var place = row.inner_start;
        for c in cells {
            let old = frag[c.start..c.end];
            let address = attr(old, "r");
            let r, col, ok = formula::parse_a1(address[..]);
            if !ok || r != entry.row { return false; }
            if col > entry.col { break; }
            place = row.start + c.end;
            if col == entry.col {
                out.append(src[..row.start + c.start]);
                if !make_cell(old, ns, calc, index, cache_only, out) { return false; }
                out.append(src[place..]);
                return true;
            }
        }
        if cache_only || !make_cell("", prefix(frag), calc, index, false, node) { return false; }
        insert_child(src, row, place, node[..], out);
        return true;
    }
    format(node, "<", ns, "row r=\"", entry.row + 1, "\">");
    if cache_only || !make_cell("", ns, calc, index, false, node) { return false; }
    format(node, "</", ns, "row>");
    insert_child(src, sd, at, node[..], out);
    return true;
}
