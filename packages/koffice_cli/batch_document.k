// Apply one checked semantic operation with the format owning its XML edits.
namespace office_batch;
import std;
import json;
import koffice_opc;
import koffice_docx;
import koffice_xlsx;
import koffice_pptx;

fn document(book: opc::Book&, kind: i64, op: json::Node&, cmd: const u8[:], target: const u8[:],
            parent: const u8[:], path: u8[>..]&, portable_xml: bool) -> const u8[:] {
    var node: u8[>..] = [];
    let text = office_dump::string(op,"text");
    let cols = office_dump::number(op,"columns");
    if kind == opc::KIND_WORD {
        if cmd == "set-text" {
            path.append(target);
            return ooxml_edit::set_word_text(book,target,text,node,portable_xml);
        }
        if cmd == "add-paragraph" { return ooxml_edit::insert_paragraph(book,parent,text,path,node,portable_xml); }
        if cmd == "add-table" { return ooxml_rich::insert_word_table(book,parent,office_dump::number(op,"rows"),cols,path,node); }
        if cmd == "add-table-row" { return ooxml_rich::insert_word_row(book,parent,cols,path,node); }
        if cmd == "add-table-cell" { return ooxml_rich::insert_word_cell(book,parent,text,path,node); }
        return "use.office.mutation_type_unsupported";
    }
    if kind != opc::KIND_PRESENTATION { return "use.office.mutation_type_unsupported"; }
    if cmd == "add-slide" { return office_edit::append_slide(book,parent,office_dump::string(op,"title"),path,node); }
    if cmd == "add-shape" { return slide_shapes::add(book,parent,text,914400,0,false,path,node); }
    if cmd == "add-table" { return slide_tables::insert(book,parent,office_dump::number(op,"rows"),cols,path); }
    var edit = slide_tables::Edit { kind:0, text:text, .. };
    if cmd == "add-table-row" {
        edit.kind = slide_tables::ADD_ROW;
        edit.columns = cols;
    } else if cmd == "add-table-column" {
        edit.kind = slide_tables::ADD_COLUMN;
        edit.position.index = office_dump::number(op,"index");
    } else if cmd == "add-table-cell" { edit.kind = slide_tables::ADD_CELL; }
    else if cmd == "set-text" {
        if find(target,"/paragraph[") >= 0 {
            path.append(target);
            let patch = docx_format::RunPatch { .. };
            return slide_format::format_target(book,target,patch,"",0,true,text);
        }
        var table = ooxml::SlideTablePath { .. };
        if !ooxml::slide_table_path(target,table) {
            path.append(target);
            return slide_shapes::set_text(book,target,text,node);
        }
        edit.kind = slide_tables::SET_TEXT;
    } else if cmd == "set-table-column-width" {
        edit.kind = slide_tables::SET_WIDTH;
        edit.width = office_dump::number(op,"widthEmu");
    } else { return "use.office.mutation_type_unsupported"; }
    return slide_tables::apply(book,if starts_with(cmd,"add-") { parent } else { target },edit,path);
}

fn remove(book: opc::Book&, kind: i64, target: const u8[:], op: json::Node&, path: u8[>..]&) -> const u8[:] {
    if kind == opc::KIND_SPREADSHEET {
        if xlsx_ops::conditional_target(target) > 0 { return conditional_rule(book,target,op,false,true,path); }
        if xlsx_ops::validation_target(target) > 0 { return validation_rule(book,target,op,false,true,path); }
        if xlsx_ops::table_target(target) > 0 { return table_rule(book,target,op,false,true,path); }
        if ooxml::named_target(target) { return named_rule(book,target,op,xlsx_ops::NAME_REMOVE,path); }
        if office_edit::filter_target(target,false) { return filter_rule(book,target,op,false,true,path); }
    }
    return office_edit::remove(book,kind,target,path);
}
