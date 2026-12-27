// Decode the replay schema separately from the editor. Every accepted value
// still passes the same worksheet and formula rules used for direct edits.
namespace office_dump;
import std;
import json;
import .semantic;

const INVALID: const u8[:] = "use.office.batch_input_invalid";

// Reject unknown, duplicate or mistyped members. Nested arrays and objects
// are decoded by their owners after this shallow check.
fn object(node: json::Node?, strings: const u8[:] = "", flags: const u8[:] = "",
          integers: const u8[:] = "", nested: const u8[:] = "") -> bool {
    guard node else { return false; }
    match node.val { Obj obj => { if obj.count > 63 { return false; } }, _ => { return false; }, }
    let groups: const u8[:][4] = [strings,flags,integers,nested];
    var seen: i64 = 0;
    json::each(node) { member =>
        var found = false;
        var index = 0;
        for keys,i in groups {
            for key in split(keys,' ') {
                if key.len == 0 { continue; }
                if member.key == key {
                    let mask = 1 << index;
                    if (seen & mask) != 0 { return false; }
                    seen |= mask;
                    found = true;
                    match member.val {
                        Str => { if i != 0 { return false; } },
                        Bool => { if i != 1 { return false; } },
                        Int => { if i != 2 { return false; } },
                        Obj => { if i != 3 { return false; } },
                        Arr => { if i != 3 { return false; } },
                        _ => { return false; },
                    }
                }
                index++;
            }
        }
        if !found { return false; }
    }
    return true;
}

fn string(node: json::Node?, key: const u8[:]) -> const u8[:] {
    let value,_ = json::as_string(json::member(node,key));
    return value;
}

fn flag(node: json::Node?, key: const u8[:], fallback: bool = false) -> bool {
    let value,ok = json::as_bool(json::member(node,key));
    return if ok { value } else { fallback };
}

fn number(node: json::Node?, key: const u8[:]) -> i64 {
    let value,ok = json::as_i64(json::member(node,key));
    return if ok { value } else { -1 };
}

fn array_size(node: json::Node?) -> i64 {
    guard node else { return -1; }
    match node.val { Arr a => { return a.count; }, _ => { return -1; }, }
}

fn decode_ranges(node: json::Node&, refs: u8[>..]&) -> bool {
    let list = json::member(node,"ranges");
    guard list else { return false; }
    if array_size(list) < 1 { return false; }
    json::each(list) { item =>
        let value,ok = json::as_string(item);
        if !ok || value.len == 0 { return false; }
        if refs.len > 0 { refs.push(' '); }
        refs.append(value);
    }
    return true;
}

fn decode_validation(node: json::Node?, value: ooxml::ValidationRule&) -> bool {
    guard node else { return false; }
    if !object(node,"type operator formula1 formula2 promptTitle prompt errorTitle error errorStyle",
               "allowBlank showInput showError inCellDropdown","","ranges") || !decode_ranges(node,value.refs) { return false; }
    value.kind.append(string(node,"type"));
    value.op.append(string(node,"operator"));
    value.first.append(string(node,"formula1"));
    value.second.append(string(node,"formula2"));
    value.prompt_title.append(string(node,"promptTitle"));
    value.prompt.append(string(node,"prompt"));
    value.error_title.append(string(node,"errorTitle"));
    value.message.append(string(node,"error"));
    if json::member(node,"errorStyle") {
        value.style.clear();
        value.style.append(string(node,"errorStyle"));
    }
    value.blank = flag(node,"allowBlank",true);
    value.input = flag(node,"showInput",true);
    value.alert = flag(node,"showError",true);
    value.dropdown = flag(node,"inCellDropdown",true);
    return true;
}

fn decode_filters(node: json::Node?, filter: ooxml::AutoFilter&) -> bool {
    guard node else { return true; }
    if array_size(node) < 0 { return false; }
    json::each(node) { item =>
        if ooxml::append_filter_node(item,filter).len > 0 { return false; }
    }
    return true;
}

