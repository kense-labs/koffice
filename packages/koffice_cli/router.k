namespace office_cli;
fn desktop_topic(as_json: bool, schema: bool) -> i64 {
    var doc: u8[>..] = [];
    office_catalog::desktop_document(as_json || schema,doc);
    emit_ok(as_json,doc[..],doc[..]);
    return 0;
}

// KCLI owns option scopes, repetition, positional bounds and the literal -- boundary.
// Only canonical option names and their values reach the command handlers.
fn dispatch(words: const u8[:][:], program: const u8[:] = "koffice-cli") -> i64 {
    var app = kcli::AppSpec { .. };
    var effects: i64[>..] = [];
    office_catalog::build(app,effects,program,VERSION);
    var inv = kcli::Invocation { .. };
    var args_in: const u8[:][>..] = [];
    var json_count = 0;
    var literal = false;
    for word in words {
        if !literal && word == "--json" { json_count++; continue; }
        if args_in.len == 0 && word == "native" { continue; }
        if word == "--" { literal = true; }
        args_in.push(word);
    }
    // A completed --json belongs to the user's command, not the shell protocol.
    let completing = words.len > 1 && words[0] == "__complete" && words[words.len-1] != "--json";
    let as_json = json_count > 0 && !completing;
    if args_in.len == 0 { args_in.push("--help"); }
    if args_in[0] == "watch" && json_count > 1 {
        return emit_err(true,"use.cli.invalid_usage","--json may be specified only once");
    }
    if args_in.len == 2 && args_in[1] == "desktop" &&
       (args_in[0] == "schema" || args_in[0] == "help" || args_in[0] == "--help" || args_in[0] == "-h") {
        return desktop_topic(as_json,args_in[0] == "schema");
    }
    if args_in[0] == "-V" { args_in[0] = "--version"; }
    let group = if args_in[0] == "schema" || args_in[0] == "help" { 1 } else { 0 };
    if group < args_in.len && (args_in[group] == "collab" || args_in[group] == "collaboration") {
        if args_in.len == 1 { args_in.push("--help"); }
        if args_in.len > group+1 && args_in[group+1] == "synchronize" { args_in[group+1] = "diff"; }
    }
    if args_in.len == 1 && args_in[0] == "skills" { args_in.push("list"); }
    if args_in.len == 2 && args_in[1] == "help" &&
       (args_in[0] == "collab" || args_in[0] == "collaboration" || args_in[0] == "skills") { args_in[1] = "--help"; }
    var ctx = kcli::Context { .. };
    kcli::ctx_init_memory(ctx);
    let config: kcli::ConfigEntry[..1] = [];
    if !kcli::parse_argv(app,args_in[..],inv) || !kcli::resolve_and_check(app,ctx,config[..],inv) {
        // kcli may include an unexpected positional in its hint. Never echo secrets.
        let safe = if inv.code[..] == "unexpected_argument" { "Unexpected positional argument" } else { inv.error[..] };
        return emit_err(as_json,"use.cli.invalid_usage",safe);
    }
    let selected = app.commands[inv.command];
    if inv.action == kcli::ACTION_HELP || selected.name[..] == "schema" {
        office_catalog::replica_discovery(app);
        var target = inv.command;
        if inv.action != kcli::ACTION_HELP {
            target = 0;
            for item in inv.positionals {
                target = kcli::find_child_command(app,target,kcli::pool_get(inv.pool[..],item));
                if target < 0 { return emit_err(as_json,"use.cli.invalid_usage","Unknown command path"); }
            }
        }
        var doc: u8[>..] = [];
        if as_json || inv.action != kcli::ACTION_HELP {
            office_catalog::describe(app,effects[..],target,doc);
        } else {
            kcli::render_help(app,target,92,false,doc);
            if target == 0 && program == "koffice" {
                doc.push('\n');
                office_catalog::desktop_document(false,doc);
            }
        }
        emit_ok(as_json,doc[..],doc[..]);
        return 0;
    }
    if inv.action == kcli::ACTION_COMPLETION || inv.action == kcli::ACTION_COMPLETE {
        var output: u8[>..] = [];
        if inv.action == kcli::ACTION_COMPLETE {
            office_catalog::complete(app,args_in[1..],output);
        } else if !kcli::generate_completion_script(app,kcli::positional_text(inv,0),output) {
            return emit_err(as_json,"use.cli.invalid_usage","Unsupported completion shell");
        }
        var encoded: u8[>..] = [];
        json::format_string(encoded,output[..]);
        emit_ok(as_json,output[..],str("{\"completion\":",encoded[..],"}"));
        return 0;
    }
    if inv.action == kcli::ACTION_VERSION || selected.name[..] == "version" {
        if program == "koffice" {
            // The desktop flags historically return JSON even without --json.
            emit_ok(as_json || inv.action == kcli::ACTION_VERSION,VERSION,
                    str("{\"app\":\"koffice\",\"version\":\"",VERSION,
                        "\",\"surfaces\":[\"document\",\"spreadsheet\",\"presentation\",\"markdown\",\"pdf\"]}"));
        } else {
            emit_ok(as_json,VERSION,str("{\"version\":\"",VERSION,"\"}"));
        }
        return 0;
    }
    var pos: const u8[:][>..] = [];
    if selected.parent != 0 { pos.push(app.commands[selected.parent].name[..]); }
    pos.push(app.commands[inv.command].name[..]);
    for item in inv.positionals { pos.push(kcli::pool_get(inv.pool[..],item)); }
    var flags: const u8[:][>..] = [];
    for item in inv.values {
        let value = kcli::pool_get(inv.pool[..],item.span);
        let name = app.flags[item.flag].name[..];
        if app.flags[item.flag].kind == kcli::KIND_SWITCH && !kcli::resolved_active(inv,item.flag) { continue; }
        if value.len == 0 && name != "text" && name != "find" && name != "replace" && name != "font-family" && name != "language" && name != "number-format" && name != "comment" &&
           !validation_option(name) && !conditional_clearable(name) {
            return emit_err(as_json,"use.cli.invalid_usage",str("Missing value for --",name));
        }
        flags.push(name);
        flags.push(value);
    }
    return execute(pos[..],flags[..],as_json);
}

