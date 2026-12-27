// A hyperlink can be added to an owner or edited at its canonical node.
namespace office_cli;
import .office_input;

fn hyperlink_request(cmd: const u8[:], target: const u8[:], kind: const u8[:], argv: const u8[:][:]) -> bool {
    if cmd == "add" && (kind == "link" || kind == "hyperlink") { return true; }
    if cmd == "remove" {
        let segment = target[rfind(target,"/")+1..];
        return segment == "hyperlink" || ooxml::parse_one_based_index(segment,"hyperlink[") > 0;
    }
    return has_flag(argv,"--url") || has_flag(argv,"--link") || has_flag(argv,"--location") ||
           has_flag(argv,"--display") || has_flag(argv,"--tooltip");
}

fn hyperlink_arguments(argv: const u8[:][:], add: bool, link: ooxml::Hyperlink&) -> const u8[:] {
    for i in (argv.len/2) {
        let key = argv[2*i];
        let value = argv[2*i+1];
        if key == "type" || key == "output" { continue; }
        if key == "url" || key == "link" || key == "location" {
            if link.target.len > 0 { return "Use exactly one of --url, --link, --href and --location"; }
            link.target.append(value);
            link.external = key != "location";
        } else if key == "tooltip" {
            link.has_tooltip = true;
            link.tooltip.append(value);
        } else if key == "display" || (add && key == "text") {
            if link.has_display { return "Use either --text or --display"; }
            link.has_display = true;
            link.display.append(value);
        } else { return "Only hyperlink options are accepted"; }
    }
    if link.target.len == 0 { return "A hyperlink requires --url or --location"; }
    return "";
}

fn cmd_hyperlink(cmd: const u8[:], file: const u8[:], target: const u8[:], argv: const u8[:][:],
                 output: const u8[:], as_json: bool) -> i64 {
    let add = cmd == "add";
    let remove = cmd == "remove";
    var link = ooxml::Hyperlink { .. };
    if !remove {
        if add && flag_val(argv,"--type") != "hyperlink" && flag_val(argv,"--type") != "link" {
            return emit_err(as_json,"use.cli.invalid_usage","Hyperlink options require --type hyperlink");
        }
        let invalid = hyperlink_arguments(argv,add,link);
        if invalid.len > 0 { return emit_err(as_json,"use.cli.invalid_usage",invalid); }
    }
    var book = opc::Book { .. };
    var size = 0;
    var digest: u8[>..] = [];
    let package_issue = open_book(file,book,size,digest, output);
    if package_issue.len > 0 { return emit_err(as_json,package_issue,office_input_message(package_issue)); }
    var canonical: u8[>..] = [];
    let kind = opc::detect_kind(book);
    let issue = office_edit::hyperlink(book,kind,target,link,remove,canonical);
    if issue.len > 0 { return emit_err(as_json,issue,"Cannot apply the hyperlink to this target"); }
    let path = if add { canonical[..] } else { target };
    var node: u8[>..] = [];
    if !remove && !ooxml::get_node_json(book,path,if add { 2 } else { 0 },node) {
        return emit_err(as_json,"use.office.node_not_found","Cannot read the hyperlink owner");
    }
    let op = if remove { "remove" } else { "set-hyperlink" };
    return save_node_edit(book,cmd,op,file,target,path,node[..],output,as_json);
}
