// Worksheet links are metadata. Creating a new single-cell owner may also
// require a text cell, but existing values and formulas must stay untouched.
namespace xlsx_ops;
import std;
import encoding.xml;
import koffice_docx;
import koffice_formula;
import koffice_opc;
import koffice_xml;
import .ops;
import .merges;
import .sheet_io;
import .set_cells;
import .delimited;
import .validation;

const SHEET_LINK_INVALID: const u8[:] = "use.office.spreadsheet_hyperlink_invalid";
const SHEET_LINK_MISSING: const u8[:] = "use.office.node_not_found";
const SHEET_LINK_OWNER: const u8[:] = "use.office.hyperlink_owner_unsupported";

fn hyperlink_area(src: const u8[:], target: const u8[:], sheet: const u8[:], tail: const u8[:],
                  remove: bool, area: ooxml::CellRect&) -> const u8[:] {
    if ooxml::sheet_hyperlink_path(target) {
        var links = ooxml::SheetLinks { .. };
        if !ooxml::read_sheet_links(src,links) { return if links.invalid_ref { "use.office.spreadsheet_cell_reference_invalid" } else { SHEET_LINK_INVALID }; }
        let index = ooxml::sheet_link_index(links,sheet,target);
        if index >= 0 { area = links.items[index].rect; return ""; }
    }
    if remove { return SHEET_LINK_MISSING; }
    let address = if ends_with(tail,"/hyperlink") { tail[..tail.len-10] } else { tail };
    if address.len == 0 || contains(address,'/') { return SHEET_LINK_OWNER; }
    if !ooxml::parse_rect(address,area) { return "use.office.spreadsheet_cell_reference_invalid"; }
    return "";
}

fn hyperlink_fragment(old: const u8[:], p: const u8[:], ref: const u8[:], link: const ooxml::Hyperlink&,
                      old_key: const u8[:], prefix: const u8[:], id: const u8[:], out: u8[>..]&) {
    var parser = xml::parser_new(old);
    let t = xml::next_token(parser);
    if old.len > 0 {
        let attrs = old[t.data_start..t.data_start+t.data_len];
        format(out,"<",old[t.name_start..t.name_start+t.name_len]);
        var name: u8[>..] = [];
        var value: u8[>..] = [];
        var pos = 0;
        var before = 0;
        while xml::next_attr(attrs,pos,name,value) {
            let owned = name[..] == "location" || name[..] == "display" || name[..] == "tooltip" ||
                        name[..] == old_key;
            if !owned { format(out," ",trim(attrs[before..pos])); }
            before = pos;
        }
    } else { format(out,"<",p,"hyperlink ref=\"",ref,"\""); }
    if link.external { validation_attr(out,str(prefix,":id")[..],id); }
    else { validation_attr(out,"location",link.target[..]); }
    if link.has_display { validation_attr(out,"display",link.display[..]); }
    if link.has_tooltip { validation_attr(out,"tooltip",link.tooltip[..]); }
    if old.len > 0 && t.kind == xml::TOK_START_ELEM { out.append(old[parser.pos-1..]); }
    else { out.append("/>"); }
}

fn remove_sheet_link(src: const u8[:], group: xml_dom::Span, item: xml_dom::Span, last: bool, out: u8[>..]&) {
    // When the collection also owns vendor metadata, retain its untouched XML.
    let empty = last && trim(ooxml::validation_attrs(src[group.start..group.end])).len == 0 &&
                trim(src[group.inner_start..item.start]).len == 0 && trim(src[item.end..group.inner_end]).len == 0;
    xml_dom::replace_span(src,if empty { group } else { item },"",out);
}

