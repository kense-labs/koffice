namespace office_cli;
import .office_input;
fn sort_node_json(sheet: const u8[:], plan: const xlsx_ops::SortPlan&, depth: i64, node: u8[>..]&) {
    var title: u8[>..] = [];
    var children: u8[>..] = [];
    for key,i in plan.keys {
        var col: u8[>..] = [];
        xlsx_ops::col_to_letters(key.col,col);
        let dir = if key.asc { "ascending" } else { "descending" };
        if i > 0 { title.append(", "); children.push(','); }
        format(title,col[..]," ",dir);
        children.append("{\"path\":");
        json::format_string(children,str(sheet,"/sort/key[",i+1,"]")[..]);
        format(children,",\"tag\":\"sortkey\",\"type\":\"sort-key\",\"text\":\"",col[..]," ",dir,
            "\",\"childCount\":0,\"format\":{\"column\":\"",col[..],"\",\"direction\":\"",dir,
            "\",\"ref\":\"",xlsx_ops::sort_ref(plan,key.col)[..],"\"}}");
    }
    node.append("{\"path\":");
    json::format_string(node,str(sheet,"/sort")[..]);
    format(node,",\"tag\":\"sort\",\"type\":\"sort-state\",\"text\":\"",title[..],"\",\"childCount\":",plan.keys.len,
        ",\"format\":{\"caseSensitive\":\"",plan.sensitive,"\",\"header\":\"",plan.header,
        "\",\"keyCount\":\"",plan.keys.len,"\",\"nativeMutable\":\"true\",\"ref\":\"",xlsx_ops::sort_ref(plan)[..],"\"}");
    if depth > 0 { format(node,",\"children\":[",children[..],"]"); }
    node.push('}');
}

fn add_sort_key(plan: xlsx_ops::SortPlan&, spec: const u8[:], keys: u8[>..]&) -> const u8[:] {
    let sep = find(spec,":");
    let letters = trim(if sep < 0 { spec } else { spec[..sep] });
    if letters.len == 0 { return "use.cli.invalid_usage"; }
    var asc = true;
    if sep >= 0 {
        let dir = formula::lower_ascii(trim(spec[sep+1..]));
        if dir[..] == "desc" || dir[..] == "descending" { asc = false; }
        else if dir[..] != "asc" && dir[..] != "ascending" { return "use.cli.invalid_usage"; }
    }
    let col = office_edit::column_number(letters);
    if col == 0 { return "use.office.spreadsheet_sort_column_invalid"; }
    if keys.len > 0 { keys.push(','); }
    let direction = if asc { "ascending" } else { "descending" };
    format(keys,"{\"column\":\"",letters,"\",\"direction\":\"",direction,"\"}");
    plan.keys.push(xlsx_ops::SortKey { col: col-1, asc: asc });
    return "";
}

fn cmd_sort_xlsx(file_path: const u8[:], target: const u8[:], plan: xlsx_ops::SortPlan&, keys: const u8[:], out_path: const u8[:], as_json: bool) -> i64 {
    if !starts_with(target,"/") { return emit_err(as_json,"use.office.mutation_path_unsupported","Expected /Sheet or /Sheet/A1:D100"); }
    let slash = find(target[1..],"/")+1;
    let sheet = if slash > 0 { target[..slash] } else { target };
    if slash > 0 && !xlsx_ops::parse_sort_range(target[slash+1..],plan) {
        return emit_err(as_json,xlsx_ops::SORT_INVALID,"Invalid sort range");
    }
    var book = opc::Book { .. };
    var raw_len: i64 = 0; var dig: u8[>..] = [];
    let package_issue = open_book(file_path, book, raw_len, dig, out_path);
    if package_issue.len > 0 { return emit_err(as_json,package_issue,office_input_message(package_issue)); }
    let error = xlsx_ops::sort_range(book,sheet,plan);
    if error.len > 0 { return emit_err(as_json,error,"Spreadsheet sort failed"); }
    let dest = if out_path.len > 0 { out_path } else { file_path };
    var out_len: i64 = 0; var out_sha: u8[>..] = [];
    if !persist_book(book, dest, out_len, out_sha) { return emit_err(as_json, "use.office.package_save_failed", "Failed to save workbook"); }
    var node: u8[>..] = [];
    sort_node_json(sheet,plan,1,node);
    var data = str("{\"operation\":\"sort-spreadsheet-range\",\"changed\":true,\"range\":");
    json::format_string(data,target);
    data.append(",\"path\":");
    json::format_string(data,str(sheet,"/sort")[..]);
    format(data,",\"sort\":{\"keys\":[",keys[..],"],\"header\":",plan.header,",\"caseSensitive\":",plan.sensitive,
        "},\"node\":",node[..],",\"kind\":\"spreadsheet\",\"outputPath\":");
    json::format_string(data,dest);
    format(data,",\"inPlace\":",edit_in_place(file_path,dest),",\"revision\":{\"archiveBytes\":",out_len,",\"sha256\":\"",out_sha[..],"\"}}");
    emit_ok(as_json, "Sorted worksheet rows.", data[..]);
    return 0;
}

