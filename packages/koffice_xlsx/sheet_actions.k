// Typed CLI updates and workbook-level mutations. Resolve worksheet identity
// through relationships even after copies have changed display order.
namespace xlsx_ops;
import std;
import encoding.xml;
import text.unicode;
import koffice_policy;
import koffice_xml;
import koffice_opc;
import koffice_docx;
import koffice_formula;
import .ops;
import .workbook;
import .sheet_io;
import .sheet_copy;
import .sheet_reference;

fn set_boolean(book: opc::Book&, path: const u8[:], value: bool, node: u8[>..]&) -> const u8[:] {
    if path.len < 4 || path[0] != '/' { return "use.office.path_invalid"; }
    let slash = find(path[1..],"/") + 1;
    if slash <= 1 { return "use.office.path_invalid"; }
    let row,col,valid = formula::parse_a1(path[slash+1..]);
    if !valid { return "use.office.spreadsheet_cell_reference_invalid"; }
    var part: u8[>..] = [];
    let sheet = find_sheet_part(book,path[..slash],part);
    if sheet < 0 { return "use.office.node_not_found"; }
    var sheets = ooxml::SheetList { .. };
    if !ooxml::list_sheets(book,sheets) { return "use.office.package_invalid"; }
    let name = ooxml::sheet_name(sheets,sheet);
    var calc = formula::Workbook { .. };
    var out: u8[>..] = [];
    if formula::add_sheet(calc,name) != 0 ||
       !formula::set_cell_value(calc,0,row,col,formula::val_bool(value)) ||
       !xlsx_io::patch_cell(opc::read(book,part[..]),calc,0,false,out) ||
       !xml_dom::validate(out[..]) || !opc::set_part(book,part[..],out[..]) { return "use.office.set_failed"; }
    var canonical = str("/",name,"/");
    make_a1(row,col,canonical);
    if !ooxml::get_node_json(book,canonical[..],0,node) { return "use.office.set_failed"; }
    return "";
}

fn shifted_tab(index: i64, source: i64, at: i64, moving: bool) -> i64 {
    if !moving { return if index >= at { index+1 } else { index }; }
    if index == source { return at; }
    if index > source && index <= at { return index-1; }
    if index < source && index >= at { return index+1; }
    return index;
}

// Preserve the current tab and all existing name scopes after insertion or movement.
fn shift_tab_indices(wb: const u8[:], source_index: i64, at: i64, out: u8[>..]&, moving: bool = false) -> bool {
    var parser = xml::parser_new(wb);
    var previous = 0;
    var nest = xml_dom::Nest { .. };
    var workbook_ns: u8[>..] = [];
    let implicit = shifted_tab(0,source_index,at,moving);
    var has_views = false;
    loop {
        let tok = xml::next_token(parser);
        let depth = nest.names.len;
        if !xml_dom::step_nest(nest,wb,tok) { return false; }
        if tok.kind == xml::TOK_EOF { break; }
        if depth == 0 && tok.kind == xml::TOK_START_ELEM {
            workbook_ns.append(ooxml::validation_namespace(wb,tok)[..]);
        }
        if tok.kind != xml::TOK_SELF_CLOSE && tok.kind != xml::TOK_START_ELEM { continue; }
        let name = xml_dom::local_name(wb[tok.name_start..tok.name_start+tok.name_len]);
        // bookViews is optional and precedes sheets in the workbook schema.
        if depth == 1 && implicit > 0 && (name == "bookViews" || name == "sheets") &&
           ooxml::filter_namespace(wb,tok,nest.names[..1],"")[..] == workbook_ns[..] {
            if name == "bookViews" { has_views = true; }
            else if !has_views {
                let prefix = xml_dom::tag_prefix(wb[nest.names[0].name_start-1..]);
                previous = tok.name_start-1;
                format(out,wb[..previous],"<",prefix,"bookViews><",prefix,"workbookView activeTab=\"",
                    implicit,"\" firstSheet=\"",implicit,"\"/></",prefix,"bookViews>");
            }
        }
        if depth != 2 { continue; }
        if name != "workbookView" && name != "definedName" { continue; }
        let owner = nest.names[1];
        let container = wb[owner.name_start..owner.name_start+owner.name_len];
        if xml_dom::local_name(container) != (if name == "definedName" { "definedNames" } else { "bookViews" }) { continue; }
        if ooxml::filter_namespace(wb,owner,nest.names[..1],"")[..] != workbook_ns[..] ||
           ooxml::filter_namespace(wb,tok,nest.names[..depth],"")[..] != workbook_ns[..] { continue; }
        let attrs = wb[tok.data_start..tok.data_start+tok.data_len];
        if name == "workbookView" && implicit > 0 {
            let active = xml_dom::get_attr(attrs,"activeTab","\x00");
            let first = xml_dom::get_attr(attrs,"firstSheet","\x00");
            if active[..] == "\x00" || first[..] == "\x00" {
                let end = tok.name_start+tok.name_len;
                out.append(wb[previous..end]);
                previous = end;
                if active[..] == "\x00" { format(out," activeTab=\"",implicit,"\""); }
                if first[..] == "\x00" { format(out," firstSheet=\"",implicit,"\""); }
            }
        }
        var cursor = 0;
        var key: u8[>..] = [];
        var value: u8[>..] = [];
        while cursor < attrs.len {
            let start = cursor;
            if !xml::next_attr(attrs,cursor,key,value) { break; }
            if name == "definedName" {
                if key[..] != "localSheetId" { continue; }
            } else if key[..] != "firstSheet" && key[..] != "activeTab" { continue; }
            let index,valid = parse_int(value[..]);
            if !valid || index < 0 || index > 4294967294 {
                return false;
            }
            let updated = shifted_tab(index,source_index,at,moving);
            if updated == index { continue; }
            format(out,wb[previous..tok.data_start+start]," ",key[..],"=\"",updated,"\"");
            previous = tok.data_start + cursor;
        }
    }
    out.append(wb[previous..]);
    return true;
}

