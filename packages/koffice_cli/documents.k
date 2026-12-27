namespace office_cli;
import .preview_png;
import .office_input;
import .get_node;
fn cmd_validate(path: const u8[:], as_json: bool) -> i64 {
    if is_pdf_path(path) {
        var raw: u8[>..] = [];
        let issue = read_input(path,TEXT_DOCUMENT_LIMIT,raw);
        if issue == INPUT_TOO_LARGE { return emit_err(as_json,issue,"Document exceeds 128 MiB"); }
        if issue.len > 0 {
            return emit_err(as_json, "use.office.file_not_found", str("Cannot read PDF file: ", path));
        }
        var pdoc = pdf::PdfDocument { .. };
        if !pdf::open_bytes(raw[..], pdoc) {
            return emit_err(as_json, "use.office.pdf_invalid", str("Invalid or corrupt PDF document: ", path));
        }
        let dig = sha256_hex(raw[..]);
        var p_json: u8[>..] = [];
        json::format_string(p_json, path);
        let data = str("{\"valid\":true,\"kind\":\"pdf\",\"path\":", p_json[..], ",\"contentSha256\":\"", dig[..], "\",\"pages\":", pdoc.pages.len, ",\"textChars\":", pdoc.text_pool.len, "}");
        emit_ok(as_json, str("Valid PDF document: ", path), data);
        return 0;
    }
    if is_markdown_path(path) {
        var raw: u8[>..] = [];
        let issue = read_input(path,TEXT_DOCUMENT_LIMIT,raw);
        if issue == INPUT_TOO_LARGE { return emit_err(as_json,issue,"Document exceeds 128 MiB"); }
        if issue.len > 0 {
            return emit_err(as_json, "use.office.file_not_found", str("Cannot read markdown file: ", path));
        }
        var doc = markdown::MdDocument { .. };
        if !markdown::parse(raw[..], doc) {
            return emit_err(as_json, "use.office.markdown_invalid", str("Invalid markdown (corrupt UTF-8 or binary NUL): ", path));
        }
        let dig = sha256_hex(raw[..]);
        var p_json: u8[>..] = [];
        json::format_string(p_json, path);
        let data = str("{\"valid\":true,\"kind\":\"markdown\",\"path\":", p_json[..], ",\"contentSha256\":\"", dig[..], "\",\"lines\":", doc.stats.line_count, ",\"chars\":", doc.stats.char_count_utf16, ",\"headings\":", doc.stats.heading_count, ",\"tasks\":", doc.stats.task_total, ",\"tables\":", doc.stats.table_count, ",\"codeBlocks\":", doc.stats.code_block_count, "}");
        emit_ok(as_json, str("Valid markdown document: ", path), data);
        return 0;
    }
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    let package_issue = open_book(path, book, raw_len, dig);
    if package_issue.len > 0 { return emit_err(as_json,package_issue,office_input_message(package_issue)); }
    let kind = opc::detect_kind(book);
    var p_json: u8[>..] = [];
    json::format_string(p_json, path);
    let data = str("{\"valid\":true,\"kind\":\"", opc::kind_name(kind), "\",\"path\":", p_json[..], ",\"contentSha256\":\"", dig[..], "\",\"parts\":", book.parts.len, "}");
    emit_ok(as_json, str("Valid native ", opc::kind_name(kind), " document: ", path), data);
    return 0;
}

