// Decode the two native format objects. Missing booleans leave the property
// untouched. An explicit false clears it, even when the base style is shared.
namespace office_batch;
import std;
import json;
import koffice_opc;
import koffice_docx;
import koffice_xlsx;
import koffice_pptx;

fn optional_bit(data: json::Node?, key: const u8[:]) -> i64 {
    let b,ok = json::as_bool(json::member(data,key));
    return if !ok { -1 } else if b { 1 } else { 0 };
}

fn set_format(book: opc::Book&, kind: i64, target: const u8[:], data: json::Node?, cell_format: bool) -> const u8[:] {
    guard data else { return office_dump::INVALID; }
    var cell = xlsx_ops::CellFormat { .. };
    var node: u8[>..] = [];
    if cell_format {
        if kind != opc::KIND_SPREADSHEET { return "use.office.mutation_type_unsupported"; }
        let error = decode_cell_format(data,cell);
        if error.len > 0 { return error; }
        return xlsx_ops::format_cell(book,target,cell,node);
    }
    var patch = docx_format::RunPatch { .. };
    patch.bold = optional_bit(data,"bold");
    patch.italic = optional_bit(data,"italic");
    patch.strike = optional_bit(data,"strikethrough");
    patch.double_strike = optional_bit(data,"doubleStrikethrough");
    let underline = office_dump::string(data,"underline");
    if underline.len > 0 { patch.underline = if underline == "none" { 0 } else if underline == "single" { 1 } else { 2 }; }
    if json::member(data,"fontFamily") && !docx_format::set_family(patch,office_dump::string(data,"fontFamily")) {
        return "use.office.font_family_invalid";
    }
    if json::member(data,"language") && !docx_format::set_language(patch,office_dump::string(data,"language")) {
        return "use.office.language_invalid";
    }
    if json::member(data,"highlight") && !docx_format::set_highlight(patch,office_dump::string(data,"highlight")) { return office_dump::INVALID; }
    if json::member(data,"textCase") && !docx_format::set_case(patch,office_dump::string(data,"textCase")) { return office_dump::INVALID; }
    if json::member(data,"script") && !docx_format::set_script(patch,office_dump::string(data,"script")) { return office_dump::INVALID; }
    var color: u8[>..] = [];
    if !office_dump::decode_rgb(json::member(data,"textColor"),color) { return office_dump::INVALID; }
    patch.color.append(color[..]);
    let size = office_dump::number(data,"fontSizeCentipoints");
    if size >= 0 && (size < 100 || size > 40000) { return "use.office.font_size_invalid"; }
    let align = office_dump::string(data,"alignment");
    let run_format = docx_format::has_style(patch) || size > 0;
    if !run_format && align.len == 0 { return "use.office.text_format_empty"; }
    if kind == opc::KIND_SPREADSHEET {
        let issue = xlsx_ops::set_font(cell,patch,max(0,size));
        if issue.len > 0 { return issue; }
        cell.horizontal.append(align);
        return xlsx_ops::format_cell(book,target,cell,node);
    }
    if kind == opc::KIND_PRESENTATION {
        return slide_format::format_target(book,target,patch,align,max(0,size),false,"");
    }
    if kind != opc::KIND_WORD {
        if !ooxml::get_node_json(book,target,0,node) { return "use.office.node_not_found"; }
        return "use.office.mutation_type_unsupported";
    }
    if size > 0 {
        if size%50 != 0 { return "use.office.font_size_unsupported"; }
        patch.half_points = size/50;
    }
    return docx_format::format_target(book,target,patch,align,false,"");
}

fn decode_cell_format(data: json::Node&, cell: xlsx_ops::CellFormat&) -> const u8[:] {
    if json::member(data,"numberFormat") && !xlsx_ops::number_code(office_dump::string(data,"numberFormat"),cell.number) {
        return "use.office.number_format_invalid";
    }
    let fill = json::member(data,"fill");
    if fill {
        if office_dump::string(fill,"kind") == "none" { cell.fill.append("none"); }
        else {
            var color: u8[>..] = [];
            if !office_dump::decode_rgb(json::member(fill,"color"),color) || color.len != 6 { return office_dump::INVALID; }
            cell.fill.append(color[..]);
        }
    }
    let border = json::member(data,"border");
    if border {
        cell.border.up = optional_bit(border,"diagonalUp");
        cell.border.down = optional_bit(border,"diagonalDown");
        cell.border.active = cell.border.up >= 0 || cell.border.down >= 0;
        for edge,i in split(xlsx_ops::EDGES,' ') {
            let line = json::member(border,edge);
            if line {
                cell.border.active = true;
                let style = if office_dump::string(line,"kind") == "none" { "none" } else { office_dump::string(line,"style") };
                if !xlsx_ops::border_line(cell.border.lines[i],style,false) { return office_dump::INVALID; }
                var color: u8[>..] = [];
                if !office_dump::decode_rgb(json::member(line,"color"),color) { return office_dump::INVALID; }
                cell.border.lines[i].color.append(color[..]);
            }
        }
        if !cell.border.active { return "use.office.cell_border_empty"; }
        if !xlsx_ops::resolve_border(cell.border) { return office_dump::INVALID; }
    }
    cell.wrap = optional_bit(data,"wrapText");
    cell.shrink = optional_bit(data,"shrinkToFit");
    cell.rotation = office_dump::number(data,"textRotation");
    if cell.rotation > 180 && cell.rotation != 255 { return "use.office.text_rotation_invalid"; }
    cell.indent = office_dump::number(data,"indent");
    cell.vertical.append(office_dump::string(data,"verticalAlignment"));
    let order = office_dump::string(data,"readingOrder");
    if order.len > 0 { cell.reading = if order == "context" { 0 } else if order == "left-to-right" { 1 } else { 2 }; }
    return if xlsx_ops::cell_options(cell) { "" } else { "use.office.cell_format_empty" };
}