fn copy_sheet(book: opc::Book&, src_sel: const u8[:], name: const u8[:], position: i64 = 0) -> bool {
    return copy_sheet_error(book,src_sel,name,position).len == 0;
}

fn new_sheet_name(name: const u8[:]) -> bool {
    if name.len == 0 || name.len > 124 || name[0] == '\'' || name[name.len-1] == '\'' ||
       !unicode::valid_utf8(name) { return false; }
    var count = 0;
    each_utf8(name) { cp =>
        if cp < 32 || (cp >= 127 && cp <= 159) || cp == ':' || cp == '\\' || cp == '/' || cp == '?' ||
           cp == '*' || cp == '[' || cp == ']' { return false; }
        count++;
    }
    return policy::xlsx_sheet_name_len_ok(count);
}

fn add_sheet(book: opc::Book&, name: const u8[:]) -> const u8[:] {
    return insert_sheet(book,"",name,0,false);
}

// Zero is the omitted-position sentinel. The CLI rejects explicit zero.
fn copy_sheet_error(book: opc::Book&, src_sel: const u8[:], name: const u8[:], position: i64) -> const u8[:] {
    return insert_sheet(book,src_sel,name,position,true);
}

fn insert_sheet(book: opc::Book&, src_sel: const u8[:], name: const u8[:], position: i64, copying: bool) -> const u8[:] {
    let invalid = "use.office.spreadsheet_sheet_invalid";
    if opc::detect_kind(book) != opc::KIND_SPREADSHEET { return "use.office.mutation_type_unsupported"; }
    if !new_sheet_name(name) { return "use.office.spreadsheet_sheet_name_invalid"; }
    var source: u8[>..] = [];
    var src = -1;
    if copying {
        src = find_sheet_part(book,src_sel,source);
        if src < 0 || src_sel.len == 0 || src_sel == "/" { return "use.office.node_not_found"; }
    }
    var sheets = ooxml::SheetList { .. };
    if !ooxml::list_sheets(book,sheets) { return invalid; }
    let folded = formula::lower_ascii(name);
    for i in sheets.items.len {
        if formula::lower_ascii(ooxml::sheet_name(sheets,i))[..] == folded[..] {
            return "use.office.spreadsheet_sheet_exists";
        }
    }
    let pos = if !copying { sheets.items.len+1 } else if position == 0 { src + 2 } else { position };
    if pos < 1 || pos > sheets.items.len + 1 { return "use.office.spreadsheet_sheet_position_invalid"; }

    let wb = opc::read(book,"xl/workbook.xml");
    let rels = opc::read(book,"xl/_rels/workbook.xml.rels");
    let types = opc::read(book,"[Content_Types].xml");
    var tags: xml_dom::Span[>..] = [];
    var group: xml_dom::Span[>..] = [];
    var roots: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(rels,"Relationships",1,roots) || roots.len != 1 ||
       roots[0].inner_end == roots[0].end { return invalid; }
    let r_end = roots[0].inner_end;
    let r_ns = xml_dom::tag_prefix(rels[roots[0].start..]);
    if !xml_dom::find_spans_at_depth(types,"Types",1,roots) || roots.len != 1 ||
       roots[0].inner_end == roots[0].end { return invalid; }
    let c_end = roots[0].inner_end;
    let c_ns = xml_dom::tag_prefix(types[roots[0].start..]);
    if !xml_dom::find_spans_at_depth(wb,"sheets",2,group) || group.len != 1 ||
       !xml_dom::find_spans_at_depth(wb,"sheet",3,tags) || tags.len != sheets.items.len { return invalid; }

    var id = 1;
    for tag in tags {
        let number,ok = parse_int(xlsx_io::attr(wb[tag.start..tag.end],"sheetId")[..]);
        if !ok || number <= 0 || number >= 4294967295 { return invalid; }
        id = max(id,number+1);
    }
    var number = 1;
    while opc::index(book,str("xl/worksheets/sheet",number,".xml")) >= 0 ||
          opc::index(book,str("xl/worksheets/_rels/sheet",number,".xml.rels")) >= 0 { number++; }
    let native = !copying && native_template::matches(book);
    var rid: u8[>..] = [];
    if native {
        if !xml_dom::find_spans_at_depth(rels,"Relationship",2,roots) { return invalid; }
        var used: bool[>..] = [];
        used.resize(min(roots.len,opc::MAX_PARTS)+2,false);
        for link in roots {
            let value = xlsx_io::attr(rels[link.start..link.end],"Id");
            if starts_with(value[..],"rId") { ooxml::mark_part_number(value[3..],used); }
        }
        let slot = ooxml::free_part_number(used[..]);
        if slot == 0 { return "use.office.relationship_id_exhausted"; }
        format(rid,"rId",slot);
    } else {
        while find(rels,str("rIdSheet",id,"\"")) >= 0 ||
              find(rels,str("rIdSheet",id,"'")) >= 0 { id++; }
        format(rid,"rIdSheet",id);
    }
    if id > 4294967295 { return invalid; }
    let part = str("xl/worksheets/sheet",number,".xml");
    let insert = if pos > tags.len { group[0].inner_end } else { tags[pos-1].start };
    let ns = xml_dom::tag_prefix(wb[group[0].start..]);
    var state: u8[>..] = [];
    if copying { state.append(xlsx_io::attr(wb[tags[src].start..tags[src].end],"state")[..]); }
    if state.len > 0 && state[..] != "visible" && state[..] != "hidden" && state[..] != "veryHidden" { return invalid; }
    let rel_ns = ooxml::hyperlink_rel_ns(book);
    let rel_prefix = if ns == "r:" { "rid" } else { "r" };
    var updated: u8[>..] = [];
    let decl = str(" xmlns:",rel_prefix,"=\"",rel_ns,"\"");
    format(updated,wb[..insert],"<",ns,"sheet");
    if native { updated.append(decl[..]); }
    updated.append(" name=\"");
    escape_xml_into(name,updated);
    format(updated,"\" sheetId=\"",id,"\"");
    if state.len > 0 { format(updated," state=\"",state[..],"\""); }
    if !native { updated.append(decl[..]); }
    format(updated," ",rel_prefix,":id=\"",rid[..],"\"/>",wb[insert..]);
    var adjusted: u8[>..] = [];
    if !shift_tab_indices(updated[..],src,pos-1,adjusted) { return "use.office.spreadsheet_sheet_copy_unsupported"; }
    let new_rels = str(rels[..r_end],"<",r_ns,"Relationship Id=\"",rid[..],
        "\" Type=\"",rel_ns,"/worksheet\" Target=\"",
        part[3..],"\"/>",rels[r_end..]);
    var stage = opc::Book { .. };
    opc::clone_book(book,stage);
    var extra_types: u8[>..] = [];
    var workbook: u8[>..] = [];
    if copying {
        let error = copy_worksheet(book,stage,sheets,src,part[..],name,pos-1,adjusted[..],workbook,extra_types);
        if error.len > 0 { return error; }
    } else {
        let main = if rel_ns == opc::R { markup::XL_NS } else { "http://purl.oclc.org/ooxml/spreadsheetml/main" };
        let blank = str(opc::XML,"<worksheet xmlns=\"",main,"\"><dimension ref=\"A1\"/>",
            "<sheetViews><sheetView workbookViewId=\"0\"/></sheetViews><sheetFormatPr defaultRowHeight=\"15\"/><sheetData/>",
            "<pageMargins left=\"0.7\" right=\"0.7\" top=\"0.75\" bottom=\"0.75\" header=\"0.3\" footer=\"0.3\"/></worksheet>");
        if !opc::set_part(stage,part[..],blank[..]) { return invalid; }
        workbook.append(adjusted[..]);
    }
    let new_types = str(types[..c_end],"<",c_ns,"Override PartName=\"/",part[..],
        "\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>",
        extra_types[..],types[c_end..]);
    if !xml_dom::validate(workbook[..]) || !opc::set_part(stage,"xl/workbook.xml",workbook[..]) ||
       !opc::set_part(stage,"xl/_rels/workbook.xml.rels",new_rels[..]) ||
       !opc::set_part(stage,"[Content_Types].xml",new_types[..]) { return invalid; }
    if copying && !discard_sheet_chain(stage) { return invalid; }
    var verified: u8[>..] = [];
    if find_sheet_part(stage,name,verified) != pos-1 || verified[..] != part[..] { return invalid; }
    opc::clone_book(stage,book);
    return "";
}

