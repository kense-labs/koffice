namespace office_cli;
import std;
import path;
import koffice_opc;
import koffice_docx;
import koffice_formula;
import .transport;

fn office_read(file_path: const u8[:], raw: u8[>..]&, refresh: bool = false) -> const u8[:] {
    let issue = read_input(file_path,opc::MAX_FILE,raw);
    if issue == INPUT_TOO_LARGE { return "use.office.package_too_large"; }
    if issue.len == 0 { return ""; }
    return if refresh { "use.office.watch_source_unavailable" } else { "use.office.package_open_failed" };
}

fn office_kind(file_path: const u8[:]) -> i64 {
    return opc::kind_for_path(formula::lower_ascii(path::ext(file_path))[..]);
}

fn read_package(file: const u8[:], book: opc::Book&, raw: u8[>..]&, output: const u8[:] = "",
                inspect: const u8[:] = "") -> const u8[:] {
    let issue = office_read(file,raw);
    if issue.len > 0 {
        if issue == "use.office.package_too_large" || stat_kind(file,true) > 1 { return "use.office.package_invalid"; }
        return issue;
    }
    let invalid = office_open(file,raw[..],book,inspect);
    if invalid.len > 0 { return invalid; }
    if output.len > 0 && office_kind(output) != opc::detect_kind(book) { return "use.office.package_kind_mismatch"; }
    return "";
}

fn open_book(file: const u8[:], book: opc::Book&, size: i64&, digest: u8[>..]&, output: const u8[:] = "") -> const u8[:] {
    var raw: u8[>..] = [];
    let issue = read_package(file,book,raw,output);
    if issue.len > 0 { return issue; }
    size = raw.len;
    digest.clear();
    digest.append(sha256_hex(raw[..])[..]);
    return "";
}

// Separate archive checks from opening the live source. Unchanged watch revisions
// can keep using the previous parsed snapshot without inflating the package again.
fn office_open(file_path: const u8[:], raw: const u8[:], book: opc::Book&, inspect: const u8[:] = "") -> const u8[:] {
    if !opc::open_archive(raw,book,opc::MAX_FILE,opc::MAX_INFLATED) { return "use.office.package_invalid"; }
    let kind = opc::detect_kind(book);
    if kind == opc::KIND_UNKNOWN { return "use.office.package_kind_unknown"; }
    if (kind != opc::KIND_SPREADSHEET && opc::index(book,"xl/workbook.xml") >= 0) ||
       (kind != opc::KIND_PRESENTATION && opc::index(book,"ppt/presentation.xml") >= 0) {
        return "use.office.package_kind_ambiguous";
    }
    if kind != office_kind(file_path) {
        return "use.office.package_kind_mismatch";
    }
    if opc::index(book,"[Content_Types].xml") < 0 || opc::index(book,"_rels/.rels") < 0 {
        return "use.office.package_part_missing";
    }
    let main = if kind == opc::KIND_WORD { "word/document.xml" }
               else if kind == opc::KIND_SPREADSHEET { "xl/workbook.xml" } else { "ppt/presentation.xml" };
    let inspected = if inspect.len > 0 { opc::index(book,inspect) } else { -1 };
    let issue = ooxml_edit::main_xml_error(kind,opc::read(book,main),inspected == opc::index(book,main));
    if issue.len > 0 { return issue; }
    if !opc::check_xml_parts(book,inspected) { return "use.office.xml_invalid"; }
    return "";
}

fn office_input_message(code: const u8[:]) -> const u8[:] {
    if code == "use.office.package_open_failed" { return "Cannot read the Office document"; }
    if code == "use.office.watch_source_unavailable" { return "The watched file is unavailable"; }
    if code == "use.office.package_too_large" { return "The document exceeds the package size limit"; }
    if code == "use.office.package_kind_mismatch" { return "File extension does not match the Office document type"; }
    if code == "use.office.package_kind_unknown" { return "No supported Office document part was found"; }
    if code == "use.office.package_kind_ambiguous" { return "Multiple Office document types were found in the same package"; }
    if code == "use.office.package_part_missing" { return "The package lacks content types or root relationships"; }
    if code == "use.office.xml_namespace_invalid" { return "An XML prefix has no namespace declaration"; }
    if code == "use.office.word_xml_invalid" || code == "use.office.spreadsheet_xml_invalid" ||
       code == "use.office.presentation_xml_invalid" { return "Unexpected XML root or namespace in the main document part"; }
    if code == "use.office.xml_doctype_forbidden" { return "Office XML cannot contain a DOCTYPE declaration"; }
    if code == "use.office.xml_invalid" { return "The Office document contains invalid XML"; }
    if code == "use.office.package_invalid" { return "Invalid Office package"; }
    return "Cannot render the Office preview";
}
