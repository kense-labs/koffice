// Both CLI and MCP searches exercise the same bounded text matcher as writes.
namespace office_cli;
import .office_input;

fn text_error(as_json: bool, error: const u8[:], path: const u8[:], needle: const u8[:],
              c: const office_text::Changes&) -> i64 {
    var details: u8[>..] = [];
    if error == "use.office.text_occurrence_missing" {
        format(details,"{\"matches\":",c.found,",\"occurrence\":",c.occurrence,"}");
    } else if error == "use.office.text_occurrence_ambiguous" {
        format(details,"{\"sharedUses\":",c.shared_uses,",\"occurrence\":",c.occurrence,"}");
    } else if error == "use.office.text_occurrence_invalid" {
        format(details,"{\"occurrence\":",c.occurrence,"}");
    } else if error == "use.office.node_not_found" || error == "use.office.text_scope_unsupported" {
        details.append("{\"path\":");
        json::format_string(details,path);
        details.push('}');
    } else if error == "use.office.text_find_invalid" {
        format(details,"{\"findBytes\":",needle.len,"}");
    } else if error == "use.office.spreadsheet_cell_reference_invalid" {
        details.append("{\"reference\":");
        json::format_string(details,path[rfind(path,"/")+1..]);
        details.push('}');
    } else { details.append("{}"); }
    return emit_err(as_json,error,"Check the document path, search expression and requested occurrence",details[..]);
}

fn cmd_find(file: const u8[:], target: const u8[:], needle: const u8[:], limit: i64, as_json: bool, pattern: bool) -> i64 {
    if limit < 1 || limit > 200 { return emit_err(as_json,"use.cli.invalid_usage","--limit must be from 1 through 200"); }
    var result: u8[>..] = [];
    var total = 0;
    var reason: const u8[:] = "";
    let is_pdf = is_pdf_path(file);
    if is_pdf || is_markdown_path(file) {
        var raw: u8[>..] = [];
        let issue = read_input(file,TEXT_DOCUMENT_LIMIT,raw);
        if issue == INPUT_TOO_LARGE { return emit_err(as_json,issue,"Document exceeds 128 MiB"); }
        if issue.len > 0 { return emit_err(as_json,"use.office.file_not_found","Cannot read document"); }
        reason = search_source(raw[..],is_pdf,target,needle,limit,pattern,result,total);
        if reason == "use.office.pdf_invalid" { return emit_err(as_json,reason,"Invalid PDF or unsupported text encoding"); }
        if reason == "use.office.markdown_invalid" { return emit_err(as_json,reason,"Markdown must be UTF-8 without NUL bytes"); }
    } else {
        var book = opc::Book { .. };
        var size = 0;
        var digest: u8[>..] = [];
        let package_issue = open_book(file,book,size,digest);
        if package_issue.len > 0 { return emit_err(as_json,package_issue,office_input_message(package_issue)); }
        reason = ooxml_edit::search_document(book,target,needle,limit,pattern,result,total);
    }
    if reason.len > 0 {
        var info = office_text::Changes { .. };
        return text_error(as_json,reason,target,needle,info);
    }
    var data = str("{\"operation\":\"find-text\",\"path\":");
    json::format_string(data,target);
    format(data,",\"matches\":",total,",\"truncated\":",total > limit,",\"result\":",result[..],"}");
    emit_ok(as_json,str("Found ",total," match(es)."),data[..]);
    return 0;
}

