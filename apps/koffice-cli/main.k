// KOffice native CLI & MCP stdio server (M8: full OOXML/Markdown/PDF + Yjs v1 collab + 23 MCP tools).
import std;
import os;
import json;
import crypto;
import hex;
import koffice_policy;
import koffice_grapheme;
import koffice_opc;
import koffice_xml;
import koffice_formula;
import koffice_layout;
import koffice_docx;
import koffice_xlsx;
import koffice_pdf;
import koffice_markdown;
import koffice_collab;
import koffice_crypto;

const VERSION: const u8[:] = "0.1.0";

fn has_flag(argv: const u8[:][:], flag: const u8[:]) -> bool {
    for arg in argv {
        if arg == flag { return true; }
    }
    return false;
}

fn flag_val(argv: const u8[:][:], key: const u8[:]) -> const u8[:] {
    var i = 0;
    while i + 1 < argv.len {
        if argv[i] == key { return argv[i + 1]; }
        i++;
    }
    return "";
}

fn emit_ok(as_json: bool, human: const u8[:], data_json: const u8[:]) {
    if as_json {
        print("{\"schemaVersion\":1,\"ok\":true,\"data\":", data_json, "}");
    } else {
        print(human);
    }
}

fn emit_err(as_json: bool, code: const u8[:], message: const u8[:]) -> i64 {
    if as_json {
        var msg: u8[>..] = [];
        json::format_string(msg, message);
        var c: u8[>..] = [];
        json::format_string(c, code);
        print("{\"schemaVersion\":1,\"ok\":false,\"error\":{\"code\":", c[..], ",\"message\":", msg[..], "}}");
    } else {
        write_stderr(str("error [", code, "]: ", message, "\n"));
    }
    return 1;
}

fn sha256_hex(data: const u8[:]) -> u8[>..] {
    var st = crypto::sha256_init();
    crypto::sha256_update(st, data);
    let digest = crypto::sha256_final(st);
    var out: u8[>..] = [];
    hex::encode(out, digest[..]);
    return out;
}

fn open_book(path: const u8[:], book: opc::Book&, out_raw_len: i64&, out_sha: u8[>..]&) -> bool {
    var raw: u8[>..] = [];
    if !read_file(path, raw) { return false; }
    if !opc::open(raw, book) { return false; }
    if opc::detect_kind(book) == opc::KIND_UNKNOWN { return false; }
    out_raw_len = raw.len;
    out_sha.clear();
    out_sha.append(sha256_hex(raw)[..]);
    return true;
}

fn persist_book(book: const opc::Book&, dest: const u8[:], out_len: i64&, out_sha: u8[>..]&) -> bool {
    var bytes: u8[>..] = [];
    if !opc::save_book(book, bytes) { return false; }
    if !write_file_atomic(dest, bytes[..]) { return false; }
    out_len = bytes.len;
    out_sha.clear();
    out_sha.append(sha256_hex(bytes[..])[..]);
    return true;
}

fn is_pdf_path(path: const u8[:]) -> bool {
    return ends_with(path, ".pdf") || ends_with(path, ".PDF");
}

fn is_markdown_path(path: const u8[:]) -> bool {
    return ends_with(path, ".md") || ends_with(path, ".markdown") || ends_with(path, ".MD");
}

