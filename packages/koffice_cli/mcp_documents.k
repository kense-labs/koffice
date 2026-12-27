namespace office_cli;
import koffice_session.file_output;
import std;
import path;
import koffice_formula;
import .preview_png;
import .office_input;
import json;
import koffice_docx;
import koffice_opc;
import koffice_pdf;
import koffice_markdown;

fn mcp_validate(id: const u8[:], file: const u8[:]) {
    var raw: u8[>..] = [];
    let package = !is_pdf_path(file) && !is_markdown_path(file);
    let read = read_input(file,if package { opc::MAX_FILE } else { TEXT_DOCUMENT_LIMIT },raw);
    if read == INPUT_TOO_LARGE { mcp_error(id,if package { "use.office.package_invalid" } else { read }); return; }
    if read.len > 0 {
        session_failure(id,if package { "use.office.package_open_failed" } else { "use.office.file_not_found" },"Cannot read the requested document");
        return;
    }
    let digest = sha256_hex(raw[..]);
    var result = str("{\"valid\":true,\"path\":");
    json::format_string(result,file_output::resolved_output_path(file)[..]);
    // Existing KOffice validation clients use contentSha256 for the file bytes.
    format(result,",\"contentSha256\":\"",digest[..],"\",\"revision\":{\"archiveBytes\":",raw.len,",\"sha256\":\"",digest[..],"\"}");
    if is_pdf_path(file) {
        var pdf_doc = pdf::PdfDocument { .. };
        if !pdf::open_bytes(raw[..],pdf_doc) { mcp_error(id,"use.office.pdf_invalid"); return; }
        format(result,",\"kind\":\"pdf\",\"pages\":",pdf_doc.pages.len,"}");
    } else if is_markdown_path(file) {
        var doc = markdown::MdDocument { .. };
        if !markdown::parse(raw[..],doc) { mcp_error(id,"use.office.markdown_invalid"); return; }
        format(result,",\"kind\":\"markdown\",\"lines\":",doc.stats.line_count,"}");
    } else {
        var book = opc::Book { .. };
        let issue = office_open(file,raw[..],book);
        if issue.len > 0 { session_failure(id,issue,office_input_message(issue)); return; }
        let kind = opc::detect_kind(book);
        format(result,",\"kind\":\"",opc::kind_name(kind),"\",\"parts\":",book.parts.len,
               ",\"packageSha256\":\"",office_dump::fingerprint(book)[..],"\"}");
    }
    mcp_reply_tool(id,false,result[..]);
}

fn mcp_view_options(args: json::Node?) -> const u8[:] {
    let mode = office_dump::string(args,"view");
    if (json::member(args,"timeoutMs") || json::member(args,"output")) && mode != "screenshot" {
        return "Use output and timeoutMs only for screenshot views.";
    }
    if json::member(args,"issueType") && mode != "issues" { return "Use issueType only for issues views."; }
    if json::member(args,"limit") && mode != "issues" && mode != "annotated" {
        return "Use limit only for annotated or issues views.";
    }
    return "";
}

fn mcp_view_error(id: const u8[:], code: const u8[:], args: json::Node?) {
    let details = view_error_details(code,json_opt_i64(json::member(args,"limit"),200),office_dump::string(args,"issueType"));
    let message = if code == "use.office.issue_limit_invalid" || code == "use.office.annotated_limit_invalid" {
        "Choose a view limit between 1 and 1000."
    } else if code == "use.office.screenshot_timeout_invalid" { "Choose a screenshot timeout between 1 and 120000 ms." }
    else if code == "use.office.screenshot_output_invalid" { "Provide a local output filename ending in .png." }
    else if code == "use.office.screenshot_output_exists" { "Choose a new screenshot output path." }
    else { "Cannot render the requested view." };
    session_failure(id,code,message,details[..]);
}

fn mcp_view(book: const opc::Book&, args: json::Node?, mode: const u8[:], result: u8[>..]&, legacy: bool = false) -> const u8[:] {
    if mode == "screenshot" {
        let target = office_dump::string(args,"output");
        if formula::lower_ascii(path::ext(target))[..] != ".png" { return "use.office.screenshot_output_invalid"; }
        let timeout = json_opt_i64(json::member(args,"timeoutMs"),30000);
        if timeout < 1 || timeout > 120000 { return "use.office.screenshot_timeout_invalid"; }
        if stat_kind(target,false) != 0 { return "use.office.screenshot_output_exists"; }
        var reason: u8[>..] = [];
        return capture_preview_data(book,target,timeout,result,reason);
    }
    let limit = json_opt_i64(json::member(args,"limit"),200);
    var human: u8[>..] = [];
    if mode == "issues" { return ooxml_issues::issue_report(book,office_dump::string(args,"issueType"),limit,result,human); }
    if mode == "annotated" { return ooxml::annotated_report(book,limit,result,human); }
    if mode == "html" || mode == "svg" { return ooxml::render_document(book,mode,"",human,result); }
    if mode == "text" || mode == "outline" || mode == "stats" {
        if !ooxml::semantic_view(book,mode,result,human,legacy && mode == "text") { return "use.office.view_failed"; }
        return "";
    }
    return "use.office.view_invalid";
}

fn mcp_save(id: const u8[:], args: json::Node?, slot: SessionSlot&, bytes: const u8[:]) {
    let output,supplied = json::as_string(json::member(args,"output"));
    let overwrite = office_dump::flag(args,"overwrite");
    if supplied && (output.len == 0 || output.len > 1024) { mcp_parameters(id,"office_save"); return; }
    let target = if supplied { file_output::resolved_output_path(output) } else { str(slot.path[..]) };
    let dest = target[..];
    if dest.len > 1024 { mcp_parameters(id,"office_save"); return; }
    if office_kind(dest) != slot.kind {
        session_failure(id,"use.office.package_kind_mismatch","Choose an output with the original document extension");
        return;
    }
    let existing = stat_kind(dest,false);
    if existing != 0 && (existing != 1 || (supplied && !overwrite)) {
        session_failure(id,"use.office.package_exists","Destination already exists","{}","","Choose a new output path or explicitly allow overwrite.");
        return;
    }
    // Overwrite authorizes replacing another destination. It must never bypass
    // the source revision check, even when output aliases the session path.
    let same = !supplied || file_output::same_file_path(slot.path[..],dest);
    if same && !revision_matches(id,slot) { return; }
    if (!same || slot.dirty) && !write_file_atomic(dest,bytes) {
        session_failure(id,"use.office.package_save_failed","Cannot save the Office package");
        return;
    }
    if supplied { slot.path.clear(); slot.path.append(dest); }
    slot.dirty = false;
    slot.archive_bytes = bytes.len;
    slot.archive_sha.clear();
    slot.archive_sha.append(sha256_hex(bytes)[..]);
    var out = str("{\"session\":");
    json::format_string(out,slot.id[..]);
    format(out,",\"saved\":true,\"document\":",session_json(slot)[..],"}");
    mcp_reply_tool(id,false,out[..]);
}
