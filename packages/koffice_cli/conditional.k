// Convert kcli values to the typed worksheet rule. Dispatch before cell styles,
// since --formula, --bold, --fill and --text have different rule semantics.
namespace office_cli;
import .office_input;

fn conditional_option(name: const u8[:]) -> bool {
    return name == "rule-type" || name == "stop-if-true" || name == "rank" || name == "percent" ||
           name == "bottom" || name == "above" || name == "equal-average" || name == "std-dev" ||
           name == "period" || name == "color" || name == "show-value" || name == "min-length" ||
           name == "max-length" || name == "min" || name == "max" || name == "min-color" ||
           name == "mid-color" || name == "max-color" || name == "midpoint" || name == "icon-set" ||
           name == "threshold" || name == "reverse";
}

fn conditional_clearable(name: const u8[:]) -> bool {
    return name == "fill" || name == "text-color" || name == "bold" || name == "midpoint" ||
           name == "color" || name == "min-color" || name == "mid-color" || name == "max-color";
}

fn cf_choice(input: const u8[:], options: const u8[:]) -> const u8[:] {
    let key = docx_format::normalized_label(input);
    for option in split(options,'|') {
        if formula::lower_ascii(option)[..] == key[..] { return option; }
    }
    return "";
}

fn cf_kind(token: const u8[:]) -> const u8[:] {
    if token == "comparison" { return "cellIs"; }
    if token == "formula" { return "expression"; }
    if token == "top" || token == "topn" || token == "toppercent" || token == "bottom" ||
       token == "bottomn" || token == "bottompercent" { return "top10"; }
    if token == "belowaverage" { return "aboveAverage"; }
    if token == "dateoccurring" || cf_choice(token,office_catalog::CF_PERIODS).len > 0 { return "timePeriod"; }
    return cf_choice(token,"cellIs|expression|containsText|notContainsText|beginsWith|endsWith|top10|aboveAverage|duplicateValues|uniqueValues|containsBlanks|notContainsBlanks|containsErrors|notContainsErrors|timePeriod|dataBar|colorScale|iconSet");
}

fn cf_text_kind(kind: const u8[:]) -> bool {
    return kind == "containsText" || kind == "notContainsText" || kind == "beginsWith" || kind == "endsWith";
}

fn cf_accepts(kind: const u8[:], name: const u8[:]) -> bool {
    if name == "range" || name == "stop-if-true" { return true; }
    if kind == "dataBar" {
        return name == "min" || name == "max" || name == "color" || name == "show-value" ||
               name == "min-length" || name == "max-length";
    }
    if kind == "colorScale" {
        return name == "min" || name == "max" || name == "midpoint" || name == "min-color" ||
               name == "mid-color" || name == "max-color";
    }
    if kind == "iconSet" { return name == "icon-set" || name == "threshold" || name == "reverse" || name == "show-value"; }
    if name == "fill" || name == "bold" || name == "text-color" { return true; }
    if name == "formula" || name == "formula1" { return kind == "cellIs" || kind == "expression"; }
    if kind == "cellIs" { return name == "formula2" || name == "operator"; }
    if cf_text_kind(kind) { return name == "text"; }
    if kind == "top10" { return name == "rank" || name == "bottom" || name == "percent"; }
    if kind == "aboveAverage" { return name == "above" || name == "equal-average" || name == "std-dev"; }
    return kind == "timePeriod" && name == "period";
}

fn cf_threshold(raw: const u8[:], field: const u8[:], out: u8[>..]&) -> bool {
    let text = trim(raw);
    let tag = formula::lower_ascii(text);
    if tag[..] == "min" || tag[..] == "max" || tag[..] == "auto" {
        out.append(if tag[..] == "max" || (tag[..] == "auto" && field == "max") { "max" } else { "min" });
        return true;
    }
    let colon = find(text,":");
    let label = if colon >= 0 { cf_choice(text[..colon],"number|num|percent|percentile|formula") }
                else if ends_with(text,"%") || field == "threshold" { "percent" }
                else if field == "midpoint" { "percentile" } else { "number" };
    let scalar = text[colon+1..];
    let value = trim(if ends_with(scalar,"%") { scalar[..scalar.len-1] } else { scalar });
    if label.len == 0 || value.len == 0 || (field == "threshold" && find(value,";") >= 0) { return false; }
    format(out,if label == "num" { "number" } else { label },":",value);
    return true;
}

fn cf_color(value: const u8[:], dest: u8[>..]&, clear: bool, optional: bool = false) -> bool {
    if clear {
        if optional { dest.clear(); }
        return true;
    }
    var rgb: u8[..6] = "";
    if !xml_dom::parse_rgb(value,rgb) { return false; }
    dest.clear();
    dest.append(rgb[..]);
    return true;
}

