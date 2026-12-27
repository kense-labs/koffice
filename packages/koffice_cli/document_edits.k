// CLI commands and atomic batches share the same typed in-memory edits.
// The format packages handle paths and XML. Persistence stays with the caller.
namespace office_edit;
import std;
import koffice_opc;
import koffice_xml;
import koffice_docx;
import koffice_xlsx;
import koffice_pptx;
import koffice_formula;

fn append_slide(book: opc::Book&, parent: const u8[:], title: const u8[:], path: u8[>..]&, node: u8[>..]&) -> const u8[:] {
    if opc::detect_kind(book) != opc::KIND_PRESENTATION { return "use.office.mutation_type_unsupported"; }
    if parent != "/" { return "use.office.mutation_path_unsupported"; }
    if !xml_dom::valid_text(title) { return "use.office.text_invalid"; }
    var slides = ooxml::SheetList { .. };
    if slide_save::apply(book,true,0,title,true) && ooxml::list_slides(book,slides) {
        format(path,"/slide[",slides.items.len,"]");
        if ooxml::get_node_json(book,path[..],1,node) { return ""; }
    }
    return "use.office.add_failed";
}

fn arrange(book: opc::Book&, kind: i64, target: const u8[:], parent: const u8[:], name: const u8[:],
           position: ooxml_rich::BlockPosition, copy: bool, path: u8[>..]&, changed: bool&) -> const u8[:] {
    if kind == opc::KIND_SPREADSHEET {
        if xlsx_arrange::row_number(target) == 0 {
            return xlsx_ops::arrange_sheet(book,target,parent,name,position,copy,path,changed);
        }
        if name.len > 0 { return "use.office.mutation_option_unsupported"; }
        var second: u8[>..] = [];
        return xlsx_arrange::edit(book,if copy { "copy" } else { "move" },target,parent,position,"",path,second,changed);
    }
    if kind == opc::KIND_WORD {
        var second: u8[>..] = [];
        return word_arrange::edit(book,if copy { "copy" } else { "move" },target,parent,position,"",path,second,changed);
    }
    if !table_child(target) {
        var second: u8[>..] = [];
        return slide_arrange::edit(book,if copy { "copy" } else { "move" },target,parent,position,"",path,second,changed);
    }
    let edit = slide_tables::Edit { kind:if copy { slide_tables::COPY } else { slide_tables::MOVE },
                                    parent:parent, position:position, .. };
    return slide_tables::apply(book,target,edit,path);
}

fn table_child(target: const u8[:]) -> bool {
    var table = ooxml::SlideTablePath { .. };
    return ooxml::slide_table_path(target,table) && (table.row > 0 || table.col > 0);
}

fn swap(book: opc::Book&, kind: i64, target: const u8[:], other: const u8[:],
        first: u8[>..]&, second: u8[>..]&) -> const u8[:] {
    if kind == opc::KIND_SPREADSHEET {
        var changed = false;
        let placement = ooxml_rich::BlockPosition { .. };
        return xlsx_arrange::edit(book,"swap",target,"",placement,other,first,second,changed);
    }
    if kind == opc::KIND_WORD {
        var changed = false;
        let placement = ooxml_rich::BlockPosition { .. };
        return word_arrange::edit(book,"swap",target,"",placement,other,first,second,changed);
    }
    if kind == opc::KIND_PRESENTATION {
        let position = ooxml_rich::BlockPosition { anchor:other, .. };
        if !table_child(target) {
            var changed = false;
            return slide_arrange::edit(book,"swap",target,"",position,other,first,second,changed);
        }
        let edit = slide_tables::Edit { kind:slide_tables::SWAP, position:position, .. };
        var swapped: u8[>..] = [];
        let issue = slide_tables::apply(book,target,edit,swapped);
        if issue.len > 0 { return issue; }
    } else { return "use.office.mutation_type_unsupported"; }
    first.append(other);
    second.append(target);
    return "";
}