fn cmd_create(path: const u8[:], as_json: bool, force: bool) -> i64 {
    let existing = stat_kind(path,false);
    if existing != 0 && (!force || existing != 1) {
        return emit_err(as_json,"use.office.package_exists","Destination already exists");
    }
    let kind = office_kind(path);
    if kind == opc::KIND_UNKNOWN {
        return emit_err(as_json, "use.office.package_extension_unsupported", str("Unsupported file extension: ", path));
    }
    var out: u8[>..] = [];
    var created = false;
    if kind == opc::KIND_WORD { created = markup::create_blank_docx(out); }
    else if kind == opc::KIND_SPREADSHEET { created = markup::create_blank_xlsx(out); }
    else if kind == opc::KIND_PRESENTATION { created = markup::create_blank_pptx(out); }
    if !created || !write_file_atomic(path, out) {
        return emit_err(as_json, "use.office.create_failed", str("Failed to create document: ", path));
    }
    var p_json: u8[>..] = [];
    json::format_string(p_json, path);
    let digest = sha256_hex(out[..]);
    let data = str("{\"operation\":\"create\",\"created\":true,\"kind\":\"",opc::kind_name(kind),"\",\"outputPath\":",
                   p_json[..],",\"revision\":{\"archiveBytes\":",out.len,",\"sha256\":\"",digest[..],"\"}}");
    emit_ok(as_json, str("Created blank native Office document '", path, "'."), data);
    return 0;
}

fn cmd_get(file_path: const u8[:], node_path: const u8[:], depth: i64, as_json: bool) -> i64 {
    if !policy::query_depth_ok(depth) { return emit_err(as_json, "use.office.depth_invalid", "--depth cannot exceed 64"); }
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    let package_issue = open_book(file_path, book, raw_len, dig);
    if package_issue.len > 0 { return emit_err(as_json,package_issue,office_input_message(package_issue)); }
    var node_json: u8[>..] = [];
    var details: u8[>..] = [];
    let issue = read_node(book,node_path,depth,node_json,details);
    if issue.len > 0 {
        let message = if issue == GET_MISSING { "Office node not found" }
                      else if issue == ooxml::NAME_AMBIGUOUS { "Select a name with [@name=NAME][@scope=workbook] or [@scope=SheetName]" }
                      else { "Cannot read the requested Office path" };
        return emit_err(as_json,issue,message,details[..]);
    }
    emit_ok(as_json, node_json[..], str("{\"node\":", node_json[..], "}"));
    return 0;
}

fn cmd_query(file_path: const u8[:], selector: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    let package_issue = open_book(file_path, book, raw_len, dig);
    if package_issue.len > 0 { return emit_err(as_json,package_issue,office_input_message(package_issue)); }
    var arr: u8[>..] = [];
    var total: i64 = 0;
    if !ooxml::valid_sheet_selector(selector) {
        return emit_err(as_json,"use.office.selector_invalid","Invalid Office selector");
    }
    if !ooxml::query_json(book, selector, 200, arr, total) {
        return emit_err(as_json, "use.office.query_failed", "Query failed");
    }
    emit_ok(as_json, str("Matches: ", total), str("{\"matches\":", total, ",\"results\":[", arr[..], "]}"));
    return 0;
}

// Regex in the K standard library consumes bytes. Group non-ASCII literals
// and expand dot to exactly one UTF-8 scalar so results never split a rune.
fn view_mode(raw: const u8[:]) -> const u8[:] {
    if raw == "t" { return "text"; }
    if raw == "a" { return "annotated"; }
    if raw == "o" { return "outline"; }
    if raw == "s" { return "stats"; }
    if raw == "i" { return "issues"; }
    if raw == "h" { return "html"; }
    return raw;
}

fn view_error_details(code: const u8[:], limit: i64, filter: const u8[:] = "") -> u8[>..] {
    if code == "use.office.annotated_limit_invalid" || code == "use.office.issue_limit_invalid" {
        return str("{\"limit\":",limit,",\"maxLimit\":1000}");
    }
    if code != "use.office.issue_filter_invalid" { return str("{}"); }
    var details = str("{\"filter\":");
    json::format_string(details,filter);
    details.append(",\"validValues\":[");
    var first = true;
    for item in split(mcp_values("office_view","issueType"),' ') {
        if !first { details.push(','); }
        first = false;
        json::format_string(details,item);
    }
    details.append("]}");
    return details;
}

