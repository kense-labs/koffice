// Shared strings precede inline strings in the logical search order. Count
// references across the workbook before changing any shared item, including
// uses outside the requested range or worksheet.
namespace ooxml_edit;
import std;
import json;
import encoding.xml;
import koffice_xml;
import koffice_formula;
import koffice_opc;
import .semantic;
import .text_edits;

const STRING_TABLE: const u8[:] = "xl/sharedStrings.xml";
const SHEET_TEXT_INVALID: const u8[:] = "use.office.text_spreadsheet_invalid";
const SHEET_TEXT_LIMIT: const u8[:] = "use.office.text_replacement_limit";
const SHEET_SCOPE_LIMIT: const u8[:] = "use.office.text_scope_too_large";

struct SheetTextScope {
    sheet: i64 = -1,
    range: bool = false,
    rect: ooxml::CellRect = ooxml::CellRect { .. },
}

struct SharedText {
    start: i64,
    end: i64,
    total: i64 = 0,
    selected: i64 = 0,
    clone: i64 = -1,
}

struct SheetTextCell {
    sheet: i64,
    start: i64,
    end: i64,
    shared: i64 = -1,
    unsupported: bool = false,
    data_at: i64 = 0,
    row_at: i64 = 0,
    cell_at: i64 = 0,
}

root struct SheetTextIndex {
    count: i64 = 0,
    strings: SharedText[>..] = [],
    cells: SheetTextCell[>..] = [],
}

fn sheet_text_scope(path: const u8[:], sheets: const ooxml::SheetList&, scope: SheetTextScope&) -> const u8[:] {
    if path == "/" { return ""; }
    let slash = find(path[1..],"/")+1;
    let name = if slash == 0 { path[1..] } else { path[1..slash] };
    for i in sheets.items.len {
        if ooxml::sheet_equal(name,ooxml::sheet_name(sheets,i)) { scope.sheet = i; break; }
    }
    if scope.sheet < 0 || slash == path.len-1 { return "use.office.node_not_found"; }
    if slash == 0 { return ""; }
    let area = path[slash+1..];
    if !ooxml::parse_rect(area,scope.rect) {
        var refs: ooxml::ValidationArea[>..] = [];
        let error = ooxml::validation_refs(area,0,refs);
        return if error == "use.office.spreadsheet_column_invalid" { error } else { "use.office.spreadsheet_cell_reference_invalid" };
    }
    scope.range = true;
    let size = (scope.rect.bottom-scope.rect.top+1)*(scope.rect.right-scope.rect.left+1);
    return if size > 100000 { SHEET_SCOPE_LIMIT } else { "" };
}

fn sheet_xml_root(src: const u8[:], start: i64 = 0) -> xml::Token {
    var parser = xml::parser_new(src);
    parser.pos = start;
    loop {
        let token = xml::next_token(parser);
        if token.kind == xml::TOK_START_ELEM || token.kind == xml::TOK_SELF_CLOSE ||
           token.kind == xml::TOK_EOF || token.kind == xml::TOK_ERR { return token; }
    }
}

fn sheet_element(src: const u8[:], token: xml::Token, parents: const xml::Token[:], attrs: const u8[:]) -> bool {
    let ns = ooxml::filter_namespace(src,token,parents,attrs);
    return ns[..] == markup::XL_NS || ns[..] == "http://purl.oclc.org/ooxml/spreadsheetml/main";
}

// Resolve each direct child against the declarations on the full path to
// its parent. Losing even an unselected cell here can change a shared string
// in place while a second cell outside the requested range still uses it.
fn sheet_children(src: const u8[:], parent: xml_dom::Span, tag: const u8[:], ancestors: const xml::Token[:],
                  spans: xml_dom::Span[>..]&) -> bool {
    if !xml_dom::find_spans_at_depth(src[parent.start..parent.end],tag,2,spans) { return false; }
    var count = 0;
    for i in spans.len {
        var child = spans[i];
        child.start += parent.start;
        child.end += parent.start;
        child.inner_start += parent.start;
        child.inner_end += parent.start;
        if !sheet_element(src,sheet_xml_root(src,child.start),ancestors,"") { continue; }
        spans[count] = child;
        count++;
    }
    spans.resize(count,xml_dom::Span { .. });
    return true;
}