fn decode_table(node: json::Node?, table: ooxml::Table&, filter: ooxml::AutoFilter&) -> bool {
    guard node else { return false; }
    if !object(node,"name range displayName","headerRow totalsRow showFirstColumn showLastColumn showRowStripes showColumnStripes",
               "","columns filters style") { return false; }
    table.name.append(string(node,"name"));
    table.display_name.append(string(node,"displayName"));
    table.refs.append(string(node,"range"));
    let columns = json::member(node,"columns");
    guard columns else { return false; }
    if array_size(columns) < 1 || array_size(columns) > 16384 { return false; }
    json::each(columns) { column =>
        if !object(column,"name") { return false; }
        ooxml::append_table_column(table,string(column,"name"));
    }
    table.header_row = flag(node,"headerRow",true);
    table.totals_row = flag(node,"totalsRow");
    table.show_first_column = flag(node,"showFirstColumn");
    table.show_last_column = flag(node,"showLastColumn");
    table.show_row_stripes = flag(node,"showRowStripes",true);
    table.show_column_stripes = flag(node,"showColumnStripes");
    let style = json::member(node,"style");
    if style {
        if !object(style,"family","","number") { return false; }
        let family = string(style,"family");
        table.style.clear();
        if family != "none" {
            if family != "light" && family != "medium" && family != "dark" { return false; }
            table.style.append("TableStyle");
            table.style.push(family[0]-32);
            format(table.style,family[1..],number(style,"number"));
        } else if json::member(style,"number") { return false; }
    }
    return decode_filters(json::member(node,"filters"),filter);
}

fn decode_rgb(node: json::Node?, out: u8[>..]&) -> bool {
    guard node else { return true; }
    if !object(node,"","","red green blue") { return false; }
    let hex = "0123456789ABCDEF";
    for key in split("red green blue",' ') {
        let n = number(node,key);
        if n < 0 || n > 255 { return false; }
        out.push(hex[n/16]);
        out.push(hex[n%16]);
    }
    return true;
}

fn decode_threshold(node: json::Node?, out: u8[>..]&) -> bool {
    guard node else { return true; }
    if !object(node,"kind value") || string(node,"kind").len == 0 { return false; }
    out.append(string(node,"kind"));
    if json::member(node,"value") { format(out,":",string(node,"value")); }
    return true;
}

fn decode_conditional(node: json::Node?, rule: ooxml::ConditionalRule&) -> bool {
    guard node else { return false; }
    if !object(node,"","stopIfTrue","","ranges rule") || !decode_ranges(node,rule.refs) { return false; }
    rule.stop = flag(node,"stopIfTrue");
    let f = json::member(node,"rule");
    guard f else { return false; }
    if !object(f,"type operator formula formula1 formula2 text period iconSet","percent bottom above equal reverse showValue",
               "rank standardDeviations minLength maxLength","format color min mid max minColor midColor maxColor thresholds") { return false; }
    let kind = string(f,"type");
    rule.kind.append(if kind == "formula" { "expression" } else if kind == "top" { "top10" } else { kind });
    rule.op.append(string(f,"operator"));
    rule.first.append(string(f,if kind == "formula" { "formula" } else { "formula1" }));
    rule.second.append(string(f,"formula2"));
    rule.text.append(string(f,"text"));
    rule.period.append(string(f,"period"));
    rule.icon_set.append(string(f,"iconSet"));
    rule.rank = number(f,"rank");
    rule.std_dev = number(f,"standardDeviations");
    rule.min_length = number(f,"minLength");
    rule.max_length = number(f,"maxLength");
    rule.above = flag(f,"above",true);
    rule.show_value = flag(f,"showValue",true);
    rule.equal = flag(f,"equal");
    rule.bottom = flag(f,"bottom");
    rule.percent = flag(f,"percent");
    rule.reverse = flag(f,"reverse");
    let style = json::member(f,"format");
    if style {
        if !object(style,"","bold","","fill fontColor") ||
           !decode_rgb(json::member(style,"fill"),rule.fill) || !decode_rgb(json::member(style,"fontColor"),rule.font_color) { return false; }
        if json::member(style,"bold") { rule.bold = if flag(style,"bold") { 1 } else { 0 }; }
    }
    let thresholds = json::member(f,"thresholds");
    if thresholds {
        if array_size(thresholds) < 1 { return false; }
        json::each(thresholds) { item =>
            if rule.thresholds.len > 0 { rule.thresholds.push(';'); }
            if !decode_threshold(item,rule.thresholds) { return false; }
        }
    }
    return decode_rgb(json::member(f,"color"),rule.color) && decode_rgb(json::member(f,"minColor"),rule.min_color) &&
           decode_rgb(json::member(f,"midColor"),rule.mid_color) && decode_rgb(json::member(f,"maxColor"),rule.max_color) &&
           decode_threshold(json::member(f,"min"),rule.min_value) && decode_threshold(json::member(f,"mid"),rule.mid_value) &&
           decode_threshold(json::member(f,"max"),rule.max_value);
}