// Tab order and localSheetId are zero-based. Only the dedicated move-sheet
// and copy-sheet commands use a one-based position.
fn arrange_sheet(book: opc::Book&, path: const u8[:], parent: const u8[:], name: const u8[:],
                 pos: ooxml_rich::BlockPosition, copy: bool, result: u8[>..]&, changed: bool&) -> const u8[:] {
    if parent.len > 0 && parent != "/" { return "use.office.mutation_parent_unsupported"; }
    if path.len <= 1 || path[0] != '/' || find(path[1..],"/") >= 0 { return "use.office.mutation_path_unsupported"; }
    if copy && name.len == 0 { return "use.office.spreadsheet_copy_name_required"; }
    var sheets = ooxml::SheetList { .. };
    var part: u8[>..] = [];
    let src = find_sheet_part(book,path,part);
    if src < 0 || !ooxml::list_sheets(book,sheets) { return "use.office.node_not_found"; }
    let remaining = sheets.items.len-(if copy { 0 } else { 1 });
    var slot = pos.index;
    if pos.anchor.len > 0 {
        if pos.anchor.len <= 1 || pos.anchor[0] != '/' || find(pos.anchor[1..],"/") >= 0 { return "use.office.mutation_path_unsupported"; }
        slot = find_sheet_part(book,pos.anchor,part);
        if slot < 0 { return "use.office.node_not_found"; }
        if copy || slot != src {
            if !copy && slot > src { slot--; }
            if pos.after { slot++; }
        }
    } else if slot < 0 { slot = if copy { src+1 } else { remaining }; }
    if slot > remaining { return "use.office.position_invalid"; }
    if copy {
        let issue = copy_sheet_error(book,path,name,slot+1);
        if issue.len > 0 { return issue; }
        format(result,"/",name);
    } else {
        if !reorder_sheet(book,sheets.items.len,src,slot) { return "use.office.spreadsheet_sheet_invalid"; }
        format(result,"/",ooxml::sheet_name(sheets,src));
    }
    changed = copy || slot != src;
    return "";
}