fn sheet_text_index(book: const opc::Book&, sheets: const ooxml::SheetList&, scope: SheetTextScope,
                    index: SheetTextIndex&, placeholders: bool = false) -> const u8[:] {
    var spans: xml_dom::Span[>..] = [];
    var parents: xml::Token[..4] = [];
    let strings = opc::read(book,STRING_TABLE);
    if strings.len > 0 {
        parents.push(sheet_xml_root(strings));
        if !sheet_children(strings,xml_dom::Span { end:strings.len,.. },"si",parents[..],spans) { return SHEET_TEXT_INVALID; }
        for span in spans { index.strings.push(SharedText { start:span.start,end:span.end,.. }); }
    }
    var rows: xml_dom::Span[>..] = [];
    var cells: xml_dom::Span[>..] = [];
    for i in sheets.items.len {
        let src = opc::read(book,ooxml::sheet_part(sheets,i));
        parents.clear();
        parents.push(sheet_xml_root(src));
        if !sheet_children(src,xml_dom::Span { end:src.len,.. },"sheetData",parents[..],spans) ||
           spans.len > 1 { return SHEET_TEXT_INVALID; }
        if spans.len == 0 { continue; }
        let data = spans[0];
        parents.push(sheet_xml_root(src,data.start));
        if !sheet_children(src,data,"row",parents[..],rows) { return SHEET_TEXT_INVALID; }
        var row = -1;
        for record in rows {
            let number = ooxml::element_attr(src[record.start..record.end],"r");
            row = if number.len > 0 { ooxml::conditional_uint(number[..],1048576)-1 } else { row+1 };
            if row < 0 || row >= 1048576 { return SHEET_TEXT_INVALID; }
            parents.push(sheet_xml_root(src,record.start));
            if !sheet_children(src,record,"c",parents[..],cells) { return SHEET_TEXT_INVALID; }
            var col = 0;
            for cell in cells {
                let address = ooxml::element_attr(src[cell.start..cell.end],"r");
                var r = row;
                if address.len > 0 {
                    let y,x,ok = formula::parse_a1(address[..]);
                    if !ok { return SHEET_TEXT_INVALID; }
                    r = y;
                    col = x;
                }
                if col >= 16384 { return SHEET_TEXT_INVALID; }
                let selected = (scope.sheet < 0 || scope.sheet == i) &&
                               (!scope.range || ooxml::contains_cell(scope.rect,r,col));
                col++;
                if selected {
                    index.count++;
                    if index.count > 100000 { return SHEET_SCOPE_LIMIT; }
                }
                let kind = ooxml::element_attr(src[cell.start..cell.end],"t");
                let shared = kind[..] == "s";
                let unsupported = !shared && kind[..] != "inlineStr" && kind[..] != "str";
                if !shared && (!selected || (unsupported && !placeholders)) { continue; }
                parents.push(sheet_xml_root(src,cell.start));
                if !sheet_children(src,cell,"f",parents[..],spans) { return SHEET_TEXT_INVALID; }
                // Template merging covers cached string values but never touches f.
                let formula_cell = spans.len > 0 && !placeholders;
                let tag = if kind[..] == "inlineStr" { "is" } else { "v" };
                if !sheet_children(src,cell,tag,parents[..],spans) { return SHEET_TEXT_INVALID; }
                parents.pop();
                if spans.len == 0 && !shared { continue; }
                if spans.len != 1 { return SHEET_TEXT_INVALID; }
                let span = spans[0];
                var entry = SheetTextCell { sheet:i,start:span.start,end:span.end,
                    data_at:data.start,row_at:record.start,cell_at:cell.start,unsupported:unsupported,.. };
                if shared {
                    var raw: u8[>..] = [];
                    if !ooxml::direct_xml_text(src[span.inner_start..span.inner_end],raw) { return SHEET_TEXT_INVALID; }
                    let id,ok = parse_int(trim(raw[..]));
                    if !ok || id < 0 || id >= index.strings.len { return SHEET_TEXT_INVALID; }
                    index.strings[id].total++;
                    if !selected || formula_cell { continue; }
                    index.strings[id].selected++;
                    entry.shared = id;
                    entry.start = span.inner_start;
                    entry.end = span.inner_end;
                }
                if !formula_cell { index.cells.push(entry); }
            }
            parents.pop();
        }
    }
    return "";
}