fn cf_defaults(rule: ooxml::ConditionalRule&, token: const u8[:]) {
    let kind = rule.kind[..];
    if kind == "top10" {
        rule.rank = 10;
        rule.bottom = starts_with(token,"bottom");
        rule.percent = ends_with(token,"percent");
    } else if kind == "aboveAverage" { rule.above = token != "belowaverage"; }
    else if kind == "timePeriod" {
        let implicit = cf_choice(token,office_catalog::CF_PERIODS);
        rule.period.append(if implicit.len > 0 { implicit } else { "today" });
    } else if kind == "iconSet" { rule.icon_set.append("3TrafficLights1"); }
    else if kind == "dataBar" || kind == "colorScale" {
        rule.min_value.append("min");
        rule.max_value.append("max");
        if kind == "dataBar" { rule.color.append("638EC6"); }
        else {
            rule.min_color.append("F8696B");
            rule.max_color.append("63BE7B");
        }
    }
}

fn cf_property(rule: ooxml::ConditionalRule&, name: const u8[:], value: const u8[:]) -> bool {
    let lower = formula::lower_ascii(value);
    let none = value.len == 0 || lower[..] == "none";
    if name == "fill" { return cf_color(value,rule.fill,none,true); }
    if name == "text-color" { return cf_color(value,rule.font_color,none,true); }
    if name == "color" { return cf_color(value,rule.color,none); }
    if name == "min-color" { return cf_color(value,rule.min_color,none); }
    if name == "max-color" { return cf_color(value,rule.max_color,none); }
    if name == "mid-color" { return cf_color(value,rule.mid_color,none,true); }
    if name == "min" {
        rule.min_value.clear();
        return cf_threshold(value,name,rule.min_value);
    }
    if name == "max" {
        rule.max_value.clear();
        return cf_threshold(value,name,rule.max_value);
    }
    if name == "midpoint" {
        rule.mid_value.clear();
        return none || cf_threshold(value,name,rule.mid_value);
    }
    if name == "threshold" {
        if rule.thresholds.len > 0 { rule.thresholds.push(';'); }
        return cf_threshold(value,name,rule.thresholds);
    }
    if name == "operator" {
        rule.op.clear();
        rule.op.append(validation_token(name,value));
        return rule.op.len > 0;
    }
    if name == "formula" || name == "formula1" {
        rule.first.clear();
        rule.first.append(value);
        return true;
    }
    if name == "formula2" { validation_optional(value,rule.second); return true; }
    if name == "text" { rule.text.clear(); rule.text.append(value); return true; }
    if name == "period" {
        rule.period.clear();
        rule.period.append(cf_choice(value,office_catalog::CF_PERIODS));
        return rule.period.len > 0;
    }
    if name == "icon-set" {
        rule.icon_set.clear();
        rule.icon_set.append(cf_choice(value,office_catalog::CF_ICONS));
        return rule.icon_set.len > 0;
    }
    if name == "rank" || name == "std-dev" || name == "min-length" || name == "max-length" {
        let n,ok = parse_int(value);
        if !ok || n < 0 || n > 4294967295 { return false; }
        if name == "rank" { rule.rank = n; }
        else if name == "std-dev" { rule.std_dev = n; }
        else if n > 255 { return false; }
        else if name == "min-length" { rule.min_length = n; }
        else { rule.max_length = n; }
        return true;
    }
    if name == "bold" && none { rule.bold = -1; return true; }
    if lower[..] != "true" && lower[..] != "false" { return false; }
    let state = lower[..] == "true";
    if name == "bold" { rule.bold = if state { 1 } else { 0 }; }
    else if name == "stop-if-true" { rule.stop = state; }
    else if name == "bottom" { rule.bottom = state; }
    else if name == "percent" { rule.percent = state; }
    else if name == "above" { rule.above = state; }
    else if name == "equal-average" { rule.equal = state; }
    else if name == "show-value" { rule.show_value = state; }
    else if name == "reverse" { rule.reverse = state; }
    else { return false; }
    return true;
}

