import std;
import koffice_docx;
import koffice_xlsx;

fn test_conditional_anchors_and_quoted_text() {
    var rule = ooxml::ConditionalRule { .. };
    rule.refs.append("d5:C3  A1");
    rule.kind.append("beginsWith");
    rule.text.append("预算\"甲");
    assert(xlsx_ops::normalize_conditional(rule) == "");
    assert(rule.refs[..] == "C3:D5 A1");
    assert(xlsx_ops::conditional_predicate(rule)[..] == "LEFT(C3,5)=\"预算\"\"甲\"");
    rule.kind.clear();
    rule.kind.append("notContainsText");
    assert(xlsx_ops::conditional_predicate(rule)[..] == "ISERROR(SEARCH(\"预算\"\"甲\",C3))");
    rule.kind.clear();
    rule.kind.append("notContainsBlanks");
    assert(xlsx_ops::conditional_predicate(rule)[..] == "LEN(TRIM(C3))>0");
    rule.refs.append(" D5:E9");
    assert(xlsx_ops::normalize_conditional(rule) == "use.office.spreadsheet_conditional_format_range_overlap");
}

fn test_conditional_formula_validation_and_operands() {
    var rule = ooxml::ConditionalRule { .. };
    rule.refs.append("A1");
    rule.kind.append("cellIs");
    rule.op.append("between");
    rule.first.append("1");
    assert(xlsx_ops::normalize_conditional(rule) == "use.office.spreadsheet_conditional_format_formula2_required");
    rule.second.append("=D2");
    assert(xlsx_ops::normalize_conditional(rule) == xlsx_ops::CF_FORMULA);
    rule.second.clear();
    rule.second.append("D2");
    assert(xlsx_ops::normalize_conditional(rule) == "");
    rule.op.clear();
    rule.op.append("equal");
    assert(xlsx_ops::normalize_conditional(rule) == "use.office.spreadsheet_conditional_format_formula2_unsupported");
    assert(xlsx_ops::conditional_formula("A2　") == xlsx_ops::CF_FORMULA);
    assert(xlsx_ops::conditional_formula(" A2") == xlsx_ops::CF_FORMULA);
    var long: u8[>..] = [];
    for i in 8192 { long.append("甲"); }
    assert(xlsx_ops::conditional_formula(long[..]) == "");
    long.append("乙");
    assert(xlsx_ops::conditional_formula(long[..]) == xlsx_ops::CF_FORMULA);
}

fn test_conditional_percentile_limits_and_icon_defaults() {
    assert(xlsx_ops::conditional_threshold("number:-2.5e2") == "");
    assert(xlsx_ops::conditional_threshold("formula:SUM(B2:B12)") == "");
    assert(xlsx_ops::conditional_threshold("formula:=A1") == xlsx_ops::CF_FORMULA);
    assert(xlsx_ops::conditional_threshold("percentile:100.1") == xlsx_ops::CF_THRESHOLD);
    assert(xlsx_ops::conditional_threshold("percent:-1") == xlsx_ops::CF_THRESHOLD);
    assert(xlsx_ops::conditional_threshold("number:1e512") == xlsx_ops::CF_THRESHOLD);
    var rule = ooxml::ConditionalRule { .. };
    rule.refs.append("A1");
    rule.kind.append("iconSet");
    assert(xlsx_ops::normalize_conditional(rule) == "");
    assert(rule.icon_set[..] == "3TrafficLights1" && rule.thresholds[..] == "percent:0;percent:33;percent:66");
    rule.icon_set.clear();
    rule.icon_set.append("5Arrows");
    assert(xlsx_ops::normalize_conditional(rule) == "use.office.spreadsheet_conditional_format_icon_threshold_invalid");
    rule.thresholds.clear();
    assert(xlsx_ops::normalize_conditional(rule) == "");
    assert(rule.thresholds[..] == "percent:0;percent:20;percent:40;percent:60;percent:80");
}

fn test_conditional_visual_lengths_and_midpoint_pairs() {
    var rule = ooxml::ConditionalRule { min_length: 70, max_length: 40, .. };
    rule.kind.append("dataBar");
    rule.refs.append("A1");
    rule.color.append("114488");
    rule.min_value.append("min");
    rule.max_value.append("max");
    assert(xlsx_ops::normalize_conditional(rule) == "use.office.spreadsheet_conditional_format_bar_length_invalid");
    rule.max_length = 70;
    assert(xlsx_ops::normalize_conditional(rule) == "");
    rule.kind.clear();
    rule.kind.append("colorScale");
    rule.min_color.append("FFFFFF");
    rule.max_color.append("123456");
    rule.mid_value.append("percentile:50");
    assert(xlsx_ops::normalize_conditional(rule) == "use.office.spreadsheet_conditional_format_midpoint_invalid");
    rule.mid_color.append("CCEEFF");
    assert(xlsx_ops::normalize_conditional(rule) == "");
}