fn cmd_move_sheet(file_path: const u8[:], sheet_sel: const u8[:], pos1: i64, out_path: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var raw_len: i64 = 0; var dig: u8[>..] = [];
    let package_issue = open_book(file_path, book, raw_len, dig, out_path);
    if package_issue.len > 0 { return emit_err(as_json,package_issue,office_input_message(package_issue)); }
    var path: u8[>..] = [];
    let issue = office_edit::move_sheet(book,sheet_sel,pos1,path);
    if issue.len > 0 { return emit_err(as_json,issue,"Cannot move this worksheet"); }
    let dest = if out_path.len > 0 { out_path } else { file_path };
    var out_len: i64 = 0; var out_sha: u8[>..] = [];
    if !persist_book(book, dest, out_len, out_sha) { return emit_err(as_json, "use.office.package_save_failed", "Failed to save workbook"); }
    var data = str("{\"operation\":\"move-sheet\",\"changed\":true,\"position\":",pos1,",\"kind\":\"spreadsheet\"");
    office_dump::field(data,"path",path[..]);
    office_dump::field(data,"outputPath",dest);
    format(data,",\"inPlace\":",edit_in_place(file_path,dest),",\"revision\":{\"archiveBytes\":",out_len,",\"sha256\":\"",out_sha[..],"\"}}");
    emit_ok(as_json,"Moved worksheet.",data[..]);
    return 0;
}

fn cmd_recalculate(file_path: const u8[:], out_path: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    let package_issue = open_book(file_path, book, raw_len, dig, out_path);
    if package_issue.len > 0 { return emit_err(as_json,package_issue,office_input_message(package_issue)); }
    var report: u8[>..] = [];
    let eval_n,issue = xlsx_ops::calculate_book(book,false,true,report);
    if issue.len > 0 { return emit_err(as_json,issue,"Cannot recalculate this workbook"); }
    let dest = if out_path.len > 0 { out_path } else { file_path };
    var out_len: i64 = 0;
    var out_sha: u8[>..] = [];
    if !persist_book(book, dest, out_len, out_sha) { return emit_err(as_json, "use.office.package_save_failed", "Failed to save workbook"); }
    var data = str("{\"operation\":\"recalculate-spreadsheet-formulas\",\"changed\":true,\"kind\":\"spreadsheet\",\"evaluated\":",
                   eval_n,",\"result\":",report[..]);
    office_dump::field(data,"outputPath",dest);
    format(data,",\"inPlace\":",edit_in_place(file_path,dest),",\"revision\":{\"archiveBytes\":",out_len,",\"sha256\":\"",out_sha[..],"\"}}");
    emit_ok(as_json,str("Recalculated ",eval_n," formula cell(s)."),data[..]);
    return 0;
}