fn cmd_view(file_path: const u8[:], requested: const u8[:], argv: const u8[:][:], as_json: bool) -> i64 {
    let mode = view_mode(requested);
    let capture = mode == "screenshot" || mode == "png";
    let rendered = mode == "html" || mode == "svg";
    let output = flag_val(argv,"--output");
    var budget = 30000;
    var limit = 200;
    if has_flag(argv,"--timeout-ms") {
        let value = flag_val(argv,"--timeout-ms");
        let n,ok = parse_int(value);
        if !ok || starts_with(value,"-") { return emit_err(as_json,"use.cli.invalid_usage","Expected an unsigned --timeout-ms"); }
        budget = n;
    }
    if has_flag(argv,"--limit") {
        let value = flag_val(argv,"--limit");
        let n,ok = parse_int(value);
        if !ok || starts_with(value,"-") { return emit_err(as_json,"use.cli.invalid_usage","Expected an unsigned --limit"); }
        limit = n;
    }
    var book = opc::Book { .. };
    var raw: u8[>..] = [];
    let issue = office_read(file_path,raw);
    if issue.len > 0 { return emit_err(as_json,issue,office_input_message(issue)); }
    let invalid = office_open(file_path,raw[..],book);
    if invalid.len > 0 { return emit_err(as_json,invalid,office_input_message(invalid)); }
    if has_flag(argv,"--timeout-ms") && !capture {
        return emit_err(as_json,"use.cli.invalid_usage",str("--timeout-ms is available for screenshot views, not ",mode));
    }
    if (has_flag(argv,"--output") && !rendered && !capture) || (has_flag(argv,"--type") && mode != "issues") ||
       (has_flag(argv,"--limit") && mode != "annotated" && mode != "issues") {
        return emit_err(as_json,"use.cli.invalid_usage","Use --output for html, svg, screenshot or png, --type for issues, --limit for issues or annotated");
    }
    var result: u8[>..] = [];
    var human: u8[>..] = [];
    if capture {
        if output.len == 0 || output == "-" {
            return emit_err(as_json,"use.cli.invalid_usage","screenshot view requires --output <file.png>");
        }
        if formula::lower_ascii(path::ext(output))[..] != ".png" {
            return emit_err(as_json,"use.office.screenshot_output_invalid","Expected a local output path ending in .png");
        }
        if budget < 1 || budget > 120000 {
            return emit_err(as_json,"use.office.screenshot_timeout_invalid","Screenshot timeout must be between 1 and 120000 ms");
        }
        if stat_kind(output,false) != 0 {
            return emit_err(as_json,"use.office.screenshot_output_exists","Choose a new PNG output path");
        }
        return capture_preview(book,output,budget,as_json);
    }
    if rendered {
        let dest = if output == "-" { "" } else { output };
        let error = ooxml::render_document(book,mode,dest,human,result);
        if error.len > 0 { return emit_err(as_json,error,"Cannot render this document within the preview limit"); }
        if dest.len > 0 {
            if stat_kind(dest,false) != 0 {
                return emit_err(as_json,"use.office.render_output_exists","Choose a new preview path");
            }
            if !write_file_atomic(dest,human[..]) {
                return emit_err(as_json,"use.office.render_output_failed","Cannot save preview");
            }
            human.clear();
            format(human,"Exported ",mode," to ",dest);
        }
    } else if mode == "issues" || mode == "annotated" {
        let error = if mode == "issues" { ooxml_issues::issue_report(book,flag_val(argv,"--type"),limit,result,human) }
                    else { ooxml::annotated_report(book,limit,result,human) };
        if error.len > 0 {
            let details = view_error_details(error,limit,flag_val(argv,"--type"));
            return emit_err(as_json,error,"Check the view filter and --limit (1 to 1000)",details[..]);
        }
    } else {
        if mode != "text" && mode != "outline" && mode != "stats" {
            return emit_err(as_json,"use.cli.invalid_usage",str("Unsupported view: ",mode));
        }
        if !ooxml::semantic_view(book,mode,result,human) {
            return emit_err(as_json,"use.office.view_failed","View rendering failed");
        }
    }
    emit_ok(as_json,human[..],str("{\"view\":\"",mode,"\",\"result\":",result[..],"}"));
    return 0;
}