// Markdown offsets refer to the original bytes. PDF offsets are local to the
// extracted page text, in the same coordinates as pdf::search_window.
fn search_source(raw: u8[:], is_pdf: bool, scope: const u8[:], needle: const u8[:],
                 limit: i64, pattern: bool, result: u8[>..]&, total: i64&) -> const u8[:] {
    var c = office_text::Changes { limit:limit,include_offsets:true,.. };
    var m,error = office_text::prepare(c,needle,"",pattern);
    if error.len > 0 { return error; }
    if is_pdf {
        var doc = pdf::PdfDocument { .. };
        if !pdf::open_bytes(raw,doc) || !unicode::valid_utf8(doc.text_pool[..]) { return "use.office.pdf_invalid"; }
        var first = 0;
        var end = doc.pages.len;
        if scope != "/" {
            let n = ooxml::parse_one_based_index(scope,"/page[");
            if n < 1 || n > end || scope != str("/page[",n,"]")[..] { return "use.office.node_not_found"; }
            first = n-1;
            end = n;
        }
        for pi in first..end {
            let page = doc.pages[pi];
            c.page_index = pi;
            let part = str("page[",pi+1,"]");
            let issue = office_text::scan(m,c,part[..],doc.text_pool[page.text_off..page.text_off+page.text_len]);
            if issue.len > 0 { return issue; }
        }
    } else {
        let valid,_ = markdown::validate_markdown_bytes(raw);
        if !valid { return "use.office.markdown_invalid"; }
        if scope != "/" { return "use.office.node_not_found"; }
        let issue = office_text::scan(m,c,"",raw);
        if issue.len > 0 { return issue; }
    }
    total = c.found;
    office_text::search_result(c,scope,pattern,result);
    return "";
}

fn cmd_replace(file: const u8[:], target: const u8[:], argv: const u8[:][:], output: const u8[:], as_json: bool) -> i64 {
    if !has_flag(argv,"--find") || !has_flag(argv,"--replace") {
        return emit_err(as_json,"use.cli.invalid_usage","Use --find and --replace together");
    }
    var c = office_text::Changes { .. };
    for i in (argv.len/2) {
        let name = argv[2*i];
        if name == "find" || name == "replace" || name == "regex" || name == "output" || name == "json" { continue; }
        if name != "occurrence" { return emit_err(as_json,"use.cli.invalid_usage",str("Cannot combine --",name," and --find")); }
        let n,ok = parse_int(argv[2*i+1]);
        if !ok || n < 0 { return emit_err(as_json,"use.cli.invalid_usage","Invalid --occurrence"); }
        c.occurrence = n;
        if n == 0 { return text_error(as_json,"use.office.text_occurrence_invalid",target,"",c); }
    }
    let needle = flag_val(argv,"--find");
    let pattern = has_flag(argv,"--regex");
    var m,error = office_text::prepare(c,needle,flag_val(argv,"--replace"),pattern);
    if error.len > 0 { return text_error(as_json,error,target,needle,c); }
    var book = opc::Book { .. };
    var size = 0;
    var digest: u8[>..] = [];
    var original: u8[>..] = [];
    let package_issue = read_package(file,book,original,output);
    if package_issue.len > 0 { return emit_err(as_json,package_issue,office_input_message(package_issue)); }
    var parts: u8[>..] = [];
    let issue = ooxml_edit::transform_text(book,target,m,c,parts,true);
    if issue.len > 0 { return text_error(as_json,issue,target,needle,c); }
    let matches = if c.occurrence > 0 { 1 } else { c.found };
    let edited = parts.len > 0;
    let dest = if output.len > 0 { output } else { file };
    if !persist_edit(book,file,dest,original[..],edited,size,digest) {
        return emit_err(as_json,"use.office.package_save_failed","Failed to save document");
    }
    var path: u8[>..] = [];
    json::format_string(path,target);
    var data = str("{\"operation\":\"replace-text\",\"changed\":",edited,",\"path\":",path[..],
                   ",\"matches\":",matches,",\"result\":");
    office_receipt::text_receipt(data,target,pattern,c,parts[..]);
    format(data,",\"kind\":\"",opc::kind_name(opc::detect_kind(book)),"\",\"outputPath\":");
    json::format_string(data,dest);
    format(data,",\"inPlace\":",edit_in_place(file,dest),",\"revision\":{\"archiveBytes\":",size,",\"sha256\":\"",digest[..],"\"}}");
    emit_ok(as_json,str("Matched ",matches," occurrence(s)"),data[..]);
    return 0;
}