fn cmd_import_csv(file_path: const u8[:], sheet: const u8[:], src_file: const u8[:], pipe: bool, is_tsv: bool, header: bool, start: const u8[:], out_path: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var original: u8[>..] = [];
    let package_issue = read_package(file_path,book,original,out_path);
    if package_issue.len > 0 { return emit_err(as_json,package_issue,office_input_message(package_issue)); }
    var csv_bytes: u8[>..] = [];
    let limit = 8388608;
    if pipe {
        while csv_bytes.len <= limit {
            var chunk: u8[>..] = [];
            if !read_stdin(chunk,65536) || chunk.len == 0 { break; }
            csv_bytes.append(chunk[..]);
        }
    } else {
        if stat_kind(src_file,true) != 1 { return emit_err(as_json,"use.office.spreadsheet_import_input_invalid","Expected a regular file"); }
        let read = read_input(src_file,limit,csv_bytes);
        if read == INPUT_TOO_LARGE { return emit_err(as_json,"use.office.spreadsheet_import_input_too_large","Import exceeds 8 MiB"); }
        if read.len > 0 { return emit_err(as_json,read,str("Cannot read source: ",src_file)); }
    }
    let r, c, valid = formula::parse_a1(if start.len == 0 { "A1" } else { start });
    if !valid { return emit_err(as_json, "use.cli.invalid_usage", "Invalid start cell"); }
    if !starts_with(sheet,"/") || sheet.len < 2 || find(sheet[1..],"/") >= 0 {
        return emit_err(as_json,"use.office.mutation_path_unsupported","Expected a worksheet path");
    }
    var table = xlsx_ops::ImportTable { .. };
    var area: u8[>..] = [];
    let error = xlsx_ops::import_table(book,sheet,csv_bytes[..],is_tsv,r,c,header,table,area);
    if error.len > 0 {
        if error == xlsx_ops::FORMULA_INVALID { return formula_failure(as_json,table.issue); }
        if as_json && error == xlsx_ops::INVALID_DELIMITED {
            print("{\"schemaVersion\":1,\"ok\":false,\"error\":{\"code\":\"use.office.spreadsheet_import_delimited_invalid\",\"message\":\"Invalid delimited input\",\"details\":{\"row\":",table.ends.len+1,",\"column\":",table.column,"}}}");
            return 1;
        }
        return emit_err(as_json,error,"CSV/TSV import failed");
    }
    let rows = table.ends.len;
    let changed = rows > 0;
    let dest = if out_path.len > 0 { out_path } else { file_path };
    var out_len = 0;
    var out_sha: u8[>..] = [];
    if !persist_edit(book,file_path,dest,original[..],changed,out_len,out_sha) {
        return emit_err(as_json,"use.office.package_save_failed","Failed to save workbook");
    }
    var data = str("{\"operation\":\"import-spreadsheet-delimited\",\"changed\":",changed,",\"source\":");
    json::format_string(data,if pipe { "stdin" } else { src_file });
    data.append(",\"result\":");
    office_receipt::import_receipt(sheet,r,c,is_tsv,header,rows,table.width,area[..],data);
    format(data,",\"kind\":\"spreadsheet\",\"inPlace\":",edit_in_place(file_path,dest),",\"outputPath\":");
    json::format_string(data,dest);
    format(data,",\"revision\":{\"archiveBytes\":",out_len,",\"sha256\":\"",out_sha[..],"\"}}");
    emit_ok(as_json, str("Imported ", rows, " row(s)."), data);
    return 0;
}

fn cmd_shift_rc(cmd: const u8[:], file_path: const u8[:], sheet: const u8[:], start: const u8[:], count: i64,
                out_path: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    let package_issue = open_book(file_path, book, raw_len, dig, out_path);
    if package_issue.len > 0 { return emit_err(as_json,package_issue,office_input_message(package_issue)); }
    var path: u8[>..] = [];
    let issue = office_edit::shift(book,cmd,sheet,start,count,path);
    if issue.len > 0 { return emit_err(as_json,issue,"Cannot shift this worksheet range"); }
    let dest = if out_path.len > 0 { out_path } else { file_path };
    var out_len: i64 = 0;
    var out_sha: u8[>..] = [];
    if !persist_book(book, dest, out_len, out_sha) { return emit_err(as_json, "use.office.package_save_failed", "Failed to save workbook"); }
    var data = str("{\"operation\":\"",cmd,"\",\"changed\":true,\"count\":",count,",\"kind\":\"spreadsheet\"");
    office_dump::field(data,"sheet",sheet);
    office_dump::field(data,"start",start);
    office_dump::field(data,"path",path[..]);
    office_dump::field(data,"outputPath",dest);
    format(data,",\"inPlace\":",edit_in_place(file_path,dest),",\"revision\":{\"archiveBytes\":",out_len,",\"sha256\":\"",out_sha[..],"\"}}");
    emit_ok(as_json, "Updated worksheet rows/columns.", data);
    return 0;
}

