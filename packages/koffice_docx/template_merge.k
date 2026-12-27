// Use the same document selection and run boundaries as literal replacement.
// Scan the resulting document without edits to report unresolved placeholders.
namespace ooxml_edit;
import std;
import json;
import koffice_opc;
import .text_edits;

fn merge_template(book: opc::Book&, data_json: const u8[:], out_replacements: i64&, result: u8[>..]&) -> const u8[:] {
    out_replacements = 0;
    result.clear();
    var changes = office_text::Changes { .. };
    let error = office_text::template_data(data_json,changes);
    if error.len > 0 { return error; }
    var staged = opc::Book { .. };
    opc::clone_book(book,staged);
    var matcher = office_text::Matcher { placeholders:true,.. };
    var parts: u8[>..] = [];
    let issue = transform_text(staged,"/",matcher,changes,parts,true);
    if issue.len > 0 { return template_error(issue); }
    var used: u8[>..] = [];
    office_text::write_template_keys(changes,true,used);
    changes.template_pool.clear();
    changes.template_entries.clear();
    var scan: u8[>..] = [];
    changes.limit = 1;
    let failure = transform_text(staged,"/",matcher,changes,scan,true);
    if failure.len > 0 { return template_error(failure); }
    out_replacements = changes.found;
    format(result,"{\"replacedCount\":",out_replacements,",\"usedKeys\":");
    result.append(used[..]);
    result.append(",\"unresolvedPlaceholders\":");
    office_text::write_template_keys(changes,false,result);
    format(result,",\"changedParts\":[",parts[..],"]}");
    if parts.len > 0 { opc::clone_book(staged,book); }
    return "";
}

fn template_error(issue: const u8[:]) -> const u8[:] {
    if issue == SHEET_TEXT_INVALID { return "use.office.template_spreadsheet_invalid"; }
    if issue == SHEET_SCOPE_LIMIT || issue == office_text::LIMIT { return office_text::DATA_LIMIT; }
    return issue;
}

fn replace_placeholder(book: opc::Book&, key: const u8[:], value: const u8[:], expected: i64,
                       first_part: u8[>..]&) -> const u8[:] {
    first_part.clear();
    let name = office_text::template_key(key);
    if name.len == 0 { return "use.office.template_placeholder_invalid"; }
    if !docx_search::valid_text(value) { return office_text::VALUE_INVALID; }
    var changes = office_text::Changes { .. };
    if !office_text::insert_template_value(changes,name,value) { return office_text::DATA_LIMIT; }
    var staged = opc::Book { .. };
    opc::clone_book(book,staged);
    var matcher = office_text::Matcher { placeholders:true,.. };
    var part: u8[>..] = [];
    let issue = transform_text(staged,"/",matcher,changes,part,false);
    if issue.len > 0 { return template_error(issue); }
    if changes.found == 0 { return "use.office.template_placeholder_missing"; }
    if expected != -1 && expected != 1 && expected != changes.found { return "use.office.template_placeholder_count"; }
    if part.len > 0 { opc::clone_book(staged,book); }
    first_part.append(part[..]);
    return "";
}

fn merge_template_result(book: opc::Book&, data_json: const u8[:], out_replacements: i64&, result: u8[>..]&) -> bool {
    return merge_template(book,data_json,out_replacements,result).len == 0;
}

fn merge_template_json(book: opc::Book&, data_json: const u8[:], out_replacements: i64&) -> bool {
    var details: u8[>..] = [];
    return merge_template_result(book,data_json,out_replacements,details);
}
