// Adapt kcli table and filter options to the shared spreadsheet edit models.
namespace office_cli;
import .office_input;

fn table_option(name: const u8[:]) -> bool {
    return name == "display-name" || name == "table-column" || name == "style" ||
           name == "header-row" || name == "totals-row" || name == "show-first-column" ||
           name == "show-last-column" || name == "show-row-stripes" || name == "show-column-stripes" ||
           name == "filter" || name == "clear-filters";
}

fn table_style(input: const u8[:], style: u8[>..]&) -> bool {
    let raw = formula::lower_ascii(input);
    style.clear();
    if raw[..] == "none" { return true; }
    let colon = find(raw[..],":");
    if colon < 1 { return false; }
    let family = raw[..colon];
    let name = if family == "light" { "Light" } else if family == "medium" { "Medium" }
               else if family == "dark" { "Dark" } else { "" };
    let n,ok = parse_int(raw[colon+1..]);
    if !ok || n < 0 || n > 255 || name.len == 0 { return false; }
    format(style,"TableStyle",name,n);
    return true;
}

fn patch_table(argv: const u8[:][:], add: bool, table: ooxml::Table&) -> const u8[:] {
    if add && (!has_flag(argv,"--name") || !has_flag(argv,"--table-column")) {
        return "Spreadsheet tables require --name and one --table-column per column";
    }
    if table.display_name[..] == table.name[..] { table.display_name.clear(); }
    if has_flag(argv,"--table-column") {
        table.columns.clear();
        table.pool.clear();
    }
    for i in (argv.len/2) {
        let name = argv[2*i];
        let value = argv[2*i+1];
        if name == "type" || name == "output" || name == "filter" || name == "clear-filters" || name == "range" { continue; }
        if name == "name" {
            table.name.clear();
            table.name.append(value);
        } else if name == "display-name" {
            table.display_name.clear();
            if add || formula::lower_ascii(value)[..] != "none" { table.display_name.append(value); }
        } else if name == "table-column" {
            ooxml::append_table_column(table,value);
        } else if name == "style" {
            if !table_style(value,table.style) { return "Use --style none, light:1-21, medium:1-28 or dark:1-11"; }
        } else {
            if !table_option(name) { return "Expected only spreadsheet table options"; }
            let raw = formula::lower_ascii(value);
            if raw[..] != "true" && raw[..] != "false" { return "Table flags require true or false"; }
            let state = raw[..] == "true";
            if name == "header-row" { table.header_row = state; }
            if name == "totals-row" { table.totals_row = state; }
            if name == "show-first-column" { table.show_first_column = state; }
            if name == "show-last-column" { table.show_last_column = state; }
            if name == "show-row-stripes" { table.show_row_stripes = state; }
            if name == "show-column-stripes" { table.show_column_stripes = state; }
        }
    }
    if table.style.len == 0 {
        if !has_flag(argv,"--show-first-column") { table.show_first_column = false; }
        if !has_flag(argv,"--show-last-column") { table.show_last_column = false; }
        if !has_flag(argv,"--show-row-stripes") { table.show_row_stripes = false; }
        if !has_flag(argv,"--show-column-stripes") { table.show_column_stripes = false; }
    }
    return "";
}

fn patch_filters(argv: const u8[:][:], add: bool, table: bool, refs: u8[>..]&, filter: ooxml::AutoFilter&) -> const u8[:] {
    let clear = has_flag(argv,"--clear-filters");
    let replace = has_flag(argv,"--filter");
    if clear && (add || replace) { return "--clear-filters is only valid on update without --filter"; }
    if clear || replace { ooxml::clear_filter_columns(filter); }
    var supplied = false;
    var ranged = false;
    for i in (argv.len/2) {
        let name = argv[2*i];
        let value = argv[2*i+1];
        if name == "type" || name == "output" { continue; }
        supplied = true;
        if name == "range" {
            if ranged || trim(value).len == 0 { return "Expected one non-empty --range"; }
            ranged = true;
            refs.clear();
            refs.append(value);
        } else if name == "filter" {
            if ooxml::append_filter_json(value,filter).len > 0 { return "Expected --filter JSON with column and criteria"; }
        } else if !table && name != "clear-filters" { return "Expected --range, --filter or --clear-filters"; }
    }
    if add && !ranged { return "Expected one --range"; }
    if !supplied { return "Expected at least one option"; }
    return "";
}