fn cf_patch(argv: const u8[:][:], rule: ooxml::ConditionalRule&) -> const u8[:] {
    if has_flag(argv,"--formula") && has_flag(argv,"--formula1") { return "Use either --formula or --formula1"; }
    let kind = rule.kind[..];
    var ranges = false;
    var clear_mid = false;
    var thresholds = 0;
    for i in (argv.len/2) {
        let name = argv[2*i];
        let value = argv[2*i+1];
        if name == "type" || name == "output" || name == "rule-type" { continue; }
        if !cf_accepts(kind,name) { return "Option does not apply to this conditional format"; }
        if name == "range" {
            if trim(value).len == 0 { return "--range cannot be empty"; }
            if !ranges { rule.refs.clear(); }
            else { rule.refs.push(' '); }
            rule.refs.append(value);
            ranges = true;
            continue;
        }
        if name == "threshold" {
            if thresholds == 0 { rule.thresholds.clear(); }
            thresholds++;
        }
        if (name == "midpoint" || name == "mid-color") &&
           (value.len == 0 || formula::lower_ascii(value)[..] == "none") { clear_mid = true; }
        if !cf_property(rule,name,value) { return "Invalid conditional format option value"; }
    }
    if rule.refs.len == 0 { return "Conditional formatting requires --range"; }
    if kind == "cellIs" && rule.op.len == 0 { return "Cell comparison requires --operator"; }
    if (kind == "cellIs" || kind == "expression") && rule.first.len == 0 &&
       !has_flag(argv,"--formula") && !has_flag(argv,"--formula1") { return "Conditional formatting requires a formula"; }
    if cf_text_kind(kind) && rule.text.len == 0 && !has_flag(argv,"--text") { return "Text rule requires --text"; }
    if clear_mid { rule.mid_color.clear(); rule.mid_value.clear(); }
    else if kind == "colorScale" {
        if rule.mid_value.len > 0 && rule.mid_color.len == 0 { rule.mid_color.append("FFEB84"); }
        if rule.mid_color.len > 0 && rule.mid_value.len == 0 { rule.mid_value.append("percentile:50"); }
    }
    return "";
}

fn cmd_conditional(cmd: const u8[:], file: const u8[:], target: const u8[:], argv: const u8[:][:],
                   output: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var size = 0;
    var digest: u8[>..] = [];
    let package_issue = open_book(file,book,size,digest, output);
    if package_issue.len > 0 { return emit_err(as_json,package_issue,office_input_message(package_issue)); }
    var edit = xlsx_ops::ConditionalEdit { .. };
    var rule = ooxml::ConditionalRule { .. };
    let issue = xlsx_ops::open_conditional(book,target,cmd == "add",edit,rule,cmd != "remove");
    if issue.len > 0 { return emit_err(as_json,issue,"Cannot open conditional format"); }
    if cmd == "set" && !rule.mutable { return emit_err(as_json,"use.cli.invalid_usage","Conditional format cannot be edited"); }
    if cmd == "set" {
        for flag in split("--bold --text-color",' ') {
            if has_flag(argv,flag) {
                let value = formula::lower_ascii(flag_val(argv,flag));
                if value.len == 0 || value[..] == "none" { return emit_err(as_json,"use.cli.invalid_usage","Use a boolean for bold and RGB for text color"); }
            }
        }
    }
    let token = docx_format::normalized_label(flag_val(argv,"--rule-type"));
    let old = if rule.kind[..] == "expression" { "formula" } else if rule.kind[..] == "top10" { "top" } else { rule.kind[..] };
    if cmd == "add" || (cmd == "set" && token.len > 0 && token[..] != formula::lower_ascii(old)[..]) {
        let kind = cf_kind(token[..]);
        if kind.len == 0 { return emit_err(as_json,"use.cli.invalid_usage","Specify a supported --rule-type"); }
        var fresh = ooxml::ConditionalRule { .. };
        fresh.kind.append(kind);
        fresh.refs.append(rule.refs[..]);
        fresh.priority = rule.priority;
        fresh.stop = rule.stop;
        cf_defaults(fresh,token[..]);
        return apply_conditional(book,edit,fresh,cmd,file,target,argv,output,as_json);
    }
    return apply_conditional(book,edit,rule,cmd,file,target,argv,output,as_json);
}

fn apply_conditional(book: opc::Book&, edit: xlsx_ops::ConditionalEdit&, rule: ooxml::ConditionalRule&,
                     cmd: const u8[:], file: const u8[:], target: const u8[:], argv: const u8[:][:],
                     output: const u8[:], as_json: bool) -> i64 {
    if cmd != "remove" {
        let invalid = cf_patch(argv,rule);
        if invalid.len > 0 { return emit_err(as_json,"use.cli.invalid_usage",invalid); }
    }
    let error = xlsx_ops::save_conditional(book,edit,rule,cmd == "remove");
    if error.len > 0 { return emit_err(as_json,error,"Cannot apply conditional format"); }
    let path = str("/",edit.sheet[..],"/cf[",edit.index,"]");
    var node: u8[>..] = [];
    if cmd != "remove" && !ooxml::get_node_json(book,path[..],0,node) {
        return emit_err(as_json,"use.office.set_failed","Cannot read the updated conditional format");
    }
    return save_worksheet_rule(book,cmd,"conditional-format",file,target,path[..],node[..],output,as_json);
}