fn cmd_raw(file_path: const u8[:], part: const u8[:], dest: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var archive: u8[>..] = [];
    let issue = read_package(file_path,book,archive,"",part);
    if issue.len > 0 { return emit_err(as_json,issue,office_input_message(issue)); }
    var decoded: u8[>..] = [];
    var res: u8[>..] = [];
    let error = ooxml::inspect_xml_part(book,part,dest.len == 0,decoded,res);
    if error.len > 0 {
        let message = if error == "use.office.raw_output_too_large" { "Use --output to export XML larger than 1 MiB" }
                      else { "Cannot read the requested XML part" };
        return emit_err(as_json,error,message);
    }
    if !as_json && dest.len == 0 { print(decoded[..]); return 0; }
    let raw_len = archive.len;
    let dig = sha256_hex(archive[..]);
    var receipt = str("{\"operation\":\"raw\",\"exported\":",dest.len > 0,",\"revision\":{\"archiveBytes\":",raw_len,",\"sha256\":\"",dig[..],"\"},");
    if dest.len > 0 {
        if stat_kind(dest,false) != 0 { return emit_err(as_json,"use.office.raw_output_exists","Choose a new XML output path"); }
        if !write_file_atomic(dest,opc::read(book,part)) { return emit_err(as_json,"use.office.raw_output_write_failed","Cannot write XML output"); }
        receipt.append("\"outputPath\":");
        json::format_string(receipt,dest);
        receipt.push(',');
    }
    receipt.append(res[1..]);
    emit_ok(as_json,str("Exported ",part," to ",dest),receipt[..]);
    return 0;
}

fn cmd_raw_set(file_path: const u8[:], part: const u8[:], input_xml_path: const u8[:], out_path: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    let package_issue = open_book(file_path, book, raw_len, dig, out_path);
    if package_issue.len > 0 { return emit_err(as_json,package_issue,office_input_message(package_issue)); }
    var xml_bytes: u8[>..] = [];
    let read = read_input(input_xml_path,ooxml_edit::RAW_LIMIT,xml_bytes);
    if read == INPUT_TOO_LARGE { return emit_err(as_json,"use.office.raw_input_too_large","XML input exceeds 8 MiB"); }
    if read.len > 0 { return emit_err(as_json,read,"Failed to read XML input"); }
    var path: u8[>..] = [];
    let issue = ooxml_edit::replace_xml_part(book,part,xml_bytes[..],path);
    if issue.len > 0 { return emit_err(as_json,issue,"Cannot replace this XML part"); }
    let dest = if out_path.len > 0 { out_path } else { file_path };
    var out_len: i64 = 0;
    var out_sha: u8[>..] = [];
    if !persist_book(book, dest, out_len, out_sha) { return emit_err(as_json, "use.office.package_save_failed", "Failed to save document"); }
    var data = str("{\"operation\":\"raw-set\",\"changed\":true");
    office_dump::field(data,"part",path[..]);
    office_dump::field(data,"inputPath",input_xml_path);
    office_dump::field(data,"kind",opc::kind_name(opc::detect_kind(book)));
    office_dump::field(data,"outputPath",dest);
    format(data,",\"inPlace\":",edit_in_place(file_path,dest),",\"revision\":{\"archiveBytes\":",out_len,",\"sha256\":\"",out_sha[..],"\"}}");
    emit_ok(as_json,"Updated raw XML part.",data[..]);
    return 0;
}

