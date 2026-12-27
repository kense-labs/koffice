// A snapshot opened for a set operation is used for validation and
// identity only. The incoming rule replaces its optional fields too.
namespace office_batch;
import std;
import json;
import koffice_docx;
import koffice_opc;
import koffice_xlsx;

fn table_rule(book: opc::Book&, parent: const u8[:], data: json::Node?, add: bool, remove: bool,
              path: u8[>..]&) -> const u8[:] {
    var old = ooxml::Table { .. };
    var previous = ooxml::AutoFilter { .. };
    var edit = xlsx_ops::TableEdit { .. };
    let issue = xlsx_ops::open_table(book,parent,add,edit,old,previous);
    if issue.len > 0 { return issue; }
    format(path,"/",edit.sheet[..],"/table[",edit.index,"]");
    if remove { return xlsx_ops::save_table(book,edit,old,previous,true); }
    var table = ooxml::Table { .. };
    var filter = ooxml::AutoFilter { .. };
    if !office_dump::decode_table(data,table,filter) { return office_dump::INVALID; }
    return xlsx_ops::save_table(book,edit,table,filter,false);
}

fn filter_rule(book: opc::Book&, parent: const u8[:], data: json::Node?, add: bool, remove: bool,
               path: u8[>..]&) -> const u8[:] {
    var previous = ooxml::AutoFilter { .. };
    var sheet: u8[>..] = [];
    let error = xlsx_ops::open_filter(book,parent,add,sheet,previous);
    if error.len > 0 { return error; }
    format(path,"/",sheet[..],"/autofilter");
    if remove { return xlsx_ops::write_filter(book,sheet[..],"remove",previous); }
    var filter = ooxml::AutoFilter { .. };
    filter.refs.append(office_dump::string(data,"range"));
    if !office_dump::decode_filters(json::member(data,"columns"),filter) { return office_dump::INVALID; }
    return xlsx_ops::write_filter(book,sheet[..],if add { "add" } else { "set" },filter);
}

fn conditional_rule(book: opc::Book&, parent: const u8[:], data: json::Node?, add: bool, remove: bool,
                    path: u8[>..]&, portable_xml: bool = true) -> const u8[:] {
    var edit = xlsx_ops::ConditionalEdit { .. };
    var old = ooxml::ConditionalRule { .. };
    let issue = xlsx_ops::open_conditional(book,parent,add,edit,old,portable_xml && !remove);
    if issue.len > 0 { return issue; }
    format(path,"/",edit.sheet[..],"/cf[",edit.index,"]");
    if remove { return xlsx_ops::save_conditional(book,edit,old,true); }
    var rule = ooxml::ConditionalRule { .. };
    if !office_dump::decode_conditional(data,rule) { return office_dump::INVALID; }
    return xlsx_ops::save_conditional(book,edit,rule,false);
}

fn validation_rule(book: opc::Book&, parent: const u8[:], data: json::Node?, add: bool, remove: bool,
                   path: u8[>..]&) -> const u8[:] {
    var edit = xlsx_ops::ValidationEdit { .. };
    var old = ooxml::ValidationRule { .. };
    let issue = xlsx_ops::open_validation(book,parent,add,edit,old);
    if issue.len > 0 { return issue; }
    format(path,"/",edit.sheet[..],"/dataValidation[",edit.index,"]");
    if remove { return xlsx_ops::save_validation(book,edit,old,true); }
    var rule = ooxml::ValidationRule { .. };
    rule.style.append("stop");
    if !office_dump::decode_validation(data,rule) { return office_dump::INVALID; }
    return xlsx_ops::save_validation(book,edit,rule,false);
}

fn named_rule(book: opc::Book&, parent: const u8[:], data: json::Node?, mode: i64, path: u8[>..]&) -> const u8[:] {
    var patch = xlsx_ops::NamedPatch { .. };
    var value = ooxml::NamedValue { .. };
    var selected = ooxml::NamedSelector { .. };
    if mode != xlsx_ops::NAME_REMOVE {
        patch.name.append(office_dump::string(data,"name"));
        patch.reference.append(office_dump::string(data,"ref"));
        if patch.name.len == 0 { return xlsx_ops::NAME_BAD_NAME; }
        if patch.reference.len == 0 { return ooxml::NAME_REF_INVALID; }
        patch.scope.append(office_dump::string(data,"scope"));
        if !json::member(data,"scope") { patch.scope.append("workbook"); }
        patch.comment.append(office_dump::string(data,"comment"));
        patch.replace_comment = true;
        patch.volatile = if office_dump::flag(data,"volatile") { 1 } else { 0 };
    }
    let issue = xlsx_ops::edit_named_range(book,mode,parent,patch,selected,value);
    if issue.len > 0 { return issue; }
    path.append(ooxml::named_path(value.name[..],value.scope[..])[..]);
    return "";
}
