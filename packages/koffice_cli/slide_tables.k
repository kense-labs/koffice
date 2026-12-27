// Convert kcli arguments to one typed DrawingML operation. Deck edits and
// grid validation are shared with batch replay in koffice_pptx.
namespace office_cli;
import .office_input;

fn slide_table_kind(kind: const u8[:]) -> i64 {
    if kind == "row" || kind == "tr" { return slide_tables::ADD_ROW; }
    if kind == "column" || kind == "col" { return slide_tables::ADD_COLUMN; }
    if kind == "cell" || kind == "tc" { return slide_tables::ADD_CELL; }
    return 0;
}

fn cmd_slide_table(cmd: const u8[:], file: const u8[:], target: const u8[:], argv: const u8[:][:],
                   output: const u8[:], as_json: bool) -> i64 {
    let width = has_flag(argv,"--width-emu");
    let kind = if cmd == "remove" { slide_tables::REMOVE }
               else if cmd == "add" { slide_table_kind(flag_val(argv,"--type")) }
               else if width { slide_tables::SET_WIDTH } else { slide_tables::SET_TEXT };
    let row = kind == slide_tables::ADD_ROW;
    let column = kind == slide_tables::ADD_COLUMN;
    let cell = kind == slide_tables::ADD_CELL;
    var edit = slide_tables::Edit { kind:kind, text:flag_val(argv,"--text"), .. };
    for i in (argv.len/2) {
        let name = argv[2*i];
        if name == "output" || name == "json" || (cmd == "add" && name == "type") { continue; }
        if name == "text" && (column || cell || kind == slide_tables::SET_TEXT) { continue; }
        if (row && name == "columns") || (column && name == "index") || name == "width-emu" {
            let n,ok = parse_int(argv[2*i+1]);
            if !ok || n < 0 { return emit_err(as_json,"use.cli.invalid_usage","Expected an unsigned integer"); }
            if name == "index" { edit.position.index = n; }
            else if name == "columns" { edit.columns = n; }
            else { edit.width = n; }
        } else { return emit_err(as_json,"use.cli.invalid_usage",str("Unexpected --",name," for this table operation")); }
    }
    if kind == slide_tables::SET_TEXT && !has_flag(argv,"--text") {
        return emit_err(as_json,"use.cli.invalid_usage","Supply --text for a table cell or --width-emu for a column");
    }
    var book = opc::Book { .. };
    var raw_len = 0;
    var dig: u8[>..] = [];
    let package_issue = open_book(file,book,raw_len,dig, output);
    if package_issue.len > 0 { return emit_err(as_json,package_issue,office_input_message(package_issue)); }
    if opc::detect_kind(book) == opc::KIND_WORD && (row || cell) {
        if has_flag(argv,"--width-emu") { return emit_err(as_json,"use.cli.invalid_usage","Word rows and cells do not accept --width-emu"); }
        var path: u8[>..] = [];
        var node: u8[>..] = [];
        let issue = if row { ooxml_rich::insert_word_row(book,target,edit.columns,path,node) }
                    else { ooxml_rich::insert_word_cell(book,target,edit.text,path,node) };
        if issue.len > 0 { return emit_err(as_json,issue,"Cannot insert a Word table row or cell"); }
        return save_node_edit(book,"add",if row { "add-table-row" } else { "add-table-cell" },file,target,path[..],node[..],output,as_json);
    }
    if opc::detect_kind(book) != opc::KIND_PRESENTATION {
        return emit_err(as_json,"use.office.mutation_type_unsupported","Expected a presentation");
    }
    var path: u8[>..] = [];
    let failure = slide_tables::apply(book,target,edit,path);
    if failure.len > 0 { return emit_err(as_json,failure,"Cannot edit this presentation table"); }
    let op = if row { "add-table-row" } else if column { "add-table-column" } else if cell { "add-table-cell" }
             else if width { "set-table-column-width" } else if cmd == "set" { "set-text" } else { "remove" };
    return save_slide_table(book,cmd,op,file,target,path[..],output,as_json);
}

fn save_slide_table(book: const opc::Book&, cmd: const u8[:], op: const u8[:], file: const u8[:],
                    target: const u8[:], path: const u8[:], output: const u8[:], as_json: bool) -> i64 {
    var node: u8[>..] = [];
    if cmd != "remove" && !ooxml::get_node_json(book,path,0,node) {
        return emit_err(as_json,"use.office.presentation_table_invalid","Cannot read back the edited table node");
    }
    return save_node_edit(book,cmd,op,file,target,path,node[..],output,as_json);
}