fn cmd_validate(path: const u8[:], as_json: bool) -> i64 {
    if is_pdf_path(path) {
        var raw: u8[>..] = [];
        if !read_file(path, raw) {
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
        if !read_file(path, raw) {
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
    if !open_book(path, book, raw_len, dig) {
        return emit_err(as_json, "use.office.package_invalid", str("Invalid OOXML package: ", path));
    }
    let kind = opc::detect_kind(book);
    var p_json: u8[>..] = [];
    json::format_string(p_json, path);
    let data = str("{\"valid\":true,\"kind\":\"", opc::kind_name(kind), "\",\"path\":", p_json[..], ",\"contentSha256\":\"", dig[..], "\",\"parts\":", book.parts.len, "}");
    emit_ok(as_json, str("Valid native ", opc::kind_name(kind), " document: ", path), data);
    return 0;
}

fn cmd_create(path: const u8[:], as_json: bool) -> i64 {
    let kind = opc::kind_for_path(path);
    if kind == opc::KIND_UNKNOWN {
        return emit_err(as_json, "use.office.document_kind_mismatch", str("Unsupported file extension: ", path));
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
    let data = str("{\"operation\":\"create\",\"created\":true,\"kind\":\"", opc::kind_name(kind), "\",\"outputPath\":", p_json[..], "}");
    emit_ok(as_json, str("Created blank native Office document '", path, "'."), data);
    return 0;
}

fn cmd_get(file_path: const u8[:], node_path: const u8[:], depth: i64, as_json: bool) -> i64 {
    if !policy::query_depth_ok(depth) { return emit_err(as_json, "use.office.depth_invalid", "--depth cannot exceed 64"); }
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    if !open_book(file_path, book, raw_len, dig) { return emit_err(as_json, "use.office.package_invalid", "Failed to open document"); }
    var node_json: u8[>..] = [];
    if !ooxml::get_node_json(book, node_path, depth, node_json) {
        return emit_err(as_json, "use.office.path_not_found", str("Path not found: ", node_path));
    }
    emit_ok(as_json, node_json[..], str("{\"node\":", node_json[..], "}"));
    return 0;
}

fn cmd_query(file_path: const u8[:], selector: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    if !open_book(file_path, book, raw_len, dig) { return emit_err(as_json, "use.office.package_invalid", "Failed to open document"); }
    var arr: u8[>..] = [];
    var total: i64 = 0;
    if !ooxml::query_json(book, selector, 200, arr, total) {
        return emit_err(as_json, "use.office.query_failed", "Query failed");
    }
    emit_ok(as_json, str("Matches: ", total), str("{\"matches\":", total, ",\"results\":[", arr[..], "]}"));
    return 0;
}

fn cmd_find(file_path: const u8[:], scope_path: const u8[:], needle: const u8[:], limit: i64, as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    if !open_book(file_path, book, raw_len, dig) { return emit_err(as_json, "use.office.package_invalid", "Failed to open document"); }
    var res: u8[>..] = [];
    var total: i64 = 0;
    if !ooxml::find_text_json(book, scope_path, needle, limit, res, total) {
        return emit_err(as_json, "use.office.find_failed", "Find text failed");
    }
    var sp_j: u8[>..] = [];
    json::format_string(sp_j, scope_path);
    let data = str("{\"operation\":\"find-text\",\"path\":", sp_j[..], ",\"matches\":", total, ",\"truncated\":", total > limit, ",\"result\":", res[..], "}");
    emit_ok(as_json, str("Found ", total, " match(es)."), data);
    return 0;
}

fn cmd_view(file_path: const u8[:], mode: const u8[:], argv: const u8[:][:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    if !open_book(file_path, book, raw_len, dig) { return emit_err(as_json, "use.office.package_invalid", "Failed to open document"); }
    var res: u8[>..] = [];
    var ok = false;
    if mode == "text" { ok = ooxml::view_text_json(book, res); }
    else if mode == "outline" { ok = ooxml::view_outline_json(book, res); }
    else if mode == "stats" { ok = ooxml::view_stats_json(book, res); }
    else if mode == "issues" {
        let ftype = flag_val(argv, "--type");
        var lim: i64 = 200;
        let ls = flag_val(argv, "--limit");
        if ls.len > 0 { let n, okn = parse_int(ls); if okn { lim = n; } }
        ooxml_issues::scan_issues_json(book, ftype, lim, res);
        ok = true;
    }
    else if mode == "annotated" { ok = ooxml_rich::view_annotated_json(book, res); }
    else if mode == "html" { ok = ooxml::view_html_json(book, res); }
    else if mode == "svg" { ok = ooxml::view_svg_json(book, res); }
    else { return emit_err(as_json, "use.office.view_invalid", str("Unsupported view: ", mode)); }
    if !ok { return emit_err(as_json, "use.office.view_failed", "View rendering failed"); }
    emit_ok(as_json, res[..], str("{\"view\":\"", mode, "\",\"result\":", res[..], "}"));
    return 0;
}

fn cmd_raw(file_path: const u8[:], part: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    if !open_book(file_path, book, raw_len, dig) { return emit_err(as_json, "use.office.package_invalid", "Failed to open document"); }
    var res: u8[>..] = [];
    if !ooxml::raw_part_json(book, part, res) { return emit_err(as_json, "use.office.part_not_found", str("Part not found: ", part)); }
    emit_ok(as_json, res[..], str("{\"operation\":\"raw\",", res[1..]));
    return 0;
}

fn cmd_raw_set(file_path: const u8[:], part: const u8[:], input_xml_path: const u8[:], out_path: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    if !open_book(file_path, book, raw_len, dig) { return emit_err(as_json, "use.office.package_invalid", "Failed to open document"); }
    var xml_bytes: u8[>..] = [];
    if !read_file(input_xml_path, xml_bytes) { return emit_err(as_json, "use.office.file_read_failed", "Failed to read XML input"); }
    if !ooxml_edit::raw_set_part(book, part, xml_bytes[..]) {
        return emit_err(as_json, "use.office.xml_invalid", "Invalid XML or unknown part");
    }
    let dest = if out_path.len > 0 { out_path } else { file_path };
    var out_len: i64 = 0;
    var out_sha: u8[>..] = [];
    if !persist_book(book, dest, out_len, out_sha) { return emit_err(as_json, "use.office.save_failed", "Failed to save document"); }
    var dj: u8[>..] = [];
    json::format_string(dj, dest);
    emit_ok(as_json, "Updated raw XML part.", str("{\"operation\":\"raw-set\",\"changed\":true,\"outputPath\":", dj[..], "}"));
    return 0;
}

fn cmd_add(file_path: const u8[:], parent: const u8[:], item_type: const u8[:], text: const u8[:], argv: const u8[:][:], out_path: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    if !open_book(file_path, book, raw_len, dig) { return emit_err(as_json, "use.office.package_invalid", "Failed to open document"); }
    var new_path: u8[>..] = [];
    var node_json: u8[>..] = [];
    var op_name: const u8[:] = "";
    var ok = false;
    if item_type == "paragraph" {
        op_name = "add-paragraph";
        ok = ooxml_edit::add_paragraph(book, text, new_path, node_json);
    } else if item_type == "slide" {
        op_name = "add-slide";
        ok = ooxml_edit::add_slide(book, new_path, node_json);
    } else if item_type == "table" {
        op_name = "add-table";
        var rows: i64 = 2; var cols: i64 = 2;
        let rs = flag_val(argv, "--rows"); if rs.len > 0 { let n, okr = parse_int(rs); if okr { rows = n; } }
        let cs = flag_val(argv, "--columns"); if cs.len > 0 { let n, okc = parse_int(cs); if okc { cols = n; } }
        ok = ooxml_rich::add_docx_table(book, rows, cols);
        new_path.append("/body/tbl[1]");
        node_json.append("{\"type\":\"table\"}");
    } else if item_type == "hyperlink" {
        op_name = "add-hyperlink";
        let url = flag_val(argv, "--url");
        let disp = if flag_val(argv, "--display").len > 0 { flag_val(argv, "--display") } else { text };
        ok = ooxml_rich::add_docx_hyperlink(book, url, disp);
        new_path.append("/body/hyperlink[1]");
        node_json.append("{\"type\":\"hyperlink\"}");
    } else if item_type == "comment" {
        op_name = "add-comment";
        ok = ooxml_rich::add_docx_comment(book, flag_val(argv, "--author"), flag_val(argv, "--initials"), text);
        new_path.append("/comments/comment[1]");
        node_json.append("{\"type\":\"comment\"}");
    } else if item_type == "picture" {
        op_name = "add-picture";
        var img_bytes: u8[>..] = [];
        let inp = flag_val(argv, "--input");
        if read_file(inp, img_bytes) {
            var wpx: i64 = 128; var hpx: i64 = 128;
            let ws = flag_val(argv, "--width"); if ws.len > 0 { let n, okn = parse_int(ws); if okn { wpx = n; } }
            let hs = flag_val(argv, "--height"); if hs.len > 0 { let n, okn = parse_int(hs); if okn { hpx = n; } }
            ok = ooxml_rich::add_docx_picture(book, img_bytes[..], flag_val(argv, "--alt"), wpx, hpx);
        }
        new_path.append("/body/picture[1]");
        node_json.append("{\"type\":\"picture\"}");
    } else if item_type == "shape" {
        op_name = "add-shape";
        var snum: i64 = 1;
        let lb = find(parent, "["); let rb = find(parent, "]");
        if lb >= 0 && rb > lb + 1 { let n, okn = parse_int(parent[lb + 1..rb]); if okn { snum = n; } }
        var xe: i64 = 914400; var ye: i64 = 914400;
        let xs = flag_val(argv, "--x-emu"); if xs.len > 0 { let n, okn = parse_int(xs); if okn { xe = n; } }
        let ys = flag_val(argv, "--y-emu"); if ys.len > 0 { let n, okn = parse_int(ys); if okn { ye = n; } }
        ok = ooxml_rich::add_pptx_shape(book, snum, text, xe, ye);
        new_path.append(parent); new_path.append("/shape[1]");
        node_json.append("{\"type\":\"shape\"}");
    } else if item_type == "named-range" {
        op_name = "add-named-range";
        ok = xlsx_ops::add_named_range(book, flag_val(argv, "--name"), flag_val(argv, "--ref"));
        new_path.append("/namedRange");
        node_json.append("{\"type\":\"named-range\"}");
    } else if item_type == "auto-filter" {
        op_name = "add-auto-filter";
        ok = xlsx_ops::add_auto_filter(book, parent, flag_val(argv, "--range"));
        new_path.append(parent); new_path.append("/autofilter");
        node_json.append("{\"type\":\"auto-filter\"}");
    } else {
        return emit_err(as_json, "use.office.unsupported_type", str("Unsupported add --type: ", item_type));
    }
    if !ok { return emit_err(as_json, "use.office.add_failed", "Failed to add node"); }
    let dest = if out_path.len > 0 { out_path } else { file_path };
    var out_len: i64 = 0;
    var out_sha: u8[>..] = [];
    if !persist_book(book, dest, out_len, out_sha) { return emit_err(as_json, "use.office.save_failed", "Failed to save document"); }
    let kind = opc::detect_kind(book);
    var pj: u8[>..] = []; json::format_string(pj, parent);
    var npj: u8[>..] = []; json::format_string(npj, new_path[..]);
    var dj: u8[>..] = []; json::format_string(dj, dest);
    let data = str("{\"operation\":\"", op_name, "\",\"changed\":true,\"parent\":", pj[..], ",\"path\":", npj[..],
        ",\"node\":", node_json[..], ",\"kind\":\"", opc::kind_name(kind), "\",\"outputPath\":", dj[..],
        ",\"inPlace\":", out_path.len == 0, ",\"revision\":{\"archiveBytes\":", out_len, ",\"sha256\":\"", out_sha[..], "\"}}");
    emit_ok(as_json, str("Added ", new_path[..]), data);
    return 0;
}

fn cmd_set(file_path: const u8[:], target_path: const u8[:], argv: const u8[:][:], out_path: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    if !open_book(file_path, book, raw_len, dig) { return emit_err(as_json, "use.office.package_invalid", "Failed to open document"); }
    let kind = opc::detect_kind(book);
    let dest = if out_path.len > 0 { out_path } else { file_path };
    let find_str = flag_val(argv, "--find");
    let repl_str = flag_val(argv, "--replace");
    if find_str.len > 0 || has_flag(argv, "--replace") {
        var occ: i64 = 0;
        let occ_s = flag_val(argv, "--occurrence");
        if occ_s.len > 0 {
            let n, ok = parse_int(occ_s);
            if !ok || n < 1 { return emit_err(as_json, "use.office.usage", "Invalid --occurrence"); }
            occ = n;
        }
        var matches: i64 = 0;
        var changed_part: u8[>..] = [];
        if !ooxml_edit::replace_text(book, target_path, find_str, repl_str, occ, matches, changed_part) {
            return emit_err(as_json, "use.office.replace_failed", "Text replacement failed");
        }
        var out_len: i64 = raw_len;
        var out_sha = str(dig[..]);
        if matches > 0 {
            if !persist_book(book, dest, out_len, out_sha) { return emit_err(as_json, "use.office.save_failed", "Failed to save document"); }
        }
        var tpj: u8[>..] = []; json::format_string(tpj, target_path);
        var dj: u8[>..] = []; json::format_string(dj, dest);
        var parts_j: u8[>..] = [];
        if changed_part.len > 0 { json::format_string(parts_j, changed_part[..]); }
        let data = str("{\"operation\":\"replace-text\",\"changed\":", matches > 0, ",\"path\":", tpj[..],
            ",\"matches\":", matches, ",\"result\":{\"path\":", tpj[..], ",\"mode\":\"literal\",\"matchCount\":", matches,
            ",\"changed\":", matches > 0, ",\"changedParts\":[", parts_j[..], "]},\"kind\":\"", opc::kind_name(kind),
            "\",\"outputPath\":", dj[..], ",\"inPlace\":", out_path.len == 0,
            ",\"revision\":{\"archiveBytes\":", out_len, ",\"sha256\":\"", out_sha[..], "\"}}");
        emit_ok(as_json, str("Replaced ", matches, " match(es)."), data);
        return 0;
    }

    let text_val = flag_val(argv, "--text");
    let num_val = flag_val(argv, "--number");
    let form_val = flag_val(argv, "--formula");
    if has_flag(argv, "--formula") {
        // Parse <sheet>/<A1>
        var tp = target_path;
        if starts_with(tp, "/") { tp = tp[1..]; }
        let slash = find(tp, "/");
        if slash <= 0 || slash + 1 >= tp.len {
            return emit_err(as_json, "use.office.path_invalid", str("Invalid cell path for --formula: ", target_path));
        }
        let sh = tp[..slash];
        let a1 = tp[slash + 1..];
        if !xlsx_ops::set_cell_formula(book, sh, a1, form_val) {
            return emit_err(as_json, "use.office.set_failed", str("Failed to set formula on ", target_path));
        }
        var out_len: i64 = 0;
        var out_sha: u8[>..] = [];
        if !persist_book(book, dest, out_len, out_sha) { return emit_err(as_json, "use.office.save_failed", "Failed to save document"); }
        var tpj: u8[>..] = []; json::format_string(tpj, target_path);
        var dj: u8[>..] = []; json::format_string(dj, dest);
        let data = str("{\"operation\":\"set-formula\",\"changed\":true,\"path\":", tpj[..],
            ",\"kind\":\"", opc::kind_name(kind), "\",\"outputPath\":", dj[..], ",\"inPlace\":", out_path.len == 0,
            ",\"revision\":{\"archiveBytes\":", out_len, ",\"sha256\":\"", out_sha[..], "\"}}");
        emit_ok(as_json, str("Updated formula on ", target_path), data);
        return 0;
    }
    var is_num = false;
    var val: const u8[:] = text_val;
    if has_flag(argv, "--number") { is_num = true; val = num_val; }
    else if !has_flag(argv, "--text") { return emit_err(as_json, "use.office.usage", "set requires --text, --number, --formula, or --find/--replace"); }

    var node_json: u8[>..] = [];
    if !ooxml_edit::set_value(book, target_path, val, is_num, node_json) {
        return emit_err(as_json, "use.office.set_failed", str("Failed to set ", target_path));
    }
    var out_len: i64 = 0;
    var out_sha: u8[>..] = [];
    if !persist_book(book, dest, out_len, out_sha) { return emit_err(as_json, "use.office.save_failed", "Failed to save document"); }
    var tpj: u8[>..] = []; json::format_string(tpj, target_path);
    var dj: u8[>..] = []; json::format_string(dj, dest);
    let op = if is_num { "set-number" } else { "set-text" };
    let data = str("{\"operation\":\"", op, "\",\"changed\":true,\"path\":", tpj[..], ",\"node\":", node_json[..],
        ",\"kind\":\"", opc::kind_name(kind), "\",\"outputPath\":", dj[..], ",\"inPlace\":", out_path.len == 0,
        ",\"revision\":{\"archiveBytes\":", out_len, ",\"sha256\":\"", out_sha[..], "\"}}");
    emit_ok(as_json, str("Updated ", target_path), data);
    return 0;
}

fn cmd_dump(file_path: const u8[:], out_path: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var raw_len: i64 = 0; var dig: u8[>..] = [];
    if !open_book(file_path, book, raw_len, dig) { return emit_err(as_json, "use.office.package_invalid", "Failed to open document"); }
    var batch_j: u8[>..] = [];
    if !ooxml_rich::dump_batch_json(book, batch_j) { return emit_err(as_json, "use.office.dump_failed", "Dump failed"); }
    if out_path.len > 0 {
        if !write_file_atomic(out_path, batch_j[..]) { return emit_err(as_json, "use.office.save_failed", "Failed to write dump output"); }
    }
    emit_ok(as_json, batch_j[..], str("{\"operation\":\"dump\",\"batch\":", batch_j[..], "}"));
    return 0;
}

fn cmd_move_copy(file_path: const u8[:], target_path: const u8[:], idx_str: const u8[:], is_copy: bool, out_path: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var raw_len: i64 = 0; var dig: u8[>..] = [];
    if !open_book(file_path, book, raw_len, dig) { return emit_err(as_json, "use.office.package_invalid", "Failed to open document"); }
    var src_1: i64 = 1;
    let lb = find(target_path, "["); let rb = find(target_path, "]");
    if lb >= 0 && rb > lb + 1 { let n, ok = parse_int(target_path[lb + 1..rb]); if ok { src_1 = n; } }
    var dst_0: i64 = 0;
    if idx_str.len > 0 { let n, ok = parse_int(idx_str); if ok { dst_0 = n; } }
    if !ooxml_rich::move_or_copy_docx_paragraph(book, src_1, dst_0, is_copy) {
        return emit_err(as_json, "use.office.arrange_failed", "Move/copy paragraph failed");
    }
    let dest = if out_path.len > 0 { out_path } else { file_path };
    var out_len: i64 = 0; var out_sha: u8[>..] = [];
    if !persist_book(book, dest, out_len, out_sha) { return emit_err(as_json, "use.office.save_failed", "Failed to save document"); }
    var dj: u8[>..] = []; json::format_string(dj, dest);
    let op = if is_copy { "copy" } else { "move" };
    emit_ok(as_json, str("Completed ", op, "."), str("{\"operation\":\"", op, "\",\"changed\":true,\"outputPath\":", dj[..], "}"));
    return 0;
}

fn cmd_sort_xlsx(file_path: const u8[:], sheet_sel: const u8[:], key_spec: const u8[:], has_header: bool, out_path: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var raw_len: i64 = 0; var dig: u8[>..] = [];
    if !open_book(file_path, book, raw_len, dig) { return emit_err(as_json, "use.office.package_invalid", "Failed to open workbook"); }
    var col_part = key_spec;
    var asc = true;
    let colon = find(key_spec, ":");
    if colon > 0 {
        col_part = key_spec[..colon];
        if key_spec[colon + 1..] == "desc" { asc = false; }
    }
    var col0: i64 = 0;
    for ch in col_part {
        var u = ch;
        if u >= 'a' && u <= 'z' { u = u - 32; }
        if u >= 'A' && u <= 'Z' { col0 = col0 * 26 + (u - 'A' + 1); }
    }
    if col0 > 0 { col0--; }
    if !xlsx_ops::sort_sheet_rows(book, sheet_sel, col0, asc, has_header) {
        return emit_err(as_json, "use.office.sort_failed", "Spreadsheet sort failed");
    }
    let dest = if out_path.len > 0 { out_path } else { file_path };
    var out_len: i64 = 0; var out_sha: u8[>..] = [];
    if !persist_book(book, dest, out_len, out_sha) { return emit_err(as_json, "use.office.save_failed", "Failed to save workbook"); }
    var dj: u8[>..] = []; json::format_string(dj, dest);
    emit_ok(as_json, "Sorted worksheet rows.", str("{\"operation\":\"sort\",\"changed\":true,\"outputPath\":", dj[..], "}"));
    return 0;
}

fn cmd_move_sheet(file_path: const u8[:], sheet_sel: const u8[:], pos1: i64, out_path: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var raw_len: i64 = 0; var dig: u8[>..] = [];
    if !open_book(file_path, book, raw_len, dig) { return emit_err(as_json, "use.office.package_invalid", "Failed to open workbook"); }
    if !xlsx_ops::move_sheet(book, sheet_sel, pos1) { return emit_err(as_json, "use.office.sheet_op_failed", "move-sheet failed"); }
    let dest = if out_path.len > 0 { out_path } else { file_path };
    var out_len: i64 = 0; var out_sha: u8[>..] = [];
    if !persist_book(book, dest, out_len, out_sha) { return emit_err(as_json, "use.office.save_failed", "Failed to save workbook"); }
    var dj: u8[>..] = []; json::format_string(dj, dest);
    emit_ok(as_json, "Moved worksheet.", str("{\"operation\":\"move-sheet\",\"position\":", pos1, ",\"outputPath\":", dj[..], "}"));
    return 0;
}

fn cmd_add_part(file_path: const u8[:], part_type: const u8[:], text: const u8[:], out_path: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var raw_len: i64 = 0; var dig: u8[>..] = [];
    if !open_book(file_path, book, raw_len, dig) { return emit_err(as_json, "use.office.package_invalid", "Failed to open document"); }
    if !ooxml_rich::add_docx_part(book, part_type, text) { return emit_err(as_json, "use.office.part_failed", "add-part failed"); }
    let dest = if out_path.len > 0 { out_path } else { file_path };
    var out_len: i64 = 0; var out_sha: u8[>..] = [];
    if !persist_book(book, dest, out_len, out_sha) { return emit_err(as_json, "use.office.save_failed", "Failed to save document"); }
    var dj: u8[>..] = []; json::format_string(dj, dest);
    emit_ok(as_json, str("Added part: ", part_type), str("{\"operation\":\"add-part\",\"type\":\"", part_type, "\",\"outputPath\":", dj[..], "}"));
    return 0;
}

fn cmd_watch(file_path: const u8[:], as_json: bool) -> i64 {
    var raw: u8[>..] = [];
    if !read_file(file_path, raw) { return emit_err(as_json, "use.office.file_not_found", str("Cannot watch file: ", file_path)); }
    let sha = sha256_hex(raw[..]);
    var pj: u8[>..] = []; json::format_string(pj, file_path);
    emit_ok(as_json, str("Snapshot ", file_path, " sha256=", sha[..]),
        str("{\"operation\":\"watch\",\"path\":", pj[..], ",\"bytes\":", raw.len, ",\"sha256\":\"", sha[..], "\"}"));
    return 0;
}

fn cmd_recalculate(file_path: const u8[:], out_path: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    if !open_book(file_path, book, raw_len, dig) { return emit_err(as_json, "use.office.package_invalid", "Failed to open workbook"); }
    let eval_n, ok = xlsx_ops::recalculate_book(book);
    if !ok { return emit_err(as_json, "use.office.recalculate_failed", "Recalculate failed"); }
    let dest = if out_path.len > 0 { out_path } else { file_path };
    var out_len: i64 = 0;
    var out_sha: u8[>..] = [];
    if !persist_book(book, dest, out_len, out_sha) { return emit_err(as_json, "use.office.save_failed", "Failed to save workbook"); }
    var dj: u8[>..] = []; json::format_string(dj, dest);
    let data = str("{\"operation\":\"recalculate\",\"evaluated\":", eval_n, ",\"outputPath\":", dj[..], "}");
    emit_ok(as_json, str("Recalculated ", eval_n, " formula cell(s)."), data);
    return 0;
}

fn cmd_import_csv(file_path: const u8[:], sheet: const u8[:], src_file: const u8[:], is_tsv: bool, out_path: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    if !open_book(file_path, book, raw_len, dig) { return emit_err(as_json, "use.office.package_invalid", "Failed to open workbook"); }
    var csv_bytes: u8[>..] = [];
    if !read_file(src_file, csv_bytes) { return emit_err(as_json, "use.office.file_read_failed", str("Cannot read source: ", src_file)); }
    let rows, ok = xlsx_ops::import_delimited(book, sheet, csv_bytes[..], is_tsv, 0, 0);
    if !ok { return emit_err(as_json, "use.office.import_failed", "CSV/TSV import failed"); }
    let dest = if out_path.len > 0 { out_path } else { file_path };
    var out_len: i64 = 0;
    var out_sha: u8[>..] = [];
    if !persist_book(book, dest, out_len, out_sha) { return emit_err(as_json, "use.office.save_failed", "Failed to save workbook"); }
    var dj: u8[>..] = []; json::format_string(dj, dest);
    let data = str("{\"operation\":\"import\",\"rows\":", rows, ",\"outputPath\":", dj[..], "}");
    emit_ok(as_json, str("Imported ", rows, " row(s)."), data);
    return 0;
}

fn cmd_shift_rc(file_path: const u8[:], sheet: const u8[:], start: i64, count: i64, is_col: bool, is_delete: bool, out_path: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    if !open_book(file_path, book, raw_len, dig) { return emit_err(as_json, "use.office.package_invalid", "Failed to open workbook"); }
    let delta = if is_delete { -count } else { count };
    let ok = if is_col { xlsx_ops::shift_columns(book, sheet, start - 1, delta) } else { xlsx_ops::shift_rows(book, sheet, start, delta) };
    if !ok { return emit_err(as_json, "use.office.shift_failed", "Row/column shift failed"); }
    let dest = if out_path.len > 0 { out_path } else { file_path };
    var out_len: i64 = 0;
    var out_sha: u8[>..] = [];
    if !persist_book(book, dest, out_len, out_sha) { return emit_err(as_json, "use.office.save_failed", "Failed to save workbook"); }
    var dj: u8[>..] = []; json::format_string(dj, dest);
    let data = str("{\"operation\":\"shift\",\"changed\":true,\"outputPath\":", dj[..], "}");
    emit_ok(as_json, "Updated worksheet rows/columns.", data);
    return 0;
}

fn cmd_sheet_op(file_path: const u8[:], sheet: const u8[:], new_name: const u8[:], is_copy: bool, out_path: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    if !open_book(file_path, book, raw_len, dig) { return emit_err(as_json, "use.office.package_invalid", "Failed to open workbook"); }
    let ok = if is_copy { xlsx_ops::copy_sheet(book, sheet, new_name) } else { xlsx_ops::rename_sheet(book, sheet, new_name) };
    if !ok { return emit_err(as_json, "use.office.sheet_op_failed", "Worksheet rename/copy failed"); }
    let dest = if out_path.len > 0 { out_path } else { file_path };
    var out_len: i64 = 0;
    var out_sha: u8[>..] = [];
    if !persist_book(book, dest, out_len, out_sha) { return emit_err(as_json, "use.office.save_failed", "Failed to save workbook"); }
    var dj: u8[>..] = []; json::format_string(dj, dest);
    var nj: u8[>..] = []; json::format_string(nj, new_name);
    let op = if is_copy { "copy-sheet" } else { "rename-sheet" };
    let data = str("{\"operation\":\"", op, "\",\"name\":", nj[..], ",\"outputPath\":", dj[..], "}");
    emit_ok(as_json, str("Completed ", op, " -> ", new_name), data);
    return 0;
}

fn cmd_export_pdf(file_path: const u8[:], out_path: const u8[:], as_json: bool) -> i64 {
    if out_path.len == 0 { return emit_err(as_json, "use.office.usage", "export-pdf requires -o <output.pdf>"); }
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    if !open_book(file_path, book, raw_len, dig) {
        return emit_err(as_json, "use.office.package_invalid", str("Invalid OOXML package: ", file_path));
    }
    var txt_json: u8[>..] = [];
    if !ooxml::view_text_json(book, txt_json) {
        return emit_err(as_json, "use.office.export_failed", "Failed to extract text for PDF export");
    }
    var txt: u8[>..] = [];
    var jnodes: json::Node[>..] = [];
    var jbuf: u8[>..] = [];
    let jv, jerr = json::parse(txt_json[..], jnodes, jbuf);
    if jerr.len == 0 {
        let s, sok = json::as_string(json::member(jv, "text"));
        if sok { txt.append(s); }
    }
    var wdoc = writer::WriterDocument { .. };
    writer::doc_init(wdoc, file_path, "KOffice");
    var pos = 0;
    while pos <= txt.len {
        var e = pos;
        while e < txt.len && txt[e] != '\n' { e++; }
        let line = trim(txt[pos..e]);
        if line.len > 0 { writer::add_paragraph(wdoc, line, 24); }
        if e >= txt.len { break; }
        pos = e + 1;
    }
    if wdoc.blocks.len == 0 { writer::add_paragraph(wdoc, "(empty document)", 24); }
    var pdf_bytes: u8[>..] = [];
    if !writer::export_searchable_pdf(wdoc, pdf_bytes) || !write_file_atomic(out_path, pdf_bytes[..]) {
        return emit_err(as_json, "use.office.export_failed", str("Failed to export PDF: ", out_path));
    }
    let pdf_sha = sha256_hex(pdf_bytes[..]);
    var p_json: u8[>..] = [];
    json::format_string(p_json, out_path);
    let data = str("{\"operation\":\"export-pdf\",\"outputPath\":", p_json[..], ",\"bytes\":", pdf_bytes.len, ",\"contentSha256\":\"", pdf_sha[..], "\"}");
    emit_ok(as_json, str("Exported searchable PDF '", out_path, "'."), data);
    return 0;
}

fn cmd_remove(file_path: const u8[:], target_path: const u8[:], out_path: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    if !open_book(file_path, book, raw_len, dig) { return emit_err(as_json, "use.office.package_invalid", "Failed to open document"); }
    if !ooxml_edit::remove_node(book, target_path) { return emit_err(as_json, "use.office.remove_failed", str("Failed to remove ", target_path)); }
    let dest = if out_path.len > 0 { out_path } else { file_path };
    var out_len: i64 = 0;
    var out_sha: u8[>..] = [];
    if !persist_book(book, dest, out_len, out_sha) { return emit_err(as_json, "use.office.save_failed", "Failed to save document"); }
    var tpj: u8[>..] = []; json::format_string(tpj, target_path);
    var dj: u8[>..] = []; json::format_string(dj, dest);
    let data = str("{\"operation\":\"remove\",\"changed\":true,\"path\":", tpj[..], ",\"kind\":\"", opc::kind_name(opc::detect_kind(book)),
        "\",\"outputPath\":", dj[..], ",\"inPlace\":", out_path.len == 0,
        ",\"revision\":{\"archiveBytes\":", out_len, ",\"sha256\":\"", out_sha[..], "\"}}");
    emit_ok(as_json, str("Removed ", target_path), data);
    return 0;
}

fn cmd_swap(file_path: const u8[:], p1: const u8[:], p2: const u8[:], out_path: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    if !open_book(file_path, book, raw_len, dig) { return emit_err(as_json, "use.office.package_invalid", "Failed to open document"); }
    if !ooxml_edit::swap_nodes(book, p1, p2) { return emit_err(as_json, "use.office.swap_failed", "Failed to swap nodes"); }
    let dest = if out_path.len > 0 { out_path } else { file_path };
    var out_len: i64 = 0;
    var out_sha: u8[>..] = [];
    if !persist_book(book, dest, out_len, out_sha) { return emit_err(as_json, "use.office.save_failed", "Failed to save document"); }
    var j1: u8[>..] = []; json::format_string(j1, p1);
    var j2: u8[>..] = []; json::format_string(j2, p2);
    var dj: u8[>..] = []; json::format_string(dj, dest);
    let data = str("{\"operation\":\"swap\",\"changed\":true,\"path\":", j1[..], ",\"with\":", j2[..],
        ",\"result\":{\"first\":", j2[..], ",\"second\":", j1[..], "},\"kind\":\"", opc::kind_name(opc::detect_kind(book)),
        "\",\"outputPath\":", dj[..], ",\"inPlace\":", out_path.len == 0,
        ",\"revision\":{\"archiveBytes\":", out_len, ",\"sha256\":\"", out_sha[..], "\"}}");
    emit_ok(as_json, str("Swapped ", p1, " and ", p2), data);
    return 0;
}

fn cmd_merge(tmpl_path: const u8[:], dest_path: const u8[:], data_arg: const u8[:], force: bool, as_json: bool) -> i64 {
    if tmpl_path == dest_path { return emit_err(as_json, "use.office.same_file", "Template and output path must differ"); }
    if !force && file_exists(dest_path) { return emit_err(as_json, "use.office.output_exists", "Output already exists; pass --force"); }
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    if !open_book(tmpl_path, book, raw_len, dig) { return emit_err(as_json, "use.office.package_invalid", "Failed to open template"); }
    var payload: u8[>..] = [];
    if starts_with(data_arg, "@") {
        if !read_file(data_arg[1..], payload) { return emit_err(as_json, "use.office.file_read_failed", "Failed to read data file"); }
    } else {
        payload.append(data_arg);
    }
    var replaced: i64 = 0;
    if !ooxml_edit::merge_template_json(book, payload[..], replaced) {
        return emit_err(as_json, "use.office.merge_failed", "Template merge failed");
    }
    var out_len: i64 = 0;
    var out_sha: u8[>..] = [];
    if !persist_book(book, dest_path, out_len, out_sha) { return emit_err(as_json, "use.office.save_failed", "Failed to write merged document"); }
    var tj: u8[>..] = []; json::format_string(tj, tmpl_path);
    var dj: u8[>..] = []; json::format_string(dj, dest_path);
    let data = str("{\"operation\":\"merge\",\"changed\":", replaced > 0, ",\"atomic\":true,\"templatePath\":", tj[..],
        ",\"outputPath\":", dj[..], ",\"force\":", force, ",\"kind\":\"", opc::kind_name(opc::detect_kind(book)),
        "\",\"result\":{\"replacements\":", replaced, "},\"revision\":{\"archiveBytes\":", out_len, ",\"sha256\":\"", out_sha[..], "\"}}");
    emit_ok(as_json, str("Merged template with ", replaced, " replacement(s)."), data);
    return 0;
}

fn cmd_batch(file_path: const u8[:], input_json_path: const u8[:], out_path: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    if !open_book(file_path, book, raw_len, dig) { return emit_err(as_json, "use.office.package_invalid", "Failed to open document"); }
    var batch_bytes: u8[>..] = [];
    if !read_file(input_json_path, batch_bytes) { return emit_err(as_json, "use.office.file_read_failed", "Failed to read batch JSON"); }
    var applied: i64 = 0;
    if !ooxml_edit::apply_batch_json(book, batch_bytes[..], applied) {
        return emit_err(as_json, "use.office.batch_failed", "Atomic batch failed; no changes committed");
    }
    let dest = if out_path.len > 0 { out_path } else { file_path };
    var out_len: i64 = 0;
    var out_sha: u8[>..] = [];
    if !persist_book(book, dest, out_len, out_sha) { return emit_err(as_json, "use.office.save_failed", "Failed to save document"); }
    var dj: u8[>..] = []; json::format_string(dj, dest);
    let data = str("{\"operation\":\"batch\",\"atomic\":true,\"applied\":", applied, ",\"outputPath\":", dj[..],
        ",\"revision\":{\"archiveBytes\":", out_len, ",\"sha256\":\"", out_sha[..], "\"}}");
    emit_ok(as_json, str("Applied atomic batch (", applied, " op(s))."), data);
    return 0;
}

// ============================================================================
// Stateful MCP stdio server — 13 M1 document session tools
// ============================================================================

struct SessionSlot {
    active: bool = false,
    id: u8[..128] = "",
    path: u8[..1024] = "",
    read_only: bool = false,
    dirty: bool = false,
    kind: i64 = 0,
    bytes_off: i64 = 0,
    bytes_len: i64 = 0,
}

fn json_opt_i64(node: json::Node?, fallback: i64) -> i64 {
    guard node else { return fallback; }
    match node.val {
        Int v => { return v.v; },
        _ => { return fallback; },
    }
}

fn mcp_reply_tool(id_str: const u8[:], is_error: bool, payload: const u8[:]) {
    var esc: u8[>..] = [];
    json::format_string(esc, payload);
    print("{\"jsonrpc\":\"2.0\",\"id\":", id_str,
        ",\"result\":{\"content\":[{\"type\":\"text\",\"text\":", esc[..], "}],\"isError\":", is_error, "}}");
}

fn find_session(slots: const SessionSlot[:], sid: const u8[:]) -> i64 {
    for i in slots.len {
        if slots[i].active && slots[i].id[..] == sid { return i; }
    }
    return -1;
}

fn session_json(slot: const SessionSlot&) -> u8[>..] {
    var ij: u8[>..] = []; json::format_string(ij, slot.id[..]);
    var pj: u8[>..] = []; json::format_string(pj, slot.path[..]);
    return str("{\"session\":", ij[..], ",\"path\":", pj[..], ",\"kind\":\"", opc::kind_name(slot.kind),
        "\",\"readOnly\":", slot.read_only, ",\"dirty\":", slot.dirty, "}");
}

fn cmd_skills(pos: const u8[:][:], base: i64, argv: const u8[:][:], as_json: bool) -> i64 {
    let sub = if pos.len >= base + 2 { pos[base + 1] } else { "list" };
    if sub == "list" {
        emit_ok(as_json, "koffice-native\nkoffice-collab\nkoffice-formulas\nkoffice-pdf",
            "{\"skills\":[{\"name\":\"koffice-native\",\"title\":\"KOffice Native OOXML\"},{\"name\":\"koffice-collab\",\"title\":\"KOffice Yjs v1 Collaboration\"},{\"name\":\"koffice-formulas\",\"title\":\"KOffice Spreadsheet Formulas\"},{\"name\":\"koffice-pdf\",\"title\":\"KOffice PDF & Evidence Overlay\"}]}");
        return 0;
    }
    if sub == "get" || sub == "manifest" || sub == "path" {
        let sname = if pos.len >= base + 3 { pos[base + 2] } else { "koffice-native" };
        var nj: u8[>..] = []; json::format_string(nj, sname);
        emit_ok(as_json, str("skill: ", sname), str("{\"name\":", nj[..], ",\"action\":\"", sub, "\",\"version\":\"", VERSION, "\"}"));
        return 0;
    }
    return emit_err(as_json, "use.office.usage", str("Unknown skills subcommand: ", sub));
}

fn cmd_collab(pos: const u8[:][:], base: i64, argv: const u8[:][:], out_path: const u8[:], as_json: bool) -> i64 {
    if pos.len < base + 2 {
        return emit_err(as_json, "use.office.usage", "collab requires subcommand: create|join|inspect|read|find|diff|sync-step1|encode-update|handle-message|session|apply|mutate|watch|checkpoint|leave");
    }
    let sub = pos[base + 1];

    if sub == "encode-update" {
        let in_p = flag_val(argv, "--input");
        if in_p.len == 0 { return emit_err(as_json, "use.office.usage", "encode-update requires --input <update.bin>"); }
        var upd_raw: u8[>..] = [];
        if !read_file(in_p, upd_raw) { return emit_err(as_json, "use.office.file_read_failed", "Cannot read update input"); }
        var msg: u8[>..] = [];
        yjs::encode_sync_update(upd_raw[..], msg);
        if out_path.len > 0 {
            if !write_file_atomic(out_path, msg[..]) { return emit_err(as_json, "use.office.save_failed", "Failed to write message"); }
        }
        var mb64: u8[>..] = []; yjs::b64_encode(msg[..], mb64);
        let msha = sha256_hex(msg[..]);
        var mj: u8[>..] = []; json::format_string(mj, mb64[..]);
        emit_ok(as_json, "Encoded Yjs v1 sync update message.",
            str("{\"action\":\"encode-update\",\"messageBase64\":", mj[..], ",\"messageBytes\":", msg.len, ",\"messageSha256\":\"", msha[..], "\"}"));
        return 0;
    }

    if pos.len < base + 3 {
        return emit_err(as_json, "use.office.usage", str("collab ", sub, " requires <store>"));
    }
    let store_path = pos[base + 2];

    if sub == "create" || sub == "join" {
        let art = flag_val(argv, "--artifact-id");
        let knd = flag_val(argv, "--kind");
        let act = flag_val(argv, "--actor-id");
        let op = flag_val(argv, "--operation-id");
        let md = if flag_val(argv, "--mode").len > 0 { flag_val(argv, "--mode") } else { "edit" };
        var cid: i64 = 1;
        let cs = flag_val(argv, "--client-id");
        if cs.len > 0 { let n, ok = parse_int(cs); if ok && n > 0 { cid = n; } }
        var init_b64: u8[>..] = [];
        let inp = flag_val(argv, "--input");
        if inp.len > 0 {
            var raw_in: u8[>..] = [];
            if !read_file(inp, raw_in) { return emit_err(as_json, "use.office.file_read_failed", "Cannot read initial update"); }
            yjs::b64_encode(raw_in[..], init_b64);
        }
        var rep = collab::ReplicaStore { .. };
        if !collab::create_replica(rep, art, knd, act, op, md, cid, init_b64[..]) || !collab::save_store(rep, store_path) {
            return emit_err(as_json, "office.collaboration.create_failed", "Failed to create collaboration replica");
        }
        var insp: u8[>..] = [];
        collab::inspect_json(rep, store_path, insp);
        let action = if sub == "join" { "joined" } else { "created" };
        emit_ok(as_json, str("Collaboration replica ", action, "."), str("{\"action\":\"", action, "\",\"replica\":", insp[..], "}"));
        return 0;
    }

    var rep = collab::ReplicaStore { .. };
    if !collab::load_store(store_path, rep) {
        return emit_err(as_json, "office.collaboration.store_not_found", str("Cannot load replica store: ", store_path));
    }

    if sub == "inspect" {
        var insp: u8[>..] = [];
        collab::inspect_json(rep, store_path, insp);
        emit_ok(as_json, insp[..], str("{\"action\":\"inspect\",\"replica\":", insp[..], "}"));
        return 0;
    }
    if sub == "read" || sub == "session" {
        var cj: u8[>..] = []; json::format_string(cj, rep.content[..]);
        var svj: u8[>..] = []; json::format_string(svj, rep.sv_b64[..]);
        emit_ok(as_json, rep.content[..],
            str("{\"action\":\"", sub, "\",\"kind\":\"", rep.kind[..], "\",\"sequence\":", rep.sequence,
                ",\"stateVectorBase64\":", svj[..], ",\"content\":", cj[..],
                ",\"frameCaret\":{\"frameSeq\":", rep.caret.frame_seq, ",\"anchorUtf16\":", rep.caret.anchor_utf16, ",\"headUtf16\":", rep.caret.head_utf16, "}}"));
        return 0;
    }
    if sub == "find" {
        let needle = flag_val(argv, "--find");
        if needle.len == 0 { return emit_err(as_json, "use.office.usage", "collab find requires --find <text>"); }
        var matches: u8[>..] = [];
        var cnt = 0;
        var p = 0;
        while p + needle.len <= rep.content.len && cnt < 200 {
            let rel = find(rep.content[p..], needle);
            if rel < 0 { break; }
            let byte_off = p + rel;
            let u16_off = grapheme::utf16_len(rep.content[..byte_off]);
            if cnt > 0 { matches.push(','); }
            cnt++;
            matches.append("{\"occurrence\":"); format(matches, cnt);
            matches.append(",\"indexUtf16\":"); format(matches, u16_off); matches.push('}');
            p = byte_off + needle.len;
        }
        emit_ok(as_json, str("Found ", cnt, " match(es)."),
            str("{\"action\":\"find\",\"matchCount\":", cnt, ",\"matches\":[", matches[..], "]}"));
        return 0;
    }
    if sub == "diff" {
        if out_path.len > 0 {
            var upd_raw: u8[>..] = [];
            yjs::b64_decode(rep.last_update_b64[..], upd_raw);
            if !write_file_atomic(out_path, upd_raw[..]) { return emit_err(as_json, "use.office.save_failed", "Failed to write diff output"); }
        }
        var dj: u8[>..] = [];
        collab::diff_json(rep, dj);
        emit_ok(as_json, dj[..], dj[..]);
        return 0;
    }
    if sub == "sync-step1" {
        var sv = yjs::StateVector { .. };
        var sv_raw: u8[>..] = [];
        if yjs::b64_decode(rep.sv_b64[..], sv_raw) { yjs::sv_decode(sv_raw[..], sv); }
        if out_path.len > 0 {
            var msg: u8[>..] = [];
            yjs::encode_sync_step1(sv, msg);
            if !write_file_atomic(out_path, msg[..]) { return emit_err(as_json, "use.office.save_failed", "Failed to write sync-step1 output"); }
        }
        var sj: u8[>..] = [];
        collab::sync_step1_json(rep, sj);
        emit_ok(as_json, sj[..], sj[..]);
        return 0;
    }
    if sub == "handle-message" {
        let inp = flag_val(argv, "--input");
        if inp.len == 0 { return emit_err(as_json, "use.office.usage", "handle-message requires --input <message.bin>"); }
        var msg_raw: u8[>..] = [];
        if !read_file(inp, msg_raw) { return emit_err(as_json, "use.office.file_read_failed", "Cannot read message input"); }
        let mtype, stype, poff, plen, okm = yjs::decode_sync_message(msg_raw[..]);
        if !okm { return emit_err(as_json, "office.collaboration.invalid_sync_message", "Invalid Yjs sync message"); }
        var resp: u8[>..] = [];
        if mtype == yjs::MSG_SYNC && stype == yjs::SYNC_STEP1 {
            // Peer sent SyncStep1(stateVector) -> respond with SyncStep2(updateV1)
            var upd_raw: u8[>..] = [];
            yjs::b64_decode(rep.last_update_b64[..], upd_raw);
            yjs::encode_sync_step2(upd_raw[..], resp);
        } else if mtype == yjs::MSG_SYNC && (stype == yjs::SYNC_STEP2 || stype == yjs::SYNC_UPDATE) {
            var ub64: u8[>..] = [];
            yjs::b64_encode(msg_raw[poff..poff + plen], ub64);
            let act = if flag_val(argv, "--actor-id").len > 0 { flag_val(argv, "--actor-id") } else { "peer" };
            let op_arg = flag_val(argv, "--operation-id");
            let op: u8[>..] = if op_arg.len > 0 { str(op_arg) } else { str("sync-", rep.sequence + 1) };
            let oka, _, errc = collab::apply_binary_update(rep, ub64[..], act, op[..], "edit", "");
            if !oka { return emit_err(as_json, errc, "Failed to apply sync payload"); }
            collab::save_store(rep, store_path);
        }
        if out_path.len > 0 && resp.len > 0 {
            if !write_file_atomic(out_path, resp[..]) { return emit_err(as_json, "use.office.save_failed", "Failed to write response"); }
        }
        var rb64: u8[>..] = []; yjs::b64_encode(resp[..], rb64);
        var rj: u8[>..] = []; json::format_string(rj, rb64[..]);
        emit_ok(as_json, "Handled Yjs v1 sync message.",
            str("{\"action\":\"handle-message\",\"messageType\":", mtype, ",\"subType\":", stype, ",\"responseBase64\":", rj[..], ",\"responseBytes\":", resp.len, "}"));
        return 0;
    }
    if sub == "apply" {
        let inp = flag_val(argv, "--input");
        var raw_in: u8[>..] = [];
        if !read_file(inp, raw_in) { return emit_err(as_json, "use.office.file_read_failed", "Cannot read update input"); }
        var ub64: u8[>..] = []; yjs::b64_encode(raw_in[..], ub64);
        let act = flag_val(argv, "--actor-id");
        let op = flag_val(argv, "--operation-id");
        let md = if flag_val(argv, "--mode").len > 0 { flag_val(argv, "--mode") } else { "edit" };
        let if_sv = flag_val(argv, "--if-state-vector");
        let oka, replay, errc = collab::apply_binary_update(rep, ub64[..], act, op, md, if_sv);
        if !oka { return emit_err(as_json, errc, "Failed to apply update"); }
        if !replay { collab::save_store(rep, store_path); }
        var svj: u8[>..] = []; json::format_string(svj, rep.sv_b64[..]);
        emit_ok(as_json, "Applied Yjs v1 update.",
            str("{\"action\":\"applied\",\"replayed\":", replay, ",\"sequence\":", rep.sequence, ",\"stateVectorBase64\":", svj[..], "}"));
        return 0;
    }
    if sub == "mutate" {
        var mut_raw: u8[>..] = [];
        let m_inline = flag_val(argv, "--mutation");
        if m_inline.len > 0 { mut_raw.append(m_inline); }
        else {
            let m_file = flag_val(argv, "--mutation-input");
            if !read_file(m_file, mut_raw) { return emit_err(as_json, "use.office.file_read_failed", "Cannot read mutation input"); }
        }
        let act = flag_val(argv, "--actor-id");
        let op = flag_val(argv, "--operation-id");
        let md = if flag_val(argv, "--mode").len > 0 { flag_val(argv, "--mode") } else { "edit" };
        let if_sv = flag_val(argv, "--if-state-vector");
        let okm, replay, errc = collab::apply_typed_mutation(rep, mut_raw[..], act, op, md, if_sv);
        if !okm { return emit_err(as_json, errc, "Typed collaboration mutation failed"); }
        if !replay { collab::save_store(rep, store_path); }
        var svj: u8[>..] = []; json::format_string(svj, rep.sv_b64[..]);
        emit_ok(as_json, "Applied typed collaboration mutation.",
            str("{\"action\":\"mutated\",\"replayed\":", replay, ",\"sequence\":", rep.sequence, ",\"stateVectorBase64\":", svj[..],
                ",\"frameCaret\":{\"frameSeq\":", rep.caret.frame_seq, ",\"anchorUtf16\":", rep.caret.anchor_utf16, ",\"headUtf16\":", rep.caret.head_utf16, "}}"));
        return 0;
    }
    if sub == "watch" {
        var after_seq: i64 = 0;
        let as_str = flag_val(argv, "--after-sequence");
        if as_str.len > 0 { let n, ok = parse_int(as_str); if ok { after_seq = n; } }
        var evs: u8[>..] = [];
        var cnt = 0;
        for ev in rep.events {
            if ev.sequence <= after_seq { continue; }
            if cnt > 0 { evs.push(','); }
            var ac: u8[>..] = []; json::format_string(ac, ev.actor_id[..]);
            var oi: u8[>..] = []; json::format_string(oi, ev.op_id[..]);
            var ek: u8[>..] = []; json::format_string(ek, ev.kind[..]);
            evs.append("{\"sequence\":"); format(evs, ev.sequence);
            evs.append(",\"actorId\":"); evs.append(ac[..]);
            evs.append(",\"operationId\":"); evs.append(oi[..]);
            evs.append(",\"kind\":"); evs.append(ek[..]); evs.push('}');
            cnt++;
        }
        emit_ok(as_json, str("Events: ", cnt), str("{\"action\":\"watch\",\"events\":[", evs[..], "]}"));
        return 0;
    }
    if sub == "checkpoint" || sub == "leave" {
        let act = flag_val(argv, "--actor-id");
        let op = flag_val(argv, "--operation-id");
        let if_sv = flag_val(argv, "--if-state-vector");
        if if_sv.len > 0 && if_sv != rep.sv_b64[..] {
            return emit_err(as_json, "office.collaboration.state_vector_drift", "State vector drifted");
        }
        let replay = collab::find_receipt(rep, op) >= 0;
        if !replay {
            if sub == "leave" { rep.live = false; }
            collab::record_receipt_and_event(rep, act, op, sub, if sub == "leave" { "left" } else { "checkpoint" });
            collab::save_store(rep, store_path);
        }
        var svj: u8[>..] = []; json::format_string(svj, rep.sv_b64[..]);
        emit_ok(as_json, str("Collaboration ", sub, " completed."),
            str("{\"action\":\"", sub, "\",\"replayed\":", replay, ",\"live\":", rep.live, ",\"sequence\":", rep.sequence, ",\"stateVectorBase64\":", svj[..], "}"));
        return 0;
    }
    if sub == "serve" {
        let host_f = flag_val(argv, "--host");
        let host = if host_f.len > 0 { host_f } else { "127.0.0.1" };
        let port_f = flag_val(argv, "--port");
        let p_raw, okp = parse_int(port_f);
        let port: i32 = if okp && p_raw >= 0 && p_raw <= 65535 { p_raw as! i32 } else { 0 };
        let auth_tok = flag_val(argv, "--auth-token");
        let ms_f = flag_val(argv, "--max-sessions");
        let ms_raw, okm = parse_int(ms_f);
        let max_sessions: i64 = if okm && ms_raw >= 1 { ms_raw } else { 1 };
        let port_file = flag_val(argv, "--port-file");
        let oks, synced, bound_port = collab::ws_serve_replica(store_path, host, port, auth_tok, max_sessions, port_file);
        if !oks {
            return emit_err(as_json, "office.collaboration.ws_serve_failed", "WebSocket sync server failed or timed out");
        }
        emit_ok(as_json, str("Served ", synced, " WebSocket sync session(s) on port ", bound_port),
            str("{\"action\":\"serve\",\"sessionsSynced\":", synced, ",\"port\":", bound_port, "}"));
        return 0;
    }
    if sub == "sync-ws" {
        let url = flag_val(argv, "--url");
        if url.len == 0 {
            return emit_err(as_json, "use.office.usage", "collab sync-ws requires --url ws://host:port/path");
        }
        let auth_tok = flag_val(argv, "--auth-token");
        let oks, merged_bytes, errc = collab::ws_sync_replica(store_path, url, auth_tok);
        if !oks {
            return emit_err(as_json, errc, "WebSocket collaboration sync failed");
        }
        emit_ok(as_json, str("Synced via WebSocket (", merged_bytes, " bytes merged)."),
            str("{\"action\":\"sync-ws\",\"mergedBytes\":", merged_bytes, "}"));
        return 0;
    }
    return emit_err(as_json, "use.office.usage", str("Unknown collab subcommand: ", sub));
}

fn mcp_tools_list_json() -> const u8[:] {
    return """[{"name":"office_validate","description":"Validate one local OOXML/Markdown/PDF document","inputSchema":{"type":"object","properties":{"file":{"type":"string"}},"required":["file"]}},{"name":"office_create","description":"Create a blank OOXML document and open a mutable session","inputSchema":{"type":"object","properties":{"session":{"type":"string"},"file":{"type":"string"}},"required":["session","file"]}},{"name":"office_open","description":"Open a local OOXML document in a bounded in-memory session","inputSchema":{"type":"object","properties":{"session":{"type":"string"},"file":{"type":"string"},"readOnly":{"type":"boolean"}},"required":["session","file"]}},{"name":"office_list","description":"List open native Office sessions","inputSchema":{"type":"object","properties":{}}},{"name":"office_get","description":"Read one semantic path from an open session","inputSchema":{"type":"object","properties":{"session":{"type":"string"},"path":{"type":"string"},"depth":{"type":"integer"}},"required":["session"]}},{"name":"office_query","description":"Run a semantic selector query on an open session","inputSchema":{"type":"object","properties":{"session":{"type":"string"},"selector":{"type":"string"},"limit":{"type":"integer"}},"required":["session","selector"]}},{"name":"office_find","description":"Find 1-based text matches in an open session","inputSchema":{"type":"object","properties":{"session":{"type":"string"},"path":{"type":"string"},"find":{"type":"string"},"mode":{"type":"string"},"limit":{"type":"integer"}},"required":["session","find"]}},{"name":"office_view","description":"Render text/outline/stats/issues/html/svg view of an open session","inputSchema":{"type":"object","properties":{"session":{"type":"string"},"view":{"type":"string"},"issueType":{"type":"string"},"limit":{"type":"integer"},"output":{"type":"string"},"timeoutMs":{"type":"integer"}},"required":["session","view"]}},{"name":"office_raw_xml","description":"Inspect one existing OOXML XML part","inputSchema":{"type":"object","properties":{"session":{"type":"string"},"part":{"type":"string"}},"required":["session","part"]}},{"name":"office_apply_batch","description":"Apply bounded typed mutations atomically in memory","inputSchema":{"type":"object","properties":{"session":{"type":"string"},"mutations":{"type":"array"}},"required":["session","mutations"]}},{"name":"office_merge_template","description":"Merge JSON data into a cloned session document and save","inputSchema":{"type":"object","properties":{"session":{"type":"string"},"output":{"type":"string"},"data":{"type":"object"},"overwrite":{"type":"boolean"}},"required":["session","output","data"]}},{"name":"office_save","description":"Atomically persist one mutable session","inputSchema":{"type":"object","properties":{"session":{"type":"string"},"output":{"type":"string"},"overwrite":{"type":"boolean"}},"required":["session"]}},{"name":"office_close","description":"Close a session, refusing unsaved changes unless discard=true","inputSchema":{"type":"object","properties":{"session":{"type":"string"},"discard":{"type":"boolean"}},"required":["session"]}},{"name":"office_collaboration_create","description":"Create or join a durable Yjs v1 collaboration replica store","inputSchema":{"type":"object","properties":{"store":{"type":"string"},"artifactId":{"type":"string"},"kind":{"type":"string"},"actorId":{"type":"string"},"actorKind":{"type":"string"},"operationId":{"type":"string"},"mode":{"type":"string"},"namespace":{"type":"string"},"clientId":{"type":"integer"},"initialUpdateBase64":{"type":"string"}},"required":["store","artifactId","kind","actorId","operationId"]}},{"name":"office_collaboration_inspect","description":"Inspect a collaboration replica manifest and state vector","inputSchema":{"type":"object","properties":{"store":{"type":"string"}},"required":["store"]}},{"name":"office_collaboration_read","description":"Read current content and frameCaret from a collaboration replica","inputSchema":{"type":"object","properties":{"store":{"type":"string"}},"required":["store"]}},{"name":"office_collaboration_find","description":"Find 1-based UTF-16 matches in a collaboration replica","inputSchema":{"type":"object","properties":{"store":{"type":"string"},"find":{"type":"string"},"limit":{"type":"integer"}},"required":["store","find"]}},{"name":"office_collaboration_diff","description":"Compute Yjs v1 binary diff update and state vector","inputSchema":{"type":"object","properties":{"store":{"type":"string"},"stateVectorBase64":{"type":"string"}},"required":["store"]}},{"name":"office_collaboration_apply","description":"Apply a base64 Yjs v1 binary update with idempotent operationId","inputSchema":{"type":"object","properties":{"store":{"type":"string"},"updateBase64":{"type":"string"},"actorId":{"type":"string"},"artifactId":{"type":"string"},"kind":{"type":"string"},"mode":{"type":"string"},"operationId":{"type":"string"},"ifStateVectorBase64":{"type":"string"}},"required":["store","updateBase64","actorId","artifactId","kind","mode","operationId"]}},{"name":"office_collaboration_mutate","description":"Apply a typed collaboration mutation with optimistic drift check","inputSchema":{"type":"object","properties":{"store":{"type":"string"},"mutation":{"type":"object"},"actorId":{"type":"string"},"artifactId":{"type":"string"},"kind":{"type":"string"},"mode":{"type":"string"},"operationId":{"type":"string"},"ifStateVectorBase64":{"type":"string"}},"required":["store","mutation","actorId","artifactId","kind","mode","operationId"]}},{"name":"office_collaboration_events","description":"Read append-only collaboration events after a sequence cursor","inputSchema":{"type":"object","properties":{"store":{"type":"string"},"afterSequence":{"type":"integer"},"limit":{"type":"integer"},"includeUpdates":{"type":"boolean"}},"required":["store"]}},{"name":"office_collaboration_checkpoint","description":"Checkpoint or leave a collaboration replica store","inputSchema":{"type":"object","properties":{"store":{"type":"string"},"actorId":{"type":"string"},"artifactId":{"type":"string"},"kind":{"type":"string"},"mode":{"type":"string"},"operationId":{"type":"string"},"leave":{"type":"boolean"},"ifStateVectorBase64":{"type":"string"}},"required":["store","actorId","artifactId","kind","mode","operationId"]}},{"name":"office_install_compat","description":"Report native KOffice runtime compatibility and capabilities","inputSchema":{"type":"object","properties":{}}}]""";
}

fn serve_mcp() -> i64 {
    var slots: SessionSlot[16] = [SessionSlot { .. }; 16];
    var blob_pool: u8[>..] = [];
    var line: u8[>..] = [];
    loop {
        line.clear();
        if !read_line(line) { break; }
        let trimmed = trim(line);
        if trimmed.len == 0 { continue; }
        var nodes: json::Node[>..] = [];
        var buf: u8[>..] = [];
        let req, err = json::parse(trimmed, nodes, buf);
        if err.len > 0 { continue; }
        let method, _ = json::as_string(json::member(req, "method"));
        let id_node = json::member(req, "id");
        guard id_node else { continue; }
        var id_str: u8[>..] = [];
        match id_node.val {
            Int v => { format(id_str, v.v); },
            Str v => { json::format_string(id_str, v.s); },
            _ => { id_str.append("null"); },
        }

        if method == "initialize" {
            print("{\"jsonrpc\":\"2.0\",\"id\":", id_str[..],
                ",\"result\":{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"koffice-native\",\"title\":\"KOffice\",\"version\":\"",
                VERSION, "\"}}}");
        } else if method == "tools/list" {
            print("{\"jsonrpc\":\"2.0\",\"id\":", id_str[..], ",\"result\":{\"tools\":", mcp_tools_list_json(), "}}");
        } else if method == "tools/call" {
            let params = json::member(req, "params");
            let tname, _ = json::as_string(json::member(params, "name"));
            let args_n = json::member(params, "arguments");
            if tname == "office_validate" {
                let fp, _ = json::as_string(json::member(args_n, "file"));
                var book = opc::Book { .. };
                var rl: i64 = 0; var dg: u8[>..] = [];
                if open_book(fp, book, rl, dg) {
                    var fpj: u8[>..] = []; json::format_string(fpj, fp);
                    mcp_reply_tool(id_str[..], false, str("{\"valid\":true,\"path\":", fpj[..], ",\"kind\":\"", opc::kind_name(opc::detect_kind(book)), "\",\"contentSha256\":\"", dg[..], "\"}"));
                } else {
                    mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.package_invalid\"}");
                }
            } else if tname == "office_create" || tname == "office_open" {
                let sid, _ = json::as_string(json::member(args_n, "session"));
                let fp, _ = json::as_string(json::member(args_n, "file"));
                let ro, has_ro = json::as_bool(json::member(args_n, "readOnly"));
                let read_only = if tname == "office_open" && has_ro { ro } else { false };
                let existing = find_session(slots[..], sid);
                if existing >= 0 {
                    if tname == "office_open" && slots[existing].path[..] == fp && policy::session_open_allowed(false, true, slots[existing].read_only == read_only) {
                        mcp_reply_tool(id_str[..], false, session_json(slots[existing])[..]);
                    } else {
                        mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.session_exists\"}");
                    }
                    continue;
                }
                var free_idx = -1;
                for i in slots.len { if !slots[i].active { free_idx = i; break; } }
                if free_idx < 0 || sid.len == 0 || sid.len > 128 || fp.len == 0 || fp.len > 1024 {
                    mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.session_limit\"}");
                    continue;
                }
                var bytes: u8[>..] = [];
                var kind = opc::KIND_UNKNOWN;
                if tname == "office_create" {
                    kind = opc::kind_for_path(fp);
                    var ok = false;
                    if kind == opc::KIND_WORD { ok = markup::create_blank_docx(bytes); }
                    else if kind == opc::KIND_SPREADSHEET { ok = markup::create_blank_xlsx(bytes); }
                    else if kind == opc::KIND_PRESENTATION { ok = markup::create_blank_pptx(bytes); }
                    if !ok || !write_file_atomic(fp, bytes[..]) {
                        mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.create_failed\"}");
                        continue;
                    }
                } else {
                    if !read_file(fp, bytes) {
                        mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.file_read_failed\"}");
                        continue;
                    }
                    var bk = opc::Book { .. };
                    if !opc::open(bytes[..], bk) {
                        mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.package_invalid\"}");
                        continue;
                    }
                    kind = opc::detect_kind(bk);
                    if kind == opc::KIND_UNKNOWN {
                        mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.document_kind_unknown\"}");
                        continue;
                    }
                }
                slots[free_idx].active = true;
                slots[free_idx].id.clear(); slots[free_idx].id.append(sid);
                slots[free_idx].path.clear(); slots[free_idx].path.append(fp);
                slots[free_idx].read_only = read_only;
                slots[free_idx].dirty = false;
                slots[free_idx].kind = kind;
                slots[free_idx].bytes_off = blob_pool.len;
                slots[free_idx].bytes_len = bytes.len;
                blob_pool.append(bytes[..]);
                mcp_reply_tool(id_str[..], false, session_json(slots[free_idx])[..]);
            } else if tname == "office_list" {
                var arr: u8[>..] = [];
                var cnt = 0;
                for i in slots.len {
                    if slots[i].active {
                        if cnt > 0 { arr.push(','); }
                        arr.append(session_json(slots[i])[..]);
                        cnt++;
                    }
                }
                mcp_reply_tool(id_str[..], false, str("{\"count\":", cnt, ",\"sessions\":[", arr[..], "]}"));
            } else if tname == "office_get" || tname == "office_query" || tname == "office_find" || tname == "office_view" || tname == "office_raw_xml" {
                let sid, _ = json::as_string(json::member(args_n, "session"));
                let idx = find_session(slots[..], sid);
                if idx < 0 { mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.session_not_found\"}"); continue; }
                var bk = opc::Book { .. };
                let sbytes = blob_pool[slots[idx].bytes_off..slots[idx].bytes_off + slots[idx].bytes_len];
                if !opc::open(sbytes, bk) { mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.package_invalid\"}"); continue; }
                var sj: u8[>..] = []; json::format_string(sj, sid);
                if tname == "office_get" {
                    let p, has_p = json::as_string(json::member(args_n, "path"));
                    let d = json_opt_i64(json::member(args_n, "depth"), 1);
                    var nj: u8[>..] = [];
                    if ooxml::get_node_json(bk, if has_p && p.len > 0 { p } else { "/" }, d, nj) {
                        mcp_reply_tool(id_str[..], false, str("{\"session\":", sj[..], ",\"node\":", nj[..], "}"));
                    } else { mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.path_not_found\"}"); }
                } else if tname == "office_query" {
                    let sel, _ = json::as_string(json::member(args_n, "selector"));
                    let lim = json_opt_i64(json::member(args_n, "limit"), 200);
                    var arr: u8[>..] = []; var tot: i64 = 0;
                    if ooxml::query_json(bk, sel, lim, arr, tot) {
                        mcp_reply_tool(id_str[..], false, str("{\"session\":", sj[..], ",\"matches\":", tot, ",\"results\":[", arr[..], "]}"));
                    } else { mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.query_failed\"}"); }
                } else if tname == "office_find" {
                    let fnd, _ = json::as_string(json::member(args_n, "find"));
                    let p, has_p = json::as_string(json::member(args_n, "path"));
                    let lim = json_opt_i64(json::member(args_n, "limit"), 50);
                    var rj: u8[>..] = []; var tot: i64 = 0;
                    if ooxml::find_text_json(bk, if has_p && p.len > 0 { p } else { "/" }, fnd, lim, rj, tot) {
                        mcp_reply_tool(id_str[..], false, str("{\"session\":", sj[..], ",\"result\":", rj[..], "}"));
                    } else { mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.find_failed\"}"); }
                } else if tname == "office_view" {
                    let v, _ = json::as_string(json::member(args_n, "view"));
                    var rj: u8[>..] = [];
                    var ok = false;
                    if v == "text" { ok = ooxml::view_text_json(bk, rj); }
                    else if v == "outline" { ok = ooxml::view_outline_json(bk, rj); }
                    else if v == "stats" { ok = ooxml::view_stats_json(bk, rj); }
                    else if v == "issues" { ok = ooxml::view_issues_json(bk, rj); }
                    else if v == "html" { ok = ooxml::view_html_json(bk, rj); }
                    else if v == "svg" { ok = ooxml::view_svg_json(bk, rj); }
                    if ok { mcp_reply_tool(id_str[..], false, str("{\"session\":", sj[..], ",\"view\":\"", v, "\",\"result\":", rj[..], "}")); }
                    else { mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.view_invalid\"}"); }
                } else {
                    let part, _ = json::as_string(json::member(args_n, "part"));
                    var rj: u8[>..] = [];
                    if ooxml::raw_part_json(bk, part, rj) {
                        mcp_reply_tool(id_str[..], false, str("{\"session\":", sj[..], ",\"result\":", rj[..], "}"));
                    } else { mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.part_not_found\"}"); }
                }
            } else if tname == "office_apply_batch" {
                let sid, _ = json::as_string(json::member(args_n, "session"));
                let idx = find_session(slots[..], sid);
                if idx < 0 || slots[idx].read_only { mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.session_immutable\"}"); continue; }
                var bk = opc::Book { .. };
                let sbytes = blob_pool[slots[idx].bytes_off..slots[idx].bytes_off + slots[idx].bytes_len];
                if !opc::open(sbytes, bk) { mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.package_invalid\"}"); continue; }
                // Re-serialize arguments node for batch parser
                var applied: i64 = 0;
                // Extract mutations slice directly from raw line
                let mpos = find(trimmed, "\"mutations\"");
                if mpos < 0 { mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.batch_invalid\"}"); continue; }
                let arr_start = find(trimmed[mpos..], "[");
                if arr_start < 0 { mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.batch_invalid\"}"); continue; }
                // Find balanced closing bracket
                var depth = 0;
                var in_str = false;
                var esc = false;
                var arr_end = -1;
                var k = mpos + arr_start;
                while k < trimmed.len {
                    let ch = trimmed[k];
                    if in_str {
                        if esc { esc = false; }
                        else if ch == '\\' { esc = true; }
                        else if ch == '"' { in_str = false; }
                    } else {
                        if ch == '"' { in_str = true; }
                        else if ch == '[' { depth++; }
                        else if ch == ']' { depth--; if depth == 0 { arr_end = k + 1; break; } }
                    }
                    k++;
                }
                if arr_end < 0 || !ooxml_edit::apply_batch_json(bk, trimmed[mpos + arr_start..arr_end], applied) {
                    mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.batch_failed\"}");
                    continue;
                }
                var updated_bytes: u8[>..] = [];
                if !opc::save_book(bk, updated_bytes) { mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.save_failed\"}"); continue; }
                slots[idx].bytes_off = blob_pool.len;
                slots[idx].bytes_len = updated_bytes.len;
                blob_pool.append(updated_bytes[..]);
                slots[idx].dirty = true;
                var sj: u8[>..] = []; json::format_string(sj, sid);
                mcp_reply_tool(id_str[..], false, str("{\"session\":", sj[..], ",\"atomic\":true,\"persisted\":false,\"applied\":", applied, ",\"document\":", session_json(slots[idx])[..], "}"));
            } else if tname == "office_save" {
                let sid, _ = json::as_string(json::member(args_n, "session"));
                let out_s, has_out = json::as_string(json::member(args_n, "output"));
                let ov, has_ov = json::as_bool(json::member(args_n, "overwrite"));
                let idx = find_session(slots[..], sid);
                if idx < 0 || slots[idx].read_only { mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.session_immutable\"}"); continue; }
                let dest = if has_out && out_s.len > 0 { out_s } else { slots[idx].path[..] };
                if has_out && out_s.len > 0 && !(has_ov && ov) && file_exists(dest) {
                    mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.output_exists\"}");
                    continue;
                }
                let sbytes = blob_pool[slots[idx].bytes_off..slots[idx].bytes_off + slots[idx].bytes_len];
                if !write_file_atomic(dest, sbytes) {
                    mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.save_failed\"}");
                    continue;
                }
                if has_out && out_s.len > 0 && out_s.len <= 1024 {
                    slots[idx].path.clear(); slots[idx].path.append(dest);
                }
                slots[idx].dirty = false;
                var sj: u8[>..] = []; json::format_string(sj, sid);
                mcp_reply_tool(id_str[..], false, str("{\"session\":", sj[..], ",\"saved\":true,\"document\":", session_json(slots[idx])[..], "}"));
            } else if tname == "office_close" {
                let sid, _ = json::as_string(json::member(args_n, "session"));
                let disc, has_disc = json::as_bool(json::member(args_n, "discard"));
                let discard = if has_disc { disc } else { false };
                let idx = find_session(slots[..], sid);
                if idx < 0 { mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.session_not_found\"}"); continue; }
                if !policy::session_close_allowed(slots[idx].dirty, discard) {
                    mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.unsaved_changes\"}");
                    continue;
                }
                var pj: u8[>..] = []; json::format_string(pj, slots[idx].path[..]);
                var sj: u8[>..] = []; json::format_string(sj, sid);
                slots[idx].active = false;
                slots[idx].dirty = false;
                slots[idx].bytes_off = 0;
                slots[idx].bytes_len = 0;
                mcp_reply_tool(id_str[..], false, str("{\"session\":", sj[..], ",\"closed\":true,\"discarded\":", discard, ",\"path\":", pj[..], "}"));
            } else if tname == "office_install_compat" {
                mcp_reply_tool(id_str[..], false, str("{\"compatible\":true,\"runtime\":\"koffice-pure-k\",\"version\":\"", VERSION, "\",\"tools\":23,\"yjsWireVersion\":1}"));
            } else if tname == "office_collaboration_create" {
                let stp, _ = json::as_string(json::member(args_n, "store"));
                let art, _ = json::as_string(json::member(args_n, "artifactId"));
                let knd, _ = json::as_string(json::member(args_n, "kind"));
                let act, _ = json::as_string(json::member(args_n, "actorId"));
                let op, _ = json::as_string(json::member(args_n, "operationId"));
                let md_s, ok_m = json::as_string(json::member(args_n, "mode"));
                let init_u, _ = json::as_string(json::member(args_n, "initialUpdateBase64"));
                let cid = json_opt_i64(json::member(args_n, "clientId"), 1);
                var rep = collab::ReplicaStore { .. };
                if !collab::create_replica(rep, art, knd, act, op, if ok_m { md_s } else { "edit" }, cid, init_u) || !collab::save_store(rep, stp) {
                    mcp_reply_tool(id_str[..], true, "{\"code\":\"office.collaboration.create_failed\"}"); continue;
                }
                var insp: u8[>..] = []; collab::inspect_json(rep, stp, insp);
                mcp_reply_tool(id_str[..], false, str("{\"action\":\"created\",\"replica\":", insp[..], "}"));
            } else if tname == "office_collaboration_inspect" {
                let stp, _ = json::as_string(json::member(args_n, "store"));
                var rep = collab::ReplicaStore { .. };
                if !collab::load_store(stp, rep) { mcp_reply_tool(id_str[..], true, "{\"code\":\"office.collaboration.store_not_found\"}"); continue; }
                var insp: u8[>..] = []; collab::inspect_json(rep, stp, insp);
                mcp_reply_tool(id_str[..], false, str("{\"action\":\"inspect\",\"replica\":", insp[..], "}"));
            } else if tname == "office_collaboration_read" {
                let stp, _ = json::as_string(json::member(args_n, "store"));
                var rep = collab::ReplicaStore { .. };
                if !collab::load_store(stp, rep) { mcp_reply_tool(id_str[..], true, "{\"code\":\"office.collaboration.store_not_found\"}"); continue; }
                var cj: u8[>..] = []; json::format_string(cj, rep.content[..]);
                var svj: u8[>..] = []; json::format_string(svj, rep.sv_b64[..]);
                mcp_reply_tool(id_str[..], false, str("{\"action\":\"read\",\"kind\":\"", rep.kind[..], "\",\"sequence\":", rep.sequence, ",\"stateVectorBase64\":", svj[..], ",\"content\":", cj[..], "}"));
            } else if tname == "office_collaboration_find" {
                let stp, _ = json::as_string(json::member(args_n, "store"));
                let needle, _ = json::as_string(json::member(args_n, "find"));
                var rep = collab::ReplicaStore { .. };
                if !collab::load_store(stp, rep) { mcp_reply_tool(id_str[..], true, "{\"code\":\"office.collaboration.store_not_found\"}"); continue; }
                var cnt = 0; var p = 0;
                while needle.len > 0 && p + needle.len <= rep.content.len && cnt < 200 {
                    let rel = find(rep.content[p..], needle);
                    if rel < 0 { break; }
                    cnt++; p = p + rel + needle.len;
                }
                mcp_reply_tool(id_str[..], false, str("{\"action\":\"find\",\"matchCount\":", cnt, "}"));
            } else if tname == "office_collaboration_diff" {
                let stp, _ = json::as_string(json::member(args_n, "store"));
                var rep = collab::ReplicaStore { .. };
                if !collab::load_store(stp, rep) { mcp_reply_tool(id_str[..], true, "{\"code\":\"office.collaboration.store_not_found\"}"); continue; }
                var dj: u8[>..] = []; collab::diff_json(rep, dj);
                mcp_reply_tool(id_str[..], false, dj[..]);
            } else if tname == "office_collaboration_apply" {
                let stp, _ = json::as_string(json::member(args_n, "store"));
                let ub64, _ = json::as_string(json::member(args_n, "updateBase64"));
                let act, _ = json::as_string(json::member(args_n, "actorId"));
                let op, _ = json::as_string(json::member(args_n, "operationId"));
                let md, _ = json::as_string(json::member(args_n, "mode"));
                let if_sv, _ = json::as_string(json::member(args_n, "ifStateVectorBase64"));
                var rep = collab::ReplicaStore { .. };
                if !collab::load_store(stp, rep) { mcp_reply_tool(id_str[..], true, "{\"code\":\"office.collaboration.store_not_found\"}"); continue; }
                let oka, replay, errc = collab::apply_binary_update(rep, ub64, act, op, md, if_sv);
                if !oka { mcp_reply_tool(id_str[..], true, str("{\"code\":\"", errc, "\"}")); continue; }
                if !replay { collab::save_store(rep, stp); }
                var svj: u8[>..] = []; json::format_string(svj, rep.sv_b64[..]);
                mcp_reply_tool(id_str[..], false, str("{\"action\":\"applied\",\"replayed\":", replay, ",\"sequence\":", rep.sequence, ",\"stateVectorBase64\":", svj[..], "}"));
            } else if tname == "office_collaboration_mutate" {
                let stp, _ = json::as_string(json::member(args_n, "store"));
                let act, _ = json::as_string(json::member(args_n, "actorId"));
                let op, _ = json::as_string(json::member(args_n, "operationId"));
                let md, _ = json::as_string(json::member(args_n, "mode"));
                let if_sv, _ = json::as_string(json::member(args_n, "ifStateVectorBase64"));
                var rep = collab::ReplicaStore { .. };
                if !collab::load_store(stp, rep) { mcp_reply_tool(id_str[..], true, "{\"code\":\"office.collaboration.store_not_found\"}"); continue; }
                // Re-serialize mutation object slice directly from raw line
                let mpos = find(trimmed, "\"mutation\":");
                if mpos < 0 { mcp_reply_tool(id_str[..], true, "{\"code\":\"office.collaboration.missing_mutation\"}"); continue; }
                let msub = trimmed[mpos + 11..];
                let okm, replay, errc = collab::apply_typed_mutation(rep, msub, act, op, md, if_sv);
                if !okm { mcp_reply_tool(id_str[..], true, str("{\"code\":\"", errc, "\"}")); continue; }
                if !replay { collab::save_store(rep, stp); }
                var svj: u8[>..] = []; json::format_string(svj, rep.sv_b64[..]);
                mcp_reply_tool(id_str[..], false, str("{\"action\":\"mutated\",\"replayed\":", replay, ",\"sequence\":", rep.sequence, ",\"stateVectorBase64\":", svj[..], "}"));
            } else if tname == "office_collaboration_events" {
                let stp, _ = json::as_string(json::member(args_n, "store"));
                let after = json_opt_i64(json::member(args_n, "afterSequence"), 0);
                var rep = collab::ReplicaStore { .. };
                if !collab::load_store(stp, rep) { mcp_reply_tool(id_str[..], true, "{\"code\":\"office.collaboration.store_not_found\"}"); continue; }
                var cnt = 0;
                for ev in rep.events { if ev.sequence > after { cnt++; } }
                mcp_reply_tool(id_str[..], false, str("{\"action\":\"events\",\"count\":", cnt, ",\"latestSequence\":", rep.sequence, "}"));
            } else if tname == "office_collaboration_checkpoint" {
                let stp, _ = json::as_string(json::member(args_n, "store"));
                let act, _ = json::as_string(json::member(args_n, "actorId"));
                let op, _ = json::as_string(json::member(args_n, "operationId"));
                let lv, _ = json::as_bool(json::member(args_n, "leave"));
                var rep = collab::ReplicaStore { .. };
                if !collab::load_store(stp, rep) { mcp_reply_tool(id_str[..], true, "{\"code\":\"office.collaboration.store_not_found\"}"); continue; }
                let replay = collab::find_receipt(rep, op) >= 0;
                if !replay {
                    if lv { rep.live = false; }
                    collab::record_receipt_and_event(rep, act, op, if lv { "leave" } else { "checkpoint" }, "mcp");
                    collab::save_store(rep, stp);
                }
                mcp_reply_tool(id_str[..], false, str("{\"action\":\"", if lv { "leave" } else { "checkpoint" }, "\",\"replayed\":", replay, ",\"live\":", rep.live, ",\"sequence\":", rep.sequence, "}"));
            } else {
                print("{\"jsonrpc\":\"2.0\",\"id\":", id_str[..], ",\"error\":{\"code\":-32601,\"message\":\"Unknown tool\"}}");
            }
        } else {
            print("{\"jsonrpc\":\"2.0\",\"id\":", id_str[..], ",\"error\":{\"code\":-32601,\"message\":\"Method not found\"}}");
        }
    }
    return 0;
}