fn execute(pos: const u8[:][:], argv: const u8[:][:], as_json: bool) -> i64 {
    let cmd = pos[0];
    let out_path = flag_val(argv,"--output");
    if cmd == "set" && (has_flag(argv,"--find") || has_flag(argv,"--replace") ||
                        has_flag(argv,"--regex") || has_flag(argv,"--occurrence")) {
        return cmd_replace(pos[1],pos[2],argv,out_path,as_json);
    }
    if cmd == "add" {
        let kind = flag_val(argv,"--type");
        let note = kind == "comment" || kind == "note-comment";
        if !note && (has_flag(argv,"--author") || has_flag(argv,"--initials") ||
           (kind != "shape" && (has_flag(argv,"--x-emu") || has_flag(argv,"--y-emu")))) {
            return emit_err(as_json,"use.cli.invalid_usage","Comment options require --type comment");
        }
        if kind != "picture" && kind != "image" && kind != "img" &&
           (has_flag(argv,"--input") || has_flag(argv,"--alt") || has_flag(argv,"--width") || has_flag(argv,"--height")) {
            return emit_err(as_json,"use.cli.invalid_usage","Image options require --type picture");
        }
    }
    if cmd == "set" && !ooxml::comment_path(pos[2]) &&
       (has_flag(argv,"--author") || has_flag(argv,"--initials") || has_flag(argv,"--x-emu") || has_flag(argv,"--y-emu")) {
        return emit_err(as_json,"use.cli.invalid_usage","Comment options require a comment path");
    }
    if (cmd == "add" || cmd == "set" || cmd == "remove") && pos.len > 2 &&
       named_request(cmd,pos[2],flag_val(argv,"--type")) {
        return cmd_named_range(cmd,pos[1],pos[2],argv,out_path,as_json);
    }
    if cmd == "add" || cmd == "set" || cmd == "remove" {
        let kind = flag_val(argv,"--type");
        if hyperlink_request(cmd,pos[2],kind,argv) { return cmd_hyperlink(cmd,pos[1],pos[2],argv,out_path,as_json); }
        let conditional = if cmd == "add" { kind == "cf" || kind == "conditional-format" || kind == "conditional-formatting" || kind == "conditionalformatting" }
                          else { xlsx_ops::conditional_target(pos[2]) > 0 };
        if conditional { return cmd_conditional(cmd,pos[1],pos[2],argv,out_path,as_json); }
        let validation = if cmd == "add" { kind == "data-validation" || kind == "datavalidation" || kind == "validation" }
                         else { xlsx_ops::validation_target(pos[2]) > 0 };
        if validation { return cmd_validation(cmd,pos[1],pos[2],argv,out_path,as_json); }
        if cmd == "add" && (kind == "table" || kind == "tbl") {
            return cmd_add(pos[1],pos[2],kind,flag_val(argv,"--text"),argv,out_path,as_json);
        }
        var slide = ooxml::SlideTablePath { .. };
        let slide_table = cmd != "add" && !(cmd == "set" && find(pos[2],"/paragraph[") >= 0) &&
                          ooxml::slide_table_path(pos[2],slide);
        if (cmd == "add" && slide_table_kind(kind) > 0) || slide_table || has_flag(argv,"--width-emu") {
            return cmd_slide_table(cmd,pos[1],pos[2],argv,out_path,as_json);
        }
        if cmd == "add" && has_flag(argv,"--index") {
            return emit_err(as_json,"use.cli.invalid_usage","--index is supported for presentation table columns");
        }
        let table = cmd != "add" && xlsx_ops::table_target(pos[2]) > 0;
        let filter = if cmd == "add" { kind == "auto-filter" || kind == "autofilter" || kind == "filter" }
                     else { office_edit::filter_target(pos[2],cmd == "set") };
        if table || filter { return cmd_sheet_table(cmd,pos[1],pos[2],argv,table,out_path,as_json); }
        for j in (argv.len/2) {
            let name = argv[2*j];
            let named = name == "scope" || name == "ref" || name == "comment" || name == "volatile" || (cmd == "set" && name == "name");
            let conditional_style = cmd == "add" && (name == "bold" || name == "text-color" || name == "formula" || name == "fill");
            if !named && !conditional_style && !validation_option(name) && !conditional_option(name) && !table_option(name) { continue; }
            return emit_err(as_json,"use.cli.invalid_usage",str("Unexpected --",name," for this target"));
        }
    }
    var typed_bool = -1;
    var merge = -1;
    var cell = xlsx_ops::CellFormat { .. };
    var patch = docx_format::RunPatch { .. };
    var copy_position = 0;
    var plan = xlsx_ops::SortPlan { .. };
    var sort_keys: u8[>..] = [];
    var header = false;
    var i = 0;
    while i < argv.len {
        let name = argv[i];
        let value = argv[i+1];
        if name == "boolean" || name == "merge-cells" || name == "case-sensitive" || name == "header" ||
           name == "bold" || name == "italic" || name == "strikethrough" || name == "double-strikethrough" {
            let v = formula::lower_ascii(value);
            if v[..] != "true" && v[..] != "false" { return emit_err(as_json,"use.cli.invalid_usage",str("--",name," requires true or false")); }
            let state = if v[..] == "true" { 1 } else { 0 };
            if name == "boolean" { typed_bool = state; }
            else if name == "merge-cells" { merge = state; }
            else if name == "bold" { patch.bold = state; }
            else if name == "italic" { patch.italic = state; }
            else if name == "strikethrough" { patch.strike = state; }
            else if name == "double-strikethrough" { patch.double_strike = state; }
            else if name == "header" { header = v[..] == "true"; }
            else { plan.sensitive = v[..] == "true"; }
        } else if starts_with(name,"border-") || name == "number-format" || name == "fill" || name == "align" || name == "vertical-align" || name == "wrap-text" || name == "shrink-to-fit" ||
                  name == "reading-order" || name == "indent" || name == "text-rotation" {
            let err = xlsx_ops::cell_format_option(cell,name,value);
            if err.len > 0 { return emit_err(as_json,err,str("Invalid value for --",name)); }
        } else if name == "underline" {
            let v = formula::lower_ascii(value);
            if v[..] == "none" { patch.underline = 0; }
            else if v[..] == "single" { patch.underline = 1; }
            else if v[..] == "double" { patch.underline = 2; }
            else { return emit_err(as_json,"use.cli.invalid_usage","--underline requires none, single or double"); }
        } else if name == "font-size" {
            cell.centipoints = docx_format::centipoints(value);
            if cell.centipoints == 0 { return emit_err(as_json,"use.cli.invalid_usage","--font-size requires 1 to 400 points"); }
        } else if name == "font-family" {
            if !docx_format::set_family(patch,value) {
                return emit_err(as_json,"use.office.font_family_invalid","Expected 1-255 UTF-8 bytes without controls or surrounding space");
            }
        } else if name == "language" {
            if !docx_format::set_language(patch,value) { return emit_err(as_json,"use.office.language_invalid","Expected a language tag such as zh-CN"); }
        } else if name == "text-color" {
            if !docx_format::set_color(patch,value) { return emit_err(as_json,"use.cli.invalid_usage","Expected six RGB digits with optional #"); }
        } else if name == "highlight" {
            if !docx_format::set_highlight(patch,value) { return emit_err(as_json,"use.cli.invalid_usage","Unsupported Word highlight color"); }
        } else if name == "script" {
            if !docx_format::set_script(patch,value) { return emit_err(as_json,"use.cli.invalid_usage","Expected baseline, superscript or subscript"); }
        } else if name == "text-case" {
            if !docx_format::set_case(patch,value) { return emit_err(as_json,"use.cli.invalid_usage","Expected none, small-caps or all-caps"); }
        } else if name == "key" {
            if plan.keys.len == 64 { return emit_err(as_json,"use.office.spreadsheet_sort_key_limit","Too many sort keys"); }
            let issue = add_sort_key(plan,value,sort_keys);
            if issue.len > 0 { return emit_err(as_json,issue,"Invalid sort key"); }
        } else if name == "position" {
            let v,ok = parse_int(value);
            if !ok || v < 1 { return emit_err(as_json,"use.cli.invalid_usage","--position must be at least 1"); }
            copy_position = v;
        }
        i += 2;
    }
    if cmd == "mcp" { return serve_mcp(); }
    if cmd == "compat" {
        var provider: u8[>..] = [];
        let reason = compat::resolve(pos[1] == "install",VERSION,provider);
        if reason.len > 0 { return emit_err(as_json,reason,"Compatibility provider is unavailable."); }
        emit_ok(as_json,provider[..],provider[..]);
        return 0;
    }
    if cmd == "collab" { return cmd_collab(pos, argv, out_path, as_json); }
    if cmd == "skills" { return cmd_skills(pos,has_flag(argv,"--full"),as_json); }
    if cmd == "validate" {
        return cmd_validate(pos[1], as_json);
    }
    if cmd == "create" {
        return cmd_create(pos[1], as_json, has_flag(argv,"--force"));
    }
    if cmd == "get" {
        let p = if pos.len == 3 { pos[2] } else { "/" };
        var d: i64 = 1;
        let ds = flag_val(argv, "--depth");
        if ds.len > 0 { let n, ok = parse_int(ds); if !ok { return emit_err(as_json, "use.office.usage", "invalid --depth"); } d = n; }
        return cmd_get(pos[1], p, d, as_json);
    }
    if cmd == "query" {
        return cmd_query(pos[1], pos[2], as_json);
    }
    if cmd == "find" {
        let p = if pos.len == 3 { pos[2] } else { "/" };
        let fnd = flag_val(argv, "--find");
        var lim: i64 = 50;
        let ls = flag_val(argv, "--limit");
        if ls.len > 0 { let n, ok = parse_int(ls); if !ok { return emit_err(as_json, "use.office.usage", "invalid --limit"); } lim = n; }
        return cmd_find(pos[1], p, fnd, lim, as_json, has_flag(argv,"--regex"));
    }
    if cmd == "view" {
        return cmd_view(pos[1], pos[2], argv, as_json);
    }
    if cmd == "raw" {
        return cmd_raw(pos[1], pos[2], out_path, as_json);
    }
    if cmd == "raw-set" {
        return cmd_raw_set(pos[1], pos[2], flag_val(argv, "--input"), out_path, as_json);
    }
    if cmd == "add" {
        return cmd_add(pos[1], pos[2], flag_val(argv, "--type"), flag_val(argv, "--text"), argv, out_path, as_json);
    }
    if cmd == "set" {
        if cell.border.active && !xlsx_ops::resolve_border(cell.border) {
            return emit_err(as_json,"use.cli.invalid_usage","Specify a non-none border style for each border color");
        }
        return cmd_set(pos[1], pos[2], argv, typed_bool, merge, patch, cell, out_path, as_json);
    }
    if cmd == "remove" {
        return cmd_remove(pos[1], pos[2], out_path, as_json);
    }
    if cmd == "swap" {
        return cmd_swap(pos[1], pos[2], pos[3], out_path, as_json);
    }
    if cmd == "merge" {
        return cmd_merge(pos[1], pos[2], flag_val(argv, "--data"), has_flag(argv, "--force"), as_json);
    }
    if cmd == "batch" {
        return cmd_batch(pos[1], flag_val(argv, "--input"), out_path, as_json);
    }
    if cmd == "export-pdf" {
        return cmd_export_pdf(pos[1], out_path, as_json);
    }
    if cmd == "recalculate" {
        return cmd_recalculate(pos[1], out_path, as_json);
    }
    if cmd == "import" {
        let pipe = has_flag(argv,"--stdin");
        let named = flag_val(argv, "--file");
        if !((pos.len == 3 && pipe != (named.len > 0)) ||
             (pos.len == 4 && named.len == 0 && !pipe && !starts_with(pos[3],"--"))) {
            return emit_err(as_json, "use.cli.invalid_usage", "office native import requires exactly one source");
        }
        let src_f = if pipe || named.len > 0 { named } else { pos[3] };
        let style = formula::lower_ascii(flag_val(argv,"--format"));
        if style.len > 0 && style[..] != "csv" && style[..] != "tsv" { return emit_err(as_json,"use.cli.invalid_usage","--format requires csv or tsv"); }
        let is_tsv = style[..] == "tsv" || (style.len == 0 && (ends_with(src_f, ".tsv") || ends_with(src_f, ".tab")));
        return cmd_import_csv(pos[1], pos[2], src_f, pipe, is_tsv, header, flag_val(argv, "--start-cell"), out_path, as_json);
    }
    if cmd == "insert-rows" || cmd == "delete-rows" || cmd == "insert-columns" || cmd == "delete-columns" {
        let count = if has_flag(argv,"--count") { flag_val(argv,"--count") } else { "1" };
        let n,ok = parse_int(count);
        if !ok { return emit_err(as_json,"use.cli.invalid_usage","Invalid row or column count"); }
        return cmd_shift_rc(cmd,pos[1],pos[2],pos[3],n,out_path,as_json);
    }
    if cmd == "rename-sheet" || cmd == "copy-sheet" {
        return cmd_sheet_op(pos[1], pos[2], pos[3], cmd == "copy-sheet", copy_position, out_path, as_json);
    }
    if cmd == "move-sheet" {
        let p1, okp = parse_int(pos[3]);
        if !okp { return emit_err(as_json, "use.office.usage", "invalid position"); }
        return cmd_move_sheet(pos[1], pos[2], p1, out_path, as_json);
    }
    if cmd == "sort" {
        if plan.keys.len == 0 { return emit_err(as_json,"use.cli.invalid_usage","Expected at least one sort key"); }
        plan.header = header;
        return cmd_sort_xlsx(pos[1],pos[2],plan,sort_keys[..],out_path,as_json);
    }
    if cmd == "dump" {
        return cmd_dump(pos[1],out_path,as_json,if pos.len > 2 { pos[2] } else { "/" });
    }
    if cmd == "move" || cmd == "copy" {
        return cmd_move_copy(pos[1], pos[2], argv, cmd == "copy", out_path, as_json);
    }
    if cmd == "add-part" {
        return cmd_add_part(pos[1], pos[2], flag_val(argv, "--type"), flag_val(argv, "--text"), out_path, as_json);
    }
    if cmd == "watch" {
        return cmd_watch(pos[1], argv, as_json);
    }
    if cmd == "encrypt" || cmd == "decrypt" || cmd == "sign" || cmd == "verify-sig" {
        return cmd_crypto(cmd,pos[1],argv,out_path,as_json);
    }
    if cmd == "bench" { return cmd_bench(as_json); }
    return emit_err(as_json, "use.office.usage", str("Unknown command: ", cmd));
}
