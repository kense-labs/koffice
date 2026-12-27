// Adapt canonical kcli options to a worksheet validation edit.
namespace office_cli;
import .office_input;

fn validation_option(name: const u8[:]) -> bool {
    return name == "range" || name == "validation-type" || name == "operator" || name == "formula1" || name == "formula2" ||
           name == "allow-blank" || name == "show-input" || name == "show-error" || name == "in-cell-dropdown" ||
           name == "prompt-title" || name == "prompt" || name == "error-title" || name == "error-message" || name == "error-style";
}

fn validation_token(name: const u8[:], value: const u8[:]) -> const u8[:] {
    let lower = formula::lower_ascii(value);
    var key: u8[>..] = [];
    for ch in lower { if ch != '-' && ch != '_' { key.push(ch); } }
    let k = key[..];
    if name == "validation-type" {
        if k == "list" { return "list"; }
        if k == "whole" || k == "integer" { return "whole"; }
        if k == "decimal" || k == "number" { return "decimal"; }
        if k == "date" { return "date"; }
        if k == "time" { return "time"; }
        if k == "textlength" || k == "length" { return "textLength"; }
        if k == "custom" || k == "formula" { return "custom"; }
    } else if name == "operator" {
        if k == "between" { return "between"; }
        if k == "notbetween" { return "notBetween"; }
        if k == "equal" || k == "eq" { return "equal"; }
        if k == "notequal" || k == "ne" { return "notEqual"; }
        if k == "greaterthan" || k == "gt" { return "greaterThan"; }
        if k == "greaterthanorequal" || k == "gte" { return "greaterThanOrEqual"; }
        if k == "lessthan" || k == "lt" { return "lessThan"; }
        if k == "lessthanorequal" || k == "lte" { return "lessThanOrEqual"; }
    } else if name == "error-style" {
        if k == "stop" { return "stop"; }
        if k == "warning" || k == "warn" { return "warning"; }
        if k == "information" || k == "info" { return "information"; }
    }
    return "";
}

fn validation_optional(value: const u8[:], out: u8[>..]&) {
    out.clear();
    if formula::lower_ascii(value)[..] != "none" { out.append(value); }
}

fn patch_validation(argv: const u8[:][:], add: bool, rule: ooxml::ValidationRule&) -> const u8[:] {
    var ranges = false;
    var changed = false;
    var supplied = false;
    for i in (argv.len/2) {
        let name = argv[i*2];
        let value = argv[i*2+1];
        if name == "output" || name == "type" { continue; }
        if !validation_option(name) { return "Expected only data validation options"; }
        supplied = true;
        if name == "range" {
            if trim(value).len == 0 { return "--range cannot be empty"; }
            if !ranges { rule.refs.clear(); }
            else { rule.refs.push(' '); }
            rule.refs.append(value);
            ranges = true;
        } else if name == "validation-type" || name == "operator" || name == "error-style" {
            if !add && name == "operator" && (value.len == 0 || formula::lower_ascii(value)[..] == "none") {
                rule.op.clear();
                continue;
            }
            let token = validation_token(name,value);
            if token.len == 0 { return "Unsupported validation type, operator or error style"; }
            if name == "validation-type" {
                changed = rule.kind[..] != token;
                rule.kind.clear();
                rule.kind.append(token);
            } else if name == "operator" {
                rule.op.clear();
                rule.op.append(token);
            } else {
                rule.style.clear();
                rule.style.append(token);
            }
        } else if name == "formula1" {
            rule.first.clear();
            rule.first.append(value);
        } else if name == "formula2" { validation_optional(value,rule.second); }
        else if name == "prompt-title" { validation_optional(value,rule.prompt_title); }
        else if name == "prompt" { validation_optional(value,rule.prompt); }
        else if name == "error-title" { validation_optional(value,rule.error_title); }
        else if name == "error-message" { validation_optional(value,rule.message); }
        else {
            let v = formula::lower_ascii(value);
            if v[..] != "true" && v[..] != "false" { return "Validation switches require true or false"; }
            let state = v[..] == "true";
            if name == "allow-blank" { rule.blank = state; }
            else if name == "show-input" { rule.input = state; }
            else if name == "show-error" { rule.alert = state; }
            else { rule.dropdown = state; }
        }
    }
    if add && (rule.kind.len == 0 || !ranges || !has_flag(argv,"--formula1")) {
        return "Data validation requires --validation-type, --range and --formula1";
    }
    if !supplied { return "Specify a data validation option"; }
    let simple = changed && (rule.kind[..] == "list" || rule.kind[..] == "custom");
    if simple && !has_flag(argv,"--operator") { rule.op.clear(); }
    if !has_flag(argv,"--formula2") && (simple || (has_flag(argv,"--operator") && rule.op[..] != "between" && rule.op[..] != "notBetween")) {
        rule.second.clear();
    }
    if changed && rule.kind[..] != "list" && !has_flag(argv,"--in-cell-dropdown") { rule.dropdown = true; }
    return "";
}

fn cmd_validation(cmd: const u8[:], file: const u8[:], target: const u8[:], argv: const u8[:][:],
                  output: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var size = 0;
    var digest: u8[>..] = [];
    let package_issue = open_book(file,book,size,digest, output);
    if package_issue.len > 0 { return emit_err(as_json,package_issue,office_input_message(package_issue)); }
    var edit = xlsx_ops::ValidationEdit { .. };
    var rule = ooxml::ValidationRule { .. };
    let issue = xlsx_ops::open_validation(book,target,cmd == "add",edit,rule);
    if issue.len > 0 { return emit_err(as_json,issue,"Cannot open worksheet validation"); }
    if cmd != "remove" {
        let error = patch_validation(argv,cmd == "add",rule);
        if error.len > 0 { return emit_err(as_json,"use.cli.invalid_usage",error); }
    }
    let error = xlsx_ops::save_validation(book,edit,rule,cmd == "remove");
    if error == xlsx_ops::VALIDATION_OVERLAP {
        let details = str("{\"requested\":\"",ooxml::rect_ref(edit.requested)[..],"\",\"existing\":\"",ooxml::rect_ref(edit.existing)[..],"\"}");
        return emit_err(as_json,error,"Choose non-overlapping validation ranges",details[..]);
    }
    if error.len > 0 { return emit_err(as_json,error,"Cannot apply worksheet validation"); }
    let path = str("/",edit.sheet[..],"/dataValidation[",edit.index,"]");
    var node: u8[>..] = [];
    if cmd != "remove" { ooxml::validation_node(edit.sheet[..],edit.index,rule,node); }
    return save_worksheet_rule(book,cmd,"data-validation",file,target,path[..],node[..],output,as_json);
}