fn cmd_add(file_path: const u8[:], parent: const u8[:], item_type: const u8[:], text: const u8[:], argv: const u8[:][:], out_path: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    let package_issue = open_book(file_path, book, raw_len, dig, out_path);
    if package_issue.len > 0 { return emit_err(as_json,package_issue,office_input_message(package_issue)); }
    var new_path: u8[>..] = [];
    var node_json: u8[>..] = [];
    var op_name: const u8[:] = "";
    var ok = false;
    if item_type == "paragraph" || item_type == "slide" {
        for i in (argv.len/2) {
            let key = argv[2*i];
            if key != "type" && key != "text" && key != "output" && key != "json" {
                return emit_err(as_json,"use.cli.invalid_usage",str("Unexpected --",key," for a ",item_type));
            }
        }
    }
    if item_type == "paragraph" {
        op_name = "add-paragraph";
        let issue = ooxml_edit::insert_paragraph(book,parent,text,new_path,node_json,true);
        if issue.len > 0 { return emit_err(as_json,issue,"Cannot insert this paragraph"); }
        ok = true;
    } else if item_type == "worksheet" || item_type == "sheet" {
        for i in (argv.len/2) {
            let key = argv[2*i];
            if key != "type" && key != "name" && key != "output" && key != "json" {
                return emit_err(as_json,"use.cli.invalid_usage",str("Unexpected --",key," for a worksheet"));
            }
        }
        if parent != "/" { return emit_err(as_json,"use.office.mutation_path_unsupported","Add worksheets to /"); }
        let name = flag_val(argv,"--name");
        if name.len == 0 { return emit_err(as_json,"use.cli.invalid_usage","A worksheet requires --name"); }
        let issue = xlsx_ops::add_sheet(book,name);
        if issue.len > 0 { return emit_err(as_json,issue,"Cannot create this worksheet"); }
        op_name = "add-worksheet";
        format(new_path,"/",name);
        ok = ooxml::get_node_json(book,new_path[..],1,node_json);
    } else if item_type == "slide" {
        op_name = "add-slide";
        let issue = office_edit::append_slide(book,parent,text,new_path,node_json);
        if issue.len > 0 { return emit_err(as_json,issue,"Cannot add this slide"); }
        ok = true;
    } else if item_type == "table" || item_type == "tbl" {
        if opc::detect_kind(book) == opc::KIND_SPREADSHEET {
            return edit_sheet_table(book,"add",file_path,parent,argv,out_path,as_json);
        }
        for i in (argv.len/2) {
            let name = argv[2*i];
            if name != "type" && name != "json" && name != "output" && name != "rows" && name != "columns" {
                return emit_err(as_json,"use.cli.invalid_usage","Expected only table dimensions for this document");
            }
        }
        op_name = "add-table";
        let r = flag_val(argv,"--rows");
        let c = flag_val(argv,"--columns");
        let rows,valid_rows = parse_int(if r.len == 0 { "1" } else { r });
        let cols,valid_cols = parse_int(if c.len == 0 { "1" } else { c });
        if !valid_rows || !valid_cols || rows < 0 || cols < 0 {
            return emit_err(as_json,"use.cli.invalid_usage","Use unsigned integers for table dimensions");
        }
        if opc::detect_kind(book) == opc::KIND_PRESENTATION {
            let failure = slide_tables::insert(book,parent,rows,cols,new_path);
            if failure.len > 0 { return emit_err(as_json,failure,"Cannot insert a presentation table"); }
            return save_slide_table(book,"add",op_name,file_path,parent,new_path[..],out_path,as_json);
        }
        let error = ooxml_rich::insert_word_table(book,parent,rows,cols,new_path,node_json);
        if error.len > 0 { return emit_err(as_json,error,"Cannot insert a table at this location with these dimensions"); }
        ok = true;
    } else if item_type == "comment" || item_type == "note-comment" {
        return comment_command(book,"add",file_path,parent,argv,out_path,as_json);
    } else if item_type == "picture" || item_type == "image" || item_type == "img" {
        return picture_command(book,file_path,parent,argv,out_path,as_json);
    } else if item_type == "shape" {
        var x = 914400;
        var y = 0;
        for i in (argv.len/2) {
            let key = argv[2*i];
            if key == "type" || key == "text" || key == "output" || key == "json" { continue; }
            if key != "x-emu" && key != "y-emu" {
                return emit_err(as_json,"use.cli.invalid_usage",str("Unexpected --",key," for a shape"));
            }
            let value,valid = parse_int(argv[2*i+1]);
            if !valid {
                return emit_err(as_json,"use.cli.invalid_usage","Expected an integer shape coordinate in EMU");
            }
            if key == "x-emu" { x = value; } else { y = value; }
        }
        let error = slide_shapes::add(book,parent,text,x,y,has_flag(argv,"--y-emu"),new_path,node_json);
        if error == ooxml_rich::SHAPE_COORDINATE {
            return emit_err(as_json,"use.cli.invalid_usage","Shape coordinates must be between -100000000 and 100000000 EMU");
        }
        if error.len > 0 { return emit_err(as_json,error,"Cannot add a shape at this location"); }
        return save_node_edit(book,"add","add-shape",file_path,parent,new_path[..],node_json[..],out_path,as_json);
    } else {
        return emit_err(as_json, "use.office.unsupported_type", str("Unsupported add --type: ", item_type));
    }
    if !ok { return emit_err(as_json, "use.office.add_failed", "Failed to add node"); }
    return save_node_edit(book,"add",op_name,file_path,parent,new_path[..],node_json[..],out_path,as_json);
}