fn move_sheet(book: opc::Book&, sheet_sel: const u8[:], target_pos1: i64) -> bool {
    if sheet_sel.len == 0 || sheet_sel == "/" { return false; }
    var sheets = ooxml::SheetList { .. };
    if !ooxml::list_sheets(book,sheets) || target_pos1 < 1 || target_pos1 > sheets.items.len { return false; }
    var part: u8[>..] = [];
    let src = find_sheet_part(book,sheet_sel,part);
    return src >= 0 && reorder_sheet(book,sheets.items.len,src,target_pos1-1);
}

fn reorder_sheet(book: opc::Book&, count: i64, source: i64, target: i64) -> bool {
    if source == target { return true; }
    let wb = opc::read(book,"xl/workbook.xml");
    var groups: xml_dom::Span[>..] = [];
    var tabs: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(wb,"sheets",2,groups) || groups.len != 1 { return false; }
    let group = groups[0];
    let src = wb[group.start..group.end];
    if !xml_dom::find_spans_at_depth(src,"sheet",2,tabs) || tabs.len != count { return false; }
    var reordered: u8[>..] = [];
    var cursor = 0;
    for i in 0..count {
        var from = i;
        if i == target { from = source; }
        else if source < target && i >= source && i < target { from++; }
        else if source > target && i > target && i <= source { from--; }
        reordered.append(wb[cursor..group.start+tabs[i].start]);
        reordered.append(src[tabs[from].start..tabs[from].end]);
        cursor = group.start+tabs[i].end;
    }
    reordered.append(wb[cursor..]);
    var adjusted: u8[>..] = [];
    return shift_tab_indices(reordered[..],source,target,adjusted,true) &&
           xml_dom::validate(adjusted[..]) && opc::set_part(book,"xl/workbook.xml",adjusted[..]);
}