fn cmd_sheet_op(file_path: const u8[:], sheet: const u8[:], new_name: const u8[:], is_copy: bool, position: i64, out_path: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var original: u8[>..] = [];
    let package_issue = read_package(file_path,book,original, out_path);
    if package_issue.len > 0 { return emit_err(as_json,package_issue,office_input_message(package_issue)); }
    var changed = is_copy;
    let issue = if is_copy { xlsx_ops::copy_sheet_error(book,sheet,new_name,position) }
                else { xlsx_ops::rename_worksheet(book,sheet,new_name,changed) };
    if issue.len > 0 { return emit_err(as_json,issue,if is_copy { "Worksheet copy failed" } else { "Worksheet rename failed" }); }
    let dest = if out_path.len > 0 { out_path } else { file_path };
    var out_len: i64 = 0;
    var out_sha: u8[>..] = [];
    if !persist_edit(book,file_path,dest,original[..],changed,out_len,out_sha) {
        return emit_err(as_json, "use.office.package_save_failed", "Failed to save workbook");
    }
    let op = if is_copy { "copy-sheet" } else { "rename-sheet" };
    var data = str("{\"operation\":\"",op,"\",\"changed\":",changed,",\"kind\":\"spreadsheet\"");
    office_dump::field(data,"from",sheet);
    office_dump::field(data,"path",str("/",new_name)[..]);
    if is_copy {
        if position > 0 { format(data,",\"position\":",position); }
        else { data.append(",\"position\":null"); }
    } else { office_dump::field(data,"name",new_name); }
    office_dump::field(data,"outputPath",dest);
    format(data,",\"inPlace\":",edit_in_place(file_path,dest),",\"revision\":{\"archiveBytes\":",out_len,",\"sha256\":\"",out_sha[..],"\"}}");
    emit_ok(as_json,str("Completed ",op," with ",new_name),data[..]);
    return 0;
}

fn formula_failure(as_json: bool, syntax: const formula::Syntax&) -> i64 {
    if !as_json { return emit_err(false,xlsx_ops::FORMULA_INVALID,syntax.reason[..]); }
    var reason: u8[>..] = [];
    json::format_string(reason,syntax.reason[..]);
    print("{\"schemaVersion\":1,\"ok\":false,\"error\":{\"code\":\"",xlsx_ops::FORMULA_INVALID,
          "\",\"message\":",reason[..],",\"details\":{\"byteOffset\":",syntax.offset,
          ",\"characterOffset\":",syntax.character,",\"reason\":",reason[..],"}}}");
    return 1;
}

fn merge_failure(as_json: bool, code: const u8[:], result: const xlsx_ops::CellEditResult&) -> i64 {
    let exact = code == "use.office.spreadsheet_merge_not_exact";
    let message = if exact { "Unmerge each exact existing range" } else { "Choose a range without overlapping merges" };
    if !as_json { return emit_err(false,code,message); }
    var details = str("{\"requested\":\"",ooxml::rect_ref(result.requested)[..],"\"");
    if exact {
        details.append(",\"validRanges\":[");
        for area,i in result.conflicts {
            if i > 0 { details.push(','); }
            json::format_string(details,ooxml::rect_ref(area)[..]);
        }
        details.push(']');
    } else { format(details,",\"existing\":\"",ooxml::rect_ref(result.conflicts[0])[..],"\""); }
    details.push('}');
    return emit_err(as_json,code,message,details[..]);
}

fn save_worksheet_rule(book: const opc::Book&, cmd: const u8[:], family: const u8[:], file: const u8[:],
                       target: const u8[:], path: const u8[:], node: const u8[:], output: const u8[:], as_json: bool) -> i64 {
    var op = str(cmd);
    if cmd != "remove" { format(op,"-",family); }
    return save_node_edit(book,cmd,op[..],file,target,path,node,output,as_json);
}