fn remove(book: opc::Book&, kind: i64, target: const u8[:], path: u8[>..]&) -> const u8[:] {
    let last = target[rfind(target,"/")+1..];
    if last == "hyperlink" || ooxml::parse_one_based_index(last,"hyperlink[") > 0 {
        let link = ooxml::Hyperlink { .. };
        var removed: u8[>..] = [];
        path.append(target);
        return hyperlink(book,kind,target,link,true,removed);
    }
    if ooxml::comment_path(target) {
        var edit = ooxml::CommentEdit { .. };
        var removed: u8[>..] = [];
        path.append(target);
        return ooxml::edit_comment(book,"remove",target,edit,removed);
    }
    if ooxml::picture_path(target) || (starts_with(target,"/body/") && find(target,"/r[") >= 0) {
        var picture = false;
        let issue = ooxml::remove_picture(book,target,picture);
        if issue.len > 0 { return issue; }
        if picture { path.append(target); return ""; }
    }
    if kind == opc::KIND_WORD {
        var changed = false;
        var second: u8[>..] = [];
        let placement = ooxml_rich::BlockPosition { .. };
        return word_arrange::edit(book,"remove",target,"",placement,"",path,second,changed);
    }
    if kind == opc::KIND_SPREADSHEET {
        var handled = false;
        let spill = xlsx_ops::remove_spill_anchor(book,target,handled);
        if spill.len > 0 { return spill; }
        if handled { path.append(target); return ""; }
        if ends_with(target,"/freeze") { return xlsx_ops::freeze(book,target[..target.len-7],0,0,"",true,path); }
        if ends_with(target,"/sort") {
            var plan = xlsx_ops::SortPlan { .. };
            if !xlsx_ops::sort_state_node(book,target[..target.len-5],plan,true) { return "use.office.node_not_found"; }
            path.append(target);
            return "";
        }
        var changed = false;
        var second: u8[>..] = [];
        let placement = ooxml_rich::BlockPosition { .. };
        return xlsx_arrange::edit(book,"remove",target,"",placement,"",path,second,changed);
    }
    path.append(target);
    if kind == opc::KIND_PRESENTATION {
        var table = ooxml::SlideTablePath { .. };
        if !ooxml::slide_table_path(target,table) {
            let placement = ooxml_rich::BlockPosition { .. };
            var first: u8[>..] = [];
            var second: u8[>..] = [];
            var changed = false;
            return slide_arrange::edit(book,"remove",target,"",placement,"",first,second,changed);
        }
        let edit = slide_tables::Edit { kind:slide_tables::REMOVE, .. };
        var removed: u8[>..] = [];
        return slide_tables::apply(book,target,edit,removed);
    }
    return "use.office.mutation_type_unsupported";
}

fn hyperlink(book: opc::Book&, kind: i64, target: const u8[:], link: const ooxml::Hyperlink&,
             remove: bool, path: u8[>..]&) -> const u8[:] {
    if kind == opc::KIND_SPREADSHEET { return xlsx_ops::write_hyperlink(book,target,link,remove,path); }
    if kind == opc::KIND_WORD { return ooxml::write_word_hyperlink(book,target,link,remove,path); }
    if kind == opc::KIND_PRESENTATION { return slide_links::write(book,target,link,remove,path); }
    return "use.office.hyperlink_owner_unsupported";
}

fn filter_target(path: const u8[:], aliases: bool) -> bool {
    let lower = formula::lower_ascii(path);
    return ends_with(lower[..],"/autofilter") ||
           (aliases && (ends_with(lower[..],"/auto-filter") || ends_with(lower[..],"/filter")));
}

fn column_number(letters: const u8[:]) -> i64 {
    if letters.len == 0 || letters.len > 3 { return 0; }
    var col = 0;
    for ch in letters {
        let u = if ch >= 'a' && ch <= 'z' { ch-32 } else { ch };
        if u < 'A' || u > 'Z' { return 0; }
        col = col*26+(u-'A'+1);
    }
    return if col > 16384 { 0 } else { col };
}

fn shift(book: opc::Book&, cmd: const u8[:], sheet: const u8[:], start: const u8[:], count: i64, path: u8[>..]&) -> const u8[:] {
    let rows = ends_with(cmd,"rows");
    let n,ok = parse_int(start);
    let index = if ok { n } else { column_number(start) };
    if rows && !ok { return "use.cli.invalid_usage"; }
    if !rows && !ok && index == 0 { return "use.office.spreadsheet_column_invalid"; }
    return xlsx_ops::shift_structure(book,sheet,rows,index,count,starts_with(cmd,"insert-"),path);
}

fn move_sheet(book: opc::Book&, target: const u8[:], position: i64, path: u8[>..]&) -> const u8[:] {
    var sheets = ooxml::SheetList { .. };
    if opc::detect_kind(book) != opc::KIND_SPREADSHEET { return "use.office.mutation_type_unsupported"; }
    if !ooxml::list_sheets(book,sheets) { return "use.office.spreadsheet_sheet_invalid"; }
    if position < 1 || position > sheets.items.len { return "use.office.spreadsheet_sheet_position_invalid"; }
    var changed = false;
    let pos = ooxml_rich::BlockPosition { index:position-1, .. };
    let source = if starts_with(target,"/") { str(target) } else { str("/",target) };
    return xlsx_ops::arrange_sheet(book,source[..],"","",pos,false,path,changed);
}