fn edit_sheet_link(book: opc::Book&, part: const u8[:], sheet: const u8[:], area: ooxml::CellRect,
                   link: const ooxml::Hyperlink&, remove: bool, path: u8[>..]&) -> const u8[:] {
    var prepared: u8[>..] = [];
    var prefix: u8[>..] = [];
    if !remove && link.external {
        let issue = ooxml::hyperlink_namespace(opc::read(book,part),"r",ooxml::hyperlink_rel_ns(book),prefix,prepared);
        if issue.len > 0 { return issue; }
    } else { prepared.append(opc::read(book,part)); }
    let src = prepared[..];
    var roots: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"worksheet",1,roots) || roots.len != 1 { return SHEET_LINK_INVALID; }
    let root = roots[0];
    let p = xlsx_io::prefix(src[root.start..root.end]);
    var links = ooxml::SheetLinks { .. };
    if !ooxml::read_sheet_links(src,links) { return if links.invalid_ref { "use.office.spreadsheet_cell_reference_invalid" } else { SHEET_LINK_INVALID }; }
    var index = -1;
    var old = xml_dom::Span { .. };
    var old_key: u8[>..] = [];
    var old_id: u8[>..] = [];
    for item,i in links.items {
        if !ooxml::overlaps(item.rect,area) { continue; }
        if index < 0 && ooxml::same_rect(item.rect,area) {
            index = i;
            old = item.span;
            old_key.append(links.ids[item.field..item.rid]);
            old_id.append(links.ids[item.rid..item.end]);
        } else if !remove { return "use.office.hyperlink_range_conflict"; }
    }
    var out: u8[>..] = [];
    if remove {
        if index < 0 { return SHEET_LINK_MISSING; }
        remove_sheet_link(src,links.group,old,links.items.len == 1,out);
        path.append(ooxml::sheet_link_path(sheet,links.items[index])[..]);
    } else {
        var id: u8[>..] = [];
        if link.external {
            let error = ooxml::ensure_hyperlink_rel(book,part,old_id[..],"hyperlink",link.target[..],true,id);
            if error.len > 0 { return error; }
        }
        let ref = ooxml::rect_ref(area);
        var child: u8[>..] = [];
        hyperlink_fragment(src[old.start..old.end],p,ref[..],link,old_key[..],prefix[..],id[..],child);
        if index >= 0 { xml_dom::replace_span(src,old,child[..],out); }
        else if links.group.end > 0 { xlsx_io::insert_child(src,links.group,links.group.inner_end,child[..],out); }
        else {
            let entry = str("<",p,"hyperlinks>",child[..],"</",p,"hyperlinks>");
            xlsx_io::insert_child(src,root,worksheet_position(src,root,false),entry[..],out);
        }
        var edited = ooxml::SheetLinks { .. };
        if !ooxml::read_sheet_links(out[..],edited) { return SHEET_LINK_INVALID; }
        let at = if index >= 0 { index } else { links.items.len };
        if at >= edited.items.len { return SHEET_LINK_INVALID; }
        let saved = edited.items[at];
        if !ooxml::same_rect(saved.rect,area) || edited.ids[saved.rid..saved.end] != id[..] { return SHEET_LINK_INVALID; }
        path.append(ooxml::sheet_link_path(sheet,saved)[..]);
    }
    if !xml_dom::validate(out[..]) || !opc::set_part(book,part,out[..]) { return SHEET_LINK_INVALID; }
    return ooxml::remove_hyperlink_rel(book,part,old_id[..]);
}

fn write_hyperlink(book: opc::Book&, target: const u8[:], link: const ooxml::Hyperlink&, remove: bool,
                   path: u8[>..]&) -> const u8[:] {
    path.clear();
    if !remove {
        let issue = ooxml::validate_hyperlink(link);
        if issue.len > 0 { return issue; }
    }
    if !starts_with(target,"/") { return "use.office.path_invalid"; }
    let slash = find(target[1..],"/")+1;
    if slash < 1 { return SHEET_LINK_MISSING; }
    if slash == 1 { return SHEET_LINK_OWNER; }
    var part: u8[>..] = [];
    let id = find_sheet_part(book,target[..slash],part);
    if id < 0 { return SHEET_LINK_MISSING; }
    var sheets = ooxml::SheetList { .. };
    if !ooxml::list_sheets(book,sheets) { return SHEET_LINK_INVALID; }
    let sheet = ooxml::sheet_name(sheets,id);
    var area = ooxml::CellRect { .. };
    let error = hyperlink_area(opc::read(book,part[..]),target,sheet,target[slash+1..],remove,area);
    if error.len > 0 { return error; }
    var next = opc::Book { .. };
    opc::clone_book(book,next);
    if !remove && area.top == area.bottom && area.left == area.right {
        // Semantic reads can synthesize an empty cell for an absent address.
        // A hyperlink owner, however, must exist in the worksheet XML.
        let address = ooxml::rect_ref(area);
        let src = opc::read(next,part[..]);
        var cells: ooxml::SheetCellRef[>..] = [];
        if !ooxml::sheet_cells(src,cells) { return SHEET_LINK_INVALID; }
        var exists = false;
        for sp in cells {
            if sp.row == area.top && sp.col == area.left { exists = true; break; }
        }
        if !exists {
            let cell = str("/",sheet,"/",address[..]);
            var node: u8[>..] = [];
            let display = if link.has_display { link.display[..] } else { link.target[..] };
            var patch = CellFormat { .. };
            var result = CellEditResult { .. };
            let issue = set_cells(next,cell[..],patch,TEXT_VALUE,display,-1,result,node);
            if issue.len > 0 { return issue; }
        }
    }
    let issue = edit_sheet_link(next,part[..],sheet,area,link,remove,path);
    if issue.len > 0 { return issue; }
    opc::clone_book(next,book);
    return "";
}