// Only direct text and rich runs contribute visible text. Phonetic guides
// and extension elements are retained byte for byte.
fn transform_sheet_string(src: const u8[:], value: SheetTextCell, part: const u8[:], attrs: const u8[:], m: office_text::Matcher&,
                          changes: office_text::Changes&, out: u8[>..]&) -> const u8[:] {
    out.clear();
    var seq = docx_search::Sequence { .. };
    var parser = xml::parser_new(src[..value.end]);
    parser.pos = value.start;
    var nest = xml_dom::Nest { .. };
    if value.cell_at > 0 {
        nest.names.push(sheet_xml_root(src,value.data_at));
        nest.names.push(sheet_xml_root(src,value.row_at));
        nest.names.push(sheet_xml_root(src,value.cell_at));
    }
    let base = nest.names.len;
    var active = 0;
    var run = false;
    while parser.pos < value.end {
        let start = parser.pos;
        let token = xml::next_token(parser);
        if !xml_dom::step_nest(nest,src,token) { return SHEET_TEXT_INVALID; }
        if token.kind == xml::TOK_EOF { break; }
        let depth = nest.names.len-base;
        if token.kind == xml::TOK_START_ELEM {
            let tag = xml_dom::local_name(src[token.name_start..token.name_start+token.name_len]);
            if depth == 1 && tag == "v" { active = 1; }
            if depth == 2 && tag == "r" { run = sheet_element(src,token,nest.names[..base+1],attrs); }
            if tag == "t" && (depth == 2 || (depth == 3 && run)) &&
               sheet_element(src,token,nest.names[..base+depth-1],attrs) { active = depth; }
        } else if token.kind == xml::TOK_END_ELEM {
            if depth == 1 { run = false; }
            if depth < active { active = 0; }
        } else if active > 0 && depth == active && (token.kind == xml::TOK_TEXT || token.kind == xml::TOK_CDATA) {
            let raw = src[token.data_start..token.data_start+token.data_len];
            let first = seq.text.len;
            if token.kind == xml::TOK_CDATA { seq.text.append(raw); }
            else if !xml::unescape(raw,seq.text) { return SHEET_TEXT_INVALID; }
            if first < seq.text.len {
                seq.parts.push(docx_search::Fragment { first:first,last:seq.text.len,start:start-value.start,end:parser.pos-value.start,attrs:0,attrs_end:0 });
            }
        }
    }
    if seq.parts.len == 0 { return ""; }
    if value.unsupported {
        let issue = office_text::scan(m,changes,part,seq.text[..]);
        if issue.len > 0 { return issue; }
        return if changes.edits.len > 0 { "use.office.template_cell_type_unsupported" } else { "" };
    }
    var copied = 0;
    let issue = office_text::apply_runs(m,changes,part,src[value.start..value.end],seq,copied,out);
    if issue.len > 0 { return issue; }
    if copied > 0 { out.append(src[value.start+copied..value.end]); }
    return "";
}

fn remove_unique_count(src: const u8[:], out: u8[>..]&) {
    let root = sheet_xml_root(src);
    let attrs = src[root.data_start..root.data_start+root.data_len];
    var name: u8[>..] = [];
    var value: u8[>..] = [];
    var pos = 0;
    loop {
        let before = pos;
        if !xml::next_attr(attrs,pos,name,value) { out.append(src); return; }
        if name[..] == "uniqueCount" {
            out.append(src[..root.data_start+before]);
            out.append(src[root.data_start+pos..]);
            return;
        }
    }
}