fn dispatch() -> i64 {
    let argv = args();
    let as_json = has_flag(argv, "--json");
    let out_long = flag_val(argv, "--output");
    let out_path = if out_long.len > 0 { out_long } else { flag_val(argv, "-o") };

    // Extract positional arguments skipping known --flag value pairs
    var pos: u8[:][>..] = [];
    var i = 1;
    while i < argv.len {
        let a = argv[i];
        if a == "--json" || a == "--force" || a == "--regex" || a == "--header" || a == "--include-updates" || a == "--full" { i++; continue; }
        if a == "--depth" || a == "--limit" || a == "--find" || a == "--replace" || a == "--occurrence" ||
           a == "--type" || a == "--text" || a == "--number" || a == "--formula" || a == "--output" || a == "-o" ||
           a == "--input" || a == "--data" || a == "--count" || a == "--file" || a == "--format" || a == "--start-cell" || a == "--position" ||
           a == "--rows" || a == "--columns" || a == "--url" || a == "--display" || a == "--author" || a == "--initials" ||
           a == "--alt" || a == "--width" || a == "--height" || a == "--x-emu" || a == "--y-emu" || a == "--name" ||
           a == "--ref" || a == "--range" || a == "--key" || a == "--to" || a == "--index" || a == "--before" || a == "--after" ||
           a == "--bold" || a == "--italic" || a == "--underline" || a == "--strikethrough" || a == "--text-color" ||
           a == "--font-family" || a == "--font-size" || a == "--align" || a == "--merge-cells" || a == "--boolean" ||
           a == "--artifact-id" || a == "--kind" || a == "--actor-id" || a == "--actor-kind" || a == "--operation-id" ||
           a == "--mode" || a == "--namespace" || a == "--client-id" || a == "--state-vector" || a == "--state-vector-input" ||
           a == "--if-state-vector" || a == "--if-state-vector-input" || a == "--mutation" || a == "--mutation-input" ||
           a == "--after-sequence" || a == "--poll-ms" || a == "--timeout-ms" || a == "--max-events" ||
           a == "--host" || a == "--port" || a == "--auth-token" || a == "--max-sessions" || a == "--port-file" ||
           a == "--password" || a == "--iterations" || a == "--key-hex" || a == "--pub-hex" || a == "--sig-hex" {
            i += 2;
            continue;
        }
        pos.push(a);
        i++;
    }

    if pos.len == 0 || pos[0] == "help" || pos[0] == "--help" || pos[0] == "-h" {
        emit_ok(as_json,
            "koffice — pure K native Office document tools\nusage: koffice validate|create|get|query|find|view|raw|raw-set|merge|add|set|remove|swap|batch|mcp",
            "{\"commands\":[\"validate\",\"create\",\"get\",\"query\",\"find\",\"view\",\"raw\",\"raw-set\",\"merge\",\"add\",\"set\",\"remove\",\"swap\",\"batch\",\"mcp\"],\"formats\":[\"docx\",\"xlsx\",\"pptx\"]}");
        return 0;
    }

    var base = 0;
    if pos[0] == "native" && pos.len >= 2 { base = 1; }
    let cmd = pos[base];

    if cmd == "--version" || cmd == "-V" || cmd == "version" {
        emit_ok(as_json, VERSION, str("{\"version\":\"", VERSION, "\"}"));
        return 0;
    }
    if cmd == "mcp" { return serve_mcp(); }
    if cmd == "collab" { return cmd_collab(pos[..], base, argv, out_path, as_json); }
    if cmd == "skills" { return cmd_skills(pos[..], base, argv, as_json); }
    if cmd == "validate" {
        if pos.len != base + 2 { return emit_err(as_json, "use.office.usage", "validate requires <file>"); }
        return cmd_validate(pos[base + 1], as_json);
    }
    if cmd == "create" {
        if pos.len != base + 2 { return emit_err(as_json, "use.office.usage", "create requires <file>"); }
        return cmd_create(pos[base + 1], as_json);
    }
    if cmd == "get" {
        if pos.len < base + 2 || pos.len > base + 3 { return emit_err(as_json, "use.office.usage", "get requires <file> [path]"); }
        let p = if pos.len == base + 3 { pos[base + 2] } else { "/" };
        var d: i64 = 1;
        let ds = flag_val(argv, "--depth");
        if ds.len > 0 { let n, ok = parse_int(ds); if !ok { return emit_err(as_json, "use.office.usage", "invalid --depth"); } d = n; }
        return cmd_get(pos[base + 1], p, d, as_json);
    }
    if cmd == "query" {
        if pos.len != base + 3 { return emit_err(as_json, "use.office.usage", "query requires <file> <selector>"); }
        return cmd_query(pos[base + 1], pos[base + 2], as_json);
    }
    if cmd == "find" {
        if pos.len < base + 2 || pos.len > base + 3 { return emit_err(as_json, "use.office.usage", "find requires <file> [path] --find <text>"); }
        let p = if pos.len == base + 3 { pos[base + 2] } else { "/" };
        let fnd = flag_val(argv, "--find");
        if fnd.len == 0 { return emit_err(as_json, "use.office.usage", "find requires --find <text>"); }
        var lim: i64 = 50;
        let ls = flag_val(argv, "--limit");
        if ls.len > 0 { let n, ok = parse_int(ls); if !ok { return emit_err(as_json, "use.office.usage", "invalid --limit"); } lim = n; }
        return cmd_find(pos[base + 1], p, fnd, lim, as_json);
    }
    if cmd == "view" {
        if pos.len != base + 3 { return emit_err(as_json, "use.office.usage", "view requires <file> <mode>"); }
        return cmd_view(pos[base + 1], pos[base + 2], argv, as_json);
    }
    if cmd == "raw" {
        if pos.len != base + 3 { return emit_err(as_json, "use.office.usage", "raw requires <file> <part>"); }
        return cmd_raw(pos[base + 1], pos[base + 2], as_json);
    }
    if cmd == "raw-set" {
        if pos.len != base + 3 { return emit_err(as_json, "use.office.usage", "raw-set requires <file> <part> --input <xml>"); }
        return cmd_raw_set(pos[base + 1], pos[base + 2], flag_val(argv, "--input"), out_path, as_json);
    }
    if cmd == "add" {
        if pos.len != base + 3 { return emit_err(as_json, "use.office.usage", "add requires <file> <parent> --type <kind>"); }
        return cmd_add(pos[base + 1], pos[base + 2], flag_val(argv, "--type"), flag_val(argv, "--text"), argv, out_path, as_json);
    }
    if cmd == "set" {
        if pos.len != base + 3 { return emit_err(as_json, "use.office.usage", "set requires <file> <path>"); }
        return cmd_set(pos[base + 1], pos[base + 2], argv, out_path, as_json);
    }
    if cmd == "remove" {
        if pos.len != base + 3 { return emit_err(as_json, "use.office.usage", "remove requires <file> <path>"); }
        return cmd_remove(pos[base + 1], pos[base + 2], out_path, as_json);
    }
    if cmd == "swap" {
        if pos.len != base + 4 { return emit_err(as_json, "use.office.usage", "swap requires <file> <path1> <path2>"); }
        return cmd_swap(pos[base + 1], pos[base + 2], pos[base + 3], out_path, as_json);
    }
    if cmd == "merge" {
        if pos.len != base + 3 { return emit_err(as_json, "use.office.usage", "merge requires <template> <output> --data <json>"); }
        return cmd_merge(pos[base + 1], pos[base + 2], flag_val(argv, "--data"), has_flag(argv, "--force"), as_json);
    }
    if cmd == "batch" {
        if pos.len != base + 2 { return emit_err(as_json, "use.office.usage", "batch requires <file> --input <batch.json>"); }
        return cmd_batch(pos[base + 1], flag_val(argv, "--input"), out_path, as_json);
    }
    if cmd == "export-pdf" {
        if pos.len != base + 2 { return emit_err(as_json, "use.office.usage", "export-pdf requires <file> -o <out.pdf>"); }
        return cmd_export_pdf(pos[base + 1], out_path, as_json);
    }
    if cmd == "recalculate" {
        if pos.len != base + 2 { return emit_err(as_json, "use.office.usage", "recalculate requires <file.xlsx>"); }
        return cmd_recalculate(pos[base + 1], out_path, as_json);
    }
    if cmd == "import" {
        if pos.len < base + 3 { return emit_err(as_json, "use.office.usage", "import requires <file.xlsx> <sheet> <source.csv>"); }
        let src_f = if pos.len >= base + 4 { pos[base + 3] } else { flag_val(argv, "--file") };
        let is_tsv = flag_val(argv, "--format") == "tsv" || ends_with(src_f, ".tsv");
        return cmd_import_csv(pos[base + 1], pos[base + 2], src_f, is_tsv, out_path, as_json);
    }
    if cmd == "insert-rows" || cmd == "delete-rows" || cmd == "insert-columns" || cmd == "delete-columns" {
        if pos.len != base + 4 { return emit_err(as_json, "use.office.usage", "row/col shift requires <file.xlsx> <sheet> <start>"); }
        let start, ok_s = parse_int(pos[base + 3]);
        if !ok_s { return emit_err(as_json, "use.office.usage", "invalid start index"); }
        var cnt: i64 = 1;
        let cs = flag_val(argv, "--count");
        if cs.len > 0 { let n, okn = parse_int(cs); if okn && n > 0 { cnt = n; } }
        let is_col = cmd == "insert-columns" || cmd == "delete-columns";
        let is_del = cmd == "delete-rows" || cmd == "delete-columns";
        return cmd_shift_rc(pos[base + 1], pos[base + 2], start, cnt, is_col, is_del, out_path, as_json);
    }
    if cmd == "rename-sheet" || cmd == "copy-sheet" {
        if pos.len != base + 4 { return emit_err(as_json, "use.office.usage", "sheet op requires <file.xlsx> <sheet> <new-name>"); }
        return cmd_sheet_op(pos[base + 1], pos[base + 2], pos[base + 3], cmd == "copy-sheet", out_path, as_json);
    }
    if cmd == "move-sheet" {
        if pos.len != base + 4 { return emit_err(as_json, "use.office.usage", "move-sheet requires <file.xlsx> <sheet> <pos>"); }
        let p1, okp = parse_int(pos[base + 3]);
        if !okp { return emit_err(as_json, "use.office.usage", "invalid position"); }
        return cmd_move_sheet(pos[base + 1], pos[base + 2], p1, out_path, as_json);
    }
    if cmd == "sort" {
        if pos.len != base + 3 { return emit_err(as_json, "use.office.usage", "sort requires <file.xlsx> <sheet> --key <col[:asc|desc]>"); }
        let key_s = if flag_val(argv, "--key").len > 0 { flag_val(argv, "--key") } else { "A:asc" };
        let hdr = has_flag(argv, "--header");
        return cmd_sort_xlsx(pos[base + 1], pos[base + 2], key_s, hdr, out_path, as_json);
    }
    if cmd == "dump" {
        if pos.len < base + 2 { return emit_err(as_json, "use.office.usage", "dump requires <file>"); }
        return cmd_dump(pos[base + 1], out_path, as_json);
    }
    if cmd == "move" || cmd == "copy" {
        if pos.len != base + 3 { return emit_err(as_json, "use.office.usage", "move/copy requires <file> <path>"); }
        return cmd_move_copy(pos[base + 1], pos[base + 2], flag_val(argv, "--index"), cmd == "copy", out_path, as_json);
    }
    if cmd == "add-part" {
        if pos.len < base + 3 { return emit_err(as_json, "use.office.usage", "add-part requires <file> <parent> --type header|footer"); }
        return cmd_add_part(pos[base + 1], flag_val(argv, "--type"), flag_val(argv, "--text"), out_path, as_json);
    }
    if cmd == "watch" {
        if pos.len != base + 2 { return emit_err(as_json, "use.office.usage", "watch requires <file>"); }
        return cmd_watch(pos[base + 1], as_json);
    }
    if cmd == "encrypt" {
        if pos.len != base + 2 { return emit_err(as_json, "use.office.usage", "encrypt requires <file> --output <out.kvlt> --password <pw>"); }
        let pw = flag_val(argv, "--password");
        if pw.len == 0 || out_path.len == 0 {
            return emit_err(as_json, "use.office.usage", "encrypt requires --password and --output");
        }
        var iters = kcrypto::VAULT_DEFAULT_ITERS;
        let is_f = flag_val(argv, "--iterations");
        if is_f.len > 0 { let iv, oki = parse_int(is_f); if oki { iters = iv; } }
        var raw: u8[>..] = [];
        if !os::read_file(pos[base + 1], raw) {
            return emit_err(as_json, "office.io.read_failed", str("Cannot read file: ", pos[base + 1]));
        }
        var salt: u8[16] = [0; 16];
        var nonce: u8[12] = [0; 12];
        let _ = kcrypto::derive_salt_nonce(str(pos[base + 1], "|", out_path)[..], raw[..], salt[..], nonce[..]);
        var sealed: u8[>..] = [];
        if !kcrypto::vault_seal(raw[..], pw, salt[..], nonce[..], iters, sealed) {
            return emit_err(as_json, "office.crypto.encrypt_failed", "AES-256-GCM vault encryption failed");
        }
        if !os::write_file(out_path, sealed[..]) {
            return emit_err(as_json, "office.io.write_failed", str("Cannot write vault: ", out_path));
        }
        emit_ok(as_json, str("Encrypted ", raw.len, " bytes -> ", sealed.len, " bytes (", out_path, ")"),
            str("{\"action\":\"encrypt\",\"algorithm\":\"aes-256-gcm\",\"iterations\":", iters, ",\"plaintextBytes\":", raw.len, ",\"vaultBytes\":", sealed.len, "}"));
        return 0;
    }
    if cmd == "decrypt" {
        if pos.len != base + 2 { return emit_err(as_json, "use.office.usage", "decrypt requires <file.kvlt> --output <out> --password <pw>"); }
        let pw = flag_val(argv, "--password");
        if pw.len == 0 || out_path.len == 0 {
            return emit_err(as_json, "use.office.usage", "decrypt requires --password and --output");
        }
        var blob: u8[>..] = [];
        if !os::read_file(pos[base + 1], blob) {
            return emit_err(as_json, "office.io.read_failed", str("Cannot read vault: ", pos[base + 1]));
        }
        var plain: u8[>..] = [];
        if !kcrypto::vault_open(blob[..], pw, plain) {
            return emit_err(as_json, "office.crypto.auth_failed", "AES-256-GCM authentication failed (wrong password or tampered vault)");
        }
        if !os::write_file(out_path, plain[..]) {
            return emit_err(as_json, "office.io.write_failed", str("Cannot write plaintext: ", out_path));
        }
        emit_ok(as_json, str("Decrypted ", plain.len, " bytes -> ", out_path),
            str("{\"action\":\"decrypt\",\"algorithm\":\"aes-256-gcm\",\"plaintextBytes\":", plain.len, "}"));
        return 0;
    }
    if cmd == "sign" {
        if pos.len != base + 2 { return emit_err(as_json, "use.office.usage", "sign requires <file> --key-hex <64-hex-seed>"); }
        let key_hex = flag_val(argv, "--key-hex");
        if key_hex.len == 0 { return emit_err(as_json, "use.office.usage", "sign requires --key-hex"); }
        var raw: u8[>..] = [];
        if !os::read_file(pos[base + 1], raw) {
            return emit_err(as_json, "office.io.read_failed", str("Cannot read file: ", pos[base + 1]));
        }
        var receipt: u8[>..] = [];
        if !kcrypto::sign_audit_receipt_json(key_hex, pos[base + 1], raw[..], receipt) {
            return emit_err(as_json, "office.crypto.sign_failed", "Ed25519 signing failed (expect 64-hex-char 32-byte seed)");
        }
        if out_path.len > 0 { let _ = os::write_file(out_path, receipt[..]); }
        emit_ok(as_json, receipt[..], receipt[..]);
        return 0;
    }
    if cmd == "verify-sig" {
        if pos.len != base + 2 { return emit_err(as_json, "use.office.usage", "verify-sig requires <file> --pub-hex <hex> --sig-hex <hex>"); }
        let pub_hex = flag_val(argv, "--pub-hex");
        let sig_hex = flag_val(argv, "--sig-hex");
        if pub_hex.len == 0 || sig_hex.len == 0 {
            return emit_err(as_json, "use.office.usage", "verify-sig requires --pub-hex and --sig-hex");
        }
        var raw: u8[>..] = [];
        if !os::read_file(pos[base + 1], raw) {
            return emit_err(as_json, "office.io.read_failed", str("Cannot read file: ", pos[base + 1]));
        }
        let okv = kcrypto::ed25519_verify_hex(pub_hex, raw[..], sig_hex);
        if !okv {
            return emit_err(as_json, "office.crypto.sig_invalid", "Ed25519 signature verification failed");
        }
        emit_ok(as_json, "Ed25519 signature verified.", "{\"action\":\"verify-sig\",\"algorithm\":\"ed25519\",\"valid\":true}");
        return 0;
    }
    if cmd == "bench" {
        // 1. 100,000-cell sparse spreadsheet + 10,000 formula recalculations
        let t0 = clock_ns();
        var wb = formula::Workbook { .. };
        let s = formula::add_sheet(wb, "Scale100K");
        for r in 90000 {
            let _ = formula::set_cell_value(wb, s, r, 0, formula::val_num(r + 1));
        }
        for r in 10000 {
            let f = str("=A", r + 1, "*2+1");
            let _ = formula::set_cell_formula(wb, s, r, 1, f[..]);
        }
        let recalced = formula::recalculate_all(wb);
        let sheet_ms = (clock_ns() - t0) / 1000000;

        // 2. 500-page Writer layout pagination (20,000 blocks)
        let t1 = clock_ns();
        var blocks: layout::Block[>..] = [];
        for _ in 20000 { blocks.push(layout::Block { height: 24.0, .. }); }
        var lres = layout::LayoutResult { .. };
        let pm = layout::PageMetrics { width: 794.0, height: 1123.0, margin_top: 96.0, margin_bottom: 96.0, .. };
        let _ = layout::paginate(pm, blocks[..], 0, 1, lres);
        let pages = lres.pages.len;
        let page_ms = (clock_ns() - t1) / 1000000;

        // 3. 10,000-line Markdown parse
        let t2 = clock_ns();
        var md_src: u8[>..] = [];
        for i in 10000 {
            if i % 50 == 0 { md_src.append("## Section Heading\n"); }
            else { md_src.append("- Enterprise markdown benchmark bullet line.\n"); }
        }
        var mdoc = markdown::MdDocument { .. };
        let _ = markdown::parse(md_src[..], mdoc);
        let md_ms = (clock_ns() - t2) / 1000000;

        // 4. 10,000 O(1) virtual viewport culling queries on 100k-row grid
        let t3 = clock_ns();
        var vis_acc: i64 = 0;
        for q in 10000 {
            let sy = (q * 239) % (100000 * 24);
            let r0 = max(0, (sy / 24) - 2);
            let r1 = min(100000, ((sy + 720 + 23) / 24) + 2);
            if policy::virtual_row_bounds_ok(r0, r1 - r0, 100000) { vis_acc += r1 - r0; }
        }
        let vp_ms = (clock_ns() - t3) / 1000000;

        emit_ok(as_json,
            str("Benchmarks: sheet100k=", sheet_ms, "ms, pages500=", page_ms, "ms, md10k=", md_ms, "ms, vp10k=", vp_ms, "ms"),
            str("{\"spreadsheetMs\":", sheet_ms, ",\"spreadsheetCells\":", wb.cells.len,
                ",\"spreadsheetFormulas\":", recalced, ",\"paginationMs\":", page_ms,
                ",\"writerPages\":", pages, ",\"markdownMs\":", md_ms,
                ",\"markdownBlocks\":", mdoc.blocks.len, ",\"viewportMs\":", vp_ms,
                ",\"viewportSamples\":", vis_acc, "}"));
        return 0;
    }
    return emit_err(as_json, "use.office.usage", str("Unknown command: ", cmd));
}

fn main() {
    let rc = dispatch();
    if rc != 0 { exit(rc as i32); }
}
