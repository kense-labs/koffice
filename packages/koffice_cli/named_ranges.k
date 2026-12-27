// Convert kcli's canonical options to a partial edit of one workbook name.
namespace office_cli;
import .office_input;

fn named_request(cmd: const u8[:], path: const u8[:], kind: const u8[:]) -> bool {
    if cmd != "add" { return ooxml::named_target(path); }
    return ooxml::sheet_equal(kind,"named-range") || ooxml::sheet_equal(kind,"namedrange") ||
           ooxml::sheet_equal(kind,"defined-name") || ooxml::sheet_equal(kind,"definedname");
}

fn named_args(argv: const u8[:][:], add: bool, parent: const u8[:], patch: xlsx_ops::NamedPatch&) -> const u8[:] {
    var supplied = false;
    for i in (argv.len/2) {
        let key = argv[2*i];
        let value = argv[2*i+1];
        if key == "output" || (add && key == "type") { continue; }
        if key == "name" { patch.name.append(value); }
        else if key == "ref" { patch.reference.append(value); }
        else if key == "scope" {
            if value.len == 0 || ooxml::sheet_equal(value,"worksheet:") { return "Expected a workbook or worksheet scope"; }
            patch.scope.append(value);
        } else if key == "comment" {
            patch.replace_comment = true;
            if !ooxml::sheet_equal(value,"none") { patch.comment.append(value); }
        } else if key == "volatile" {
            if ooxml::sheet_equal(value,"true") { patch.volatile = 1; }
            else if ooxml::sheet_equal(value,"false") { patch.volatile = 0; }
            else { return "--volatile requires true or false"; }
        } else { return "Expected only named-range options"; }
        supplied = true;
    }
    if add && (patch.name.len == 0 || patch.reference.len == 0) { return "Named ranges require --name and --ref"; }
    if !supplied { return "Specify a named-range option"; }
    if add && patch.scope.len == 0 {
        var scope = parent;
        while starts_with(scope,"/") { scope = scope[1..]; }
        while ends_with(scope,"/") { scope = scope[..scope.len-1]; }
        if scope.len > 0 && !ooxml::sheet_equal(scope,"workbook") && !ooxml::named_target(scope) {
            patch.scope.append(scope);
        }
    }
    return "";
}

fn named_error(as_json: bool, code: const u8[:], path: const u8[:], selected: const ooxml::NamedSelector&,
               patch: const xlsx_ops::NamedPatch&, value: const ooxml::NamedValue&) -> i64 {
    var details: u8[>..] = [];
    var message: const u8[:] = "Cannot process workbook name";
    if code == ooxml::NAME_AMBIGUOUS {
        message = "Select a name with [@name=NAME][@scope=workbook] or [@scope=SheetName]";
        format(details,"{\"matches\":",selected.matches,",\"name\":");
        json::format_string(details,selected.name[..]);
        details.push('}');
    } else if code == ooxml::NAME_MISSING {
        message = "Workbook name not found";
        details.append("{\"path\":");
        json::format_string(details,path);
        details.push('}');
    } else if code == xlsx_ops::NAME_BAD_SCOPE {
        message = "Worksheet scope does not exist";
        details.append("{\"scope\":");
        json::format_string(details,patch.scope[..]);
        details.push('}');
    } else if code == ooxml::NAME_DUPLICATE || code == ooxml::NAME_RESERVED || code == xlsx_ops::NAME_BAD_NAME {
        message = if code == ooxml::NAME_DUPLICATE { "Name already exists in that scope" }
                  else if code == ooxml::NAME_RESERVED { "This name belongs to an Office feature" }
                  else { "Expected a valid name other than an A1 or R1C1 reference" };
        details.append("{\"name\":");
        json::format_string(details,value.name[..]);
        if code == ooxml::NAME_DUPLICATE {
            details.append(",\"scope\":");
            json::format_string(details,value.scope[..]);
        }
        details.push('}');
    } else if code == ooxml::NAME_REF_INVALID {
        message = "Use an expression without a leading = or a range qualified by an existing sheet";
        let ref = value.reference[..];
        let split_at = find(ref,"!");
        if split_at >= 0 || !ooxml::valid_named_text(ref,true) {
            details.append("{\"ref\":");
            json::format_string(details,ref);
            if split_at >= 0 && ooxml::valid_named_text(ref,true) {
                details.append(",\"sheet\":");
                json::format_string(details,xlsx_ops::named_qualifier(ref[..split_at])[..]);
            }
            details.push('}');
        }
    } else if code == ooxml::NAME_UNKNOWN { message = "Cannot preserve unknown defined-name content"; }
    if details.len == 0 { details.append("{}"); }
    return emit_err(as_json,code,message,details[..]);
}

fn cmd_named_range(cmd: const u8[:], file: const u8[:], path: const u8[:], argv: const u8[:][:],
                   output: const u8[:], as_json: bool) -> i64 {
    var patch = xlsx_ops::NamedPatch { .. };
    if cmd == "add" || cmd == "set" {
        let issue = named_args(argv,cmd == "add",path,patch);
        if issue.len > 0 { return emit_err(as_json,"use.cli.invalid_usage",issue,"{}"); }
    }
    var book = opc::Book { .. };
    var size = 0;
    var digest: u8[>..] = [];
    let package_issue = open_book(file,book,size,digest, output);
    if package_issue.len > 0 { return emit_err(as_json,package_issue,office_input_message(package_issue)); }
    var selected = ooxml::NamedSelector { .. };
    var value = ooxml::NamedValue { .. };
    var node: u8[>..] = [];
    let action = if cmd == "add" { xlsx_ops::NAME_ADD } else if cmd == "set" { xlsx_ops::NAME_SET } else { xlsx_ops::NAME_REMOVE };
    let error = xlsx_ops::edit_named_range(book,action,path,patch,selected,value);
    if error.len > 0 { return named_error(as_json,error,path,selected,patch,value); }
    if cmd == "remove" { return save_worksheet_rule(book,cmd,"named-range",file,path,path,"",output,as_json); }
    let canonical = ooxml::named_path(value.name[..],value.scope[..]);
    ooxml::named_node(value,node);
    return save_worksheet_rule(book,cmd,"named-range",file,path,canonical[..],node[..],output,as_json);
}