fn transform_shared_table(src: const u8[:], index: SheetTextIndex&, m: office_text::Matcher&,
                          changes: office_text::Changes&, out: u8[>..]&) -> const u8[:] {
    if index.strings.len == 0 { return ""; }
    let root = sheet_xml_root(src);
    let attrs = src[root.data_start..root.data_start+root.data_len];
    var updated: u8[>..] = [];
    var clones: u8[>..] = [];
    var value: u8[>..] = [];
    var next = index.strings.len;
    var copied = 0;
    for item,i in index.strings {
        if item.selected == 0 { continue; }
        changes.shared_uses = item.selected;
        let shared = SheetTextCell { sheet:-1,start:item.start,end:item.end,.. };
        let issue = transform_sheet_string(src,shared,STRING_TABLE,attrs,m,changes,value);
        if issue.len > 0 { return issue; }
        changes.shared_uses = 1;
        if value.len == 0 { continue; }
        if item.selected == item.total {
            updated.append(src[copied..item.start]);
            updated.append(value[..]);
            copied = item.end;
        } else {
            index.strings[i].clone = next;
            next++;
            clones.append(value[..]);
        }
        if updated.len+clones.len > opc::MAX_INFLATED { return SHEET_TEXT_LIMIT; }
    }
    if clones.len > 0 {
        let end = index.strings[index.strings.len-1].end;
        updated.append(src[copied..end]);
        updated.append(clones[..]);
        updated.append(src[end..]);
        remove_unique_count(updated[..],out);
    } else if copied > 0 {
        out.append(updated[..]);
        out.append(src[copied..]);
    }
    return "";
}

fn transform_sheets(book: opc::Book&, path: const u8[:], m: office_text::Matcher&, changes: office_text::Changes&,
                    changed_parts: u8[>..]&, all_parts: bool = true) -> const u8[:] {
    changed_parts.clear();
    var sheets = ooxml::SheetList { .. };
    if !ooxml::list_sheets(book,sheets) { return SHEET_TEXT_INVALID; }
    var scope = SheetTextScope { .. };
    let error = sheet_text_scope(path,sheets,scope);
    if error.len > 0 { return error; }
    var index = SheetTextIndex { .. };
    let invalid = sheet_text_index(book,sheets,scope,index,m.placeholders);
    if invalid.len > 0 { return invalid; }

    var staged = opc::Book { .. };
    if changes.limit == 0 { opc::clone_book(book,staged); }
    var modified: i64[>..] = [];
    var updated: u8[>..] = [];
    let failure = transform_shared_table(opc::read(book,STRING_TABLE),index,m,changes,updated);
    if failure.len > 0 { return failure; }
    if updated.len > 0 && changes.limit == 0 {
        if !opc::set_part(staged,STRING_TABLE,updated[..]) { return SHEET_TEXT_LIMIT; }
        modified.push(opc::index(book,STRING_TABLE));
    }
    var cursor = 0;
    var value: u8[>..] = [];
    while cursor < index.cells.len {
        let sheet = index.cells[cursor].sheet;
        let part = ooxml::sheet_part(sheets,sheet);
        let src = opc::read(book,part);
        let root = sheet_xml_root(src);
        let attrs = src[root.data_start..root.data_start+root.data_len];
        var copied = 0;
        updated.clear();
        while cursor < index.cells.len && index.cells[cursor].sheet == sheet {
            let cell = index.cells[cursor];
            cursor++;
            value.clear();
            if cell.shared >= 0 {
                let id = index.strings[cell.shared].clone;
                if id < 0 { continue; }
                format(value,id);
            } else {
                let issue = transform_sheet_string(src,cell,part,attrs,m,changes,value);
                if issue.len > 0 { return issue; }
                if value.len == 0 { continue; }
            }
            if updated.len+cell.start-copied+value.len > opc::MAX_INFLATED { return SHEET_TEXT_LIMIT; }
            updated.append(src[copied..cell.start]);
            updated.append(value[..]);
            copied = cell.end;
        }
        if copied > 0 && changes.limit == 0 {
            updated.append(src[copied..]);
            if !opc::set_part(staged,part,updated[..]) { return SHEET_TEXT_LIMIT; }
            modified.push(opc::index(book,part));
        }
    }
    if changes.occurrence > changes.found { return "use.office.text_occurrence_missing"; }
    if modified.len == 0 { return ""; }
    sort(modified[..]) { a,b => compare(opc::name(book,a),opc::name(book,b)) < 0 }
    for id in modified {
        let key = opc::name(book,id);
        if !all_parts { format(changed_parts,"/",key); break; }
        if changed_parts.len > 0 { changed_parts.push(','); }
        json::format_string(changed_parts,str("/",key)[..]);
    }
    opc::clone_book(staged,book);
    return "";
}