fn cmd_set(file_path: const u8[:], target_path: const u8[:], argv: const u8[:][:], typed_bool: i64, merge: i64, patch: docx_format::RunPatch&, cell: xlsx_ops::CellFormat&, out_path: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var original: u8[>..] = [];
    let package_issue = read_package(file_path,book,original,out_path);
    if package_issue.len > 0 { return emit_err(as_json,package_issue,office_input_message(package_issue)); }
    let kind = opc::detect_kind(book);
    let dest = if out_path.len > 0 { out_path } else { file_path };
    if ooxml::comment_path(target_path) {
        return comment_command(book,"set",file_path,target_path,argv,out_path,as_json);
    }
    let is_formula = has_flag(argv,"--formula");
    if has_flag(argv,"--text") && has_flag(argv,"--number") {
        return emit_err(as_json,"use.cli.invalid_usage","Specify a single cell value");
    }
    let aligned = cell.horizontal.len > 0;
    let extra = xlsx_ops::non_font_options(cell);
    let run_format = docx_format::has_style(patch) || cell.centipoints > 0;
    if kind == opc::KIND_SPREADSHEET && run_format {
        let issue = xlsx_ops::set_font(cell,patch,cell.centipoints);
        if issue.len > 0 { return emit_err(as_json,issue,"Unsupported spreadsheet text properties"); }
    } else if kind == opc::KIND_WORD && cell.centipoints > 0 {
        if cell.centipoints%50 != 0 { return emit_err(as_json,"use.office.font_size_unsupported","Word requires half-point increments"); }
        patch.half_points = cell.centipoints/50;
    }
    let formatted = aligned || extra || run_format;
    let sheet_format = kind == opc::KIND_SPREADSHEET && formatted;
    if merge >= 0 && kind != opc::KIND_SPREADSHEET {
        return emit_err(as_json,"use.office.mutation_type_unsupported","Merging requires an XLSX cell or range");
    }
    if !sheet_format && (extra || (aligned && run_format)) {
        return emit_err(as_json,"use.office.mutation_type_unsupported","Use separate targets for runs, paragraphs and spreadsheet cells");
    }
    if formatted && !sheet_format && ((kind != opc::KIND_WORD && kind != opc::KIND_PRESENTATION) ||
                                      typed_bool >= 0 || is_formula || has_flag(argv,"--number")) {
        return emit_err(as_json,"use.office.mutation_type_unsupported","Formatting requires a paragraph or run");
    }
    let text_val = flag_val(argv, "--text");
    let num_val = flag_val(argv, "--number");
    var is_num = false;
    var val: const u8[:] = text_val;
    if has_flag(argv, "--number") { is_num = true; val = num_val; }
    else if merge < 0 && typed_bool < 0 && !is_formula && !formatted && !has_flag(argv, "--text") { return emit_err(as_json, "use.office.usage", "set requires --text, --number, --formula, or --find/--replace"); }

    var node_json: u8[>..] = [];
    let typed = typed_bool >= 0 || is_formula;
    let content = typed || has_flag(argv,"--text") || is_num;
    var changed = true;
    if typed && (has_flag(argv,"--text") || is_num || (typed_bool >= 0 && is_formula)) {
        return emit_err(as_json,"use.cli.invalid_usage","Specify a single cell value");
    }
    if kind == opc::KIND_SPREADSHEET {
        let value_kind = if is_formula { xlsx_ops::FORMULA_VALUE }
            else if typed_bool >= 0 { xlsx_ops::BOOL_VALUE }
            else if is_num { xlsx_ops::NUMBER_VALUE }
            else if content { xlsx_ops::TEXT_VALUE } else { xlsx_ops::KEEP_VALUE };
        let raw = if is_formula { flag_val(argv,"--formula") }
            else if typed_bool >= 0 { if typed_bool == 1 { "true" } else { "false" } } else { val };
        var result = xlsx_ops::CellEditResult { .. };
        let err = xlsx_ops::set_cells(book,target_path,cell,value_kind,raw,merge,result,node_json);
        if err == xlsx_ops::FORMULA_INVALID { return formula_failure(as_json,result.syntax); }
        if result.conflicts.len > 0 { return merge_failure(as_json,err,result); }
        if err.len > 0 { return emit_err(as_json,err,"Cannot update XLSX cell or range"); }
        changed = result.changed;
    } else if typed {
        return emit_err(as_json,"use.office.mutation_type_unsupported","Cell values require an XLSX workbook");
    } else if !is_num && (kind == opc::KIND_WORD || (kind == opc::KIND_PRESENTATION &&
                          (formatted || find(target_path,"/paragraph[") >= 0))) {
        let set_text = has_flag(argv,"--text");
        let err = if kind == opc::KIND_WORD {
            docx_format::format_target(book,target_path,patch,cell.horizontal[..],set_text,text_val,true)
        } else {
            slide_format::format_target(book,target_path,patch,cell.horizontal[..],cell.centipoints,set_text,text_val)
        };
        if err.len > 0 { return emit_err(as_json,err,"Cannot update this text or formatting"); }
        if !ooxml::get_node_json(book,target_path,0,node_json) { return emit_err(as_json,"use.office.set_failed","Cannot read updated text"); }
    } else if kind == opc::KIND_PRESENTATION && !is_num && find(target_path,"/shape[") >= 0 {
        let error = slide_shapes::set_text(book,target_path,text_val,node_json);
        if error.len > 0 { return emit_err(as_json,error,"Cannot update presentation shape text"); }
    } else if !ooxml_edit::set_value(book, target_path, val, is_num, node_json) {
        return emit_err(as_json, "use.office.set_failed", str("Failed to set ", target_path));
    }
    var out_len = 0;
    var out_sha: u8[>..] = [];
    if !persist_edit(book,file_path,dest,original[..],changed,out_len,out_sha) {
        return emit_err(as_json,"use.office.package_save_failed","Failed to save document");
    }
    var tpj: u8[>..] = []; json::format_string(tpj, target_path);
    var dj: u8[>..] = []; json::format_string(dj, dest);
    let op = if merge == 1 { if content || formatted { "set-and-merge-cells" } else { "merge-cells" } }
             else if merge == 0 { if content || formatted { "set-and-unmerge-cells" } else { "unmerge-cells" } }
             else if extra && (aligned || run_format) { if content { "set-content-and-text-and-cell-format" } else { "set-text-and-cell-format" } }
             else if extra { if content { "set-content-and-cell-format" } else { "set-cell-format" } }
             else if formatted { if content { "set-content-and-text-format" } else { "set-text-format" } }
             else if typed || (is_num && kind == opc::KIND_SPREADSHEET) { "set-cell-value" }
             else if is_num { "set-number" } else { "set-text" };
    let data = str("{\"operation\":\"", op, "\",\"changed\":",changed,",\"path\":", tpj[..], ",\"node\":", node_json[..],
        ",\"kind\":\"", opc::kind_name(kind), "\",\"outputPath\":", dj[..], ",\"inPlace\":", edit_in_place(file_path,dest),
        ",\"revision\":{\"archiveBytes\":", out_len, ",\"sha256\":\"", out_sha[..], "\"}}");
    emit_ok(as_json, str("Updated ", target_path), data);
    return 0;
}