fn cmd_sheet_table(cmd: const u8[:], file: const u8[:], target: const u8[:], argv: const u8[:][:],
                   table: bool, output: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var size = 0;
    var digest: u8[>..] = [];
    let package_issue = open_book(file,book,size,digest, output);
    if package_issue.len > 0 { return emit_err(as_json,package_issue,office_input_message(package_issue)); }
    if table { return edit_sheet_table(book,cmd,file,target,argv,output,as_json); }
    var sheet: u8[>..] = [];
    var filter = ooxml::AutoFilter { .. };
    let issue = xlsx_ops::open_filter(book,target,cmd == "add",sheet,filter);
    if cmd == "set" && issue == ooxml::FILTER_UNKNOWN && !filter.mutable {
        return emit_err(as_json,"use.cli.invalid_usage","Worksheet AutoFilter is not editable");
    }
    if issue.len > 0 { return emit_err(as_json,issue,"Cannot open the worksheet filter"); }
    if cmd != "remove" {
        var refs = str(filter.refs[..]);
        let invalid = patch_filters(argv,cmd == "add",false,refs,filter);
        if invalid.len > 0 { return emit_err(as_json,"use.cli.invalid_usage",invalid); }
        filter.refs.clear();
        filter.refs.append(refs[..]);
    }
    let error = xlsx_ops::write_filter(book,sheet[..],cmd,filter);
    if error.len > 0 { return emit_err(as_json,error,"Cannot apply the worksheet filter"); }
    let path = str("/",sheet[..],"/autofilter");
    return save_sheet_table(book,cmd,"spreadsheet-auto-filter",file,target,path[..],output,as_json);
}

fn edit_sheet_table(book: opc::Book&, cmd: const u8[:], file: const u8[:], target: const u8[:],
                    argv: const u8[:][:], output: const u8[:], as_json: bool) -> i64 {
    var edit = xlsx_ops::TableEdit { .. };
    var table = ooxml::Table { .. };
    var filter = ooxml::AutoFilter { .. };
    let issue = xlsx_ops::open_table(book,target,cmd == "add",edit,table,filter);
    if cmd == "set" && issue == "use.office.node_not_found" {
        return emit_err(as_json,"use.cli.invalid_usage","Expected an existing spreadsheet table");
    }
    if issue.len > 0 { return emit_err(as_json,issue,"Cannot open the spreadsheet table"); }
    if cmd == "set" && !table.mutable {
        return emit_err(as_json,"use.office.spreadsheet_table_semantic_invalid","Spreadsheet table is not editable");
    }
    if cmd != "remove" {
        let invalid = patch_table(argv,cmd == "add",table);
        if invalid.len > 0 { return emit_err(as_json,"use.cli.invalid_usage",invalid); }
        let bad_filter = patch_filters(argv,cmd == "add",true,table.refs,filter);
        if bad_filter.len > 0 { return emit_err(as_json,"use.cli.invalid_usage",bad_filter); }
    }
    let error = xlsx_ops::save_table(book,edit,table,filter,cmd == "remove");
    if error.len > 0 { return emit_err(as_json,error,"Cannot apply the spreadsheet table"); }
    let path = str("/",edit.sheet[..],"/table[",edit.index,"]");
    return save_sheet_table(book,cmd,"spreadsheet-table",file,target,path[..],output,as_json);
}

fn save_sheet_table(book: const opc::Book&, cmd: const u8[:], family: const u8[:], file: const u8[:],
                    target: const u8[:], path: const u8[:], output: const u8[:], as_json: bool) -> i64 {
    var node: u8[>..] = [];
    if cmd != "remove" && !ooxml::get_node_json(book,path,if cmd == "add" { 2 } else { 0 },node) {
        return emit_err(as_json,"use.office.set_failed","Cannot read the updated table or filter");
    }
    return save_worksheet_rule(book,cmd,family,file,target,path,node[..],output,as_json);
}