fn cmd_move_copy(file_path: const u8[:], target_path: const u8[:], argv: const u8[:][:], is_copy: bool, out_path: const u8[:], as_json: bool) -> i64 {
    let parent = flag_val(argv,"--to");
    let before = flag_val(argv,"--before");
    let after = flag_val(argv,"--after");
    let index = flag_val(argv,"--index");
    if (before.len > 0 && after.len > 0) || (index.len > 0 && (before.len > 0 || after.len > 0)) {
        return emit_err(as_json,"use.cli.invalid_usage","Choose only one of --index, --before and --after");
    }
    var position = ooxml_rich::BlockPosition { anchor: if after.len > 0 { after } else { before }, after: after.len > 0, .. };
    if index.len > 0 {
        let n,valid = parse_int(index);
        if !valid || n < 0 { return emit_err(as_json,"use.cli.invalid_usage","--index must be non-negative"); }
        position.index = n;
    }
    var book = opc::Book { .. };
    var original: u8[>..] = [];
    let package_issue = read_package(file_path,book,original, out_path);
    if package_issue.len > 0 { return emit_err(as_json,package_issue,office_input_message(package_issue)); }
    var result: u8[>..] = [];
    let kind = opc::detect_kind(book);
    let name = flag_val(argv,"--name");
    if kind != opc::KIND_SPREADSHEET && has_flag(argv,"--name") {
        return emit_err(as_json,"use.office.mutation_option_unsupported","Only worksheet copies accept --name");
    }
    var changed = true;
    let err = office_edit::arrange(book,kind,target_path,parent,name,position,is_copy,result,changed);
    if err.len > 0 { return emit_err(as_json,err,"Cannot place document node"); }
    var node: u8[>..] = [];
    if !ooxml::get_node_json(book,result[..],2,node) { return emit_err(as_json,"use.office.arrange_failed","Cannot read resulting node"); }
    let dest = if out_path.len > 0 { out_path } else { file_path };
    var out_len: i64 = 0; var out_sha: u8[>..] = [];
    if !persist_edit(book,file_path,dest,original[..],changed,out_len,out_sha) {
        return emit_err(as_json,"use.office.package_save_failed","Failed to write document");
    }
    let op = if is_copy { "copy" } else { "move" };
    if kind != opc::KIND_SPREADSHEET {
        changed = is_copy || target_path != result[..] || position.index >= 0 || position.anchor.len > 0;
    }
    var data: u8[>..] = [];
    format(data,"{\"operation\":\"",op,"\",\"changed\":",changed,",\"path\":");
    json::format_string(data,target_path);
    data.append(",\"to\":");
    if parent.len > 0 { json::format_string(data,parent); } else { data.append("null"); }
    if is_copy {
        data.append(",\"name\":");
        if name.len > 0 { json::format_string(data,name); }
        else { data.append("null"); }
    }
    data.append(",\"position\":");
    if position.index >= 0 { format(data,"{\"kind\":\"index\",\"index\":",position.index,"}"); }
    else if position.anchor.len > 0 {
        format(data,"{\"kind\":\"",if position.after { "after" } else { "before" },"\",\"path\":");
        json::format_string(data,position.anchor);
        data.push('}');
    } else { data.append("null"); }
    data.append(",\"resultPath\":");
    json::format_string(data,result[..]);
    format(data,",\"node\":",node[..],",\"kind\":\"",opc::kind_name(kind),"\",\"outputPath\":");
    json::format_string(data,dest);
    format(data,",\"inPlace\":",edit_in_place(file_path,dest),",\"revision\":{\"archiveBytes\":",out_len,",\"sha256\":\"",out_sha[..],"\"}}");
    emit_ok(as_json,str("Completed ",op," at ",result[..]),data[..]);
    return 0;
}
