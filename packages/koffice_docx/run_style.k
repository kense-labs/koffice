// Direct Word run properties. Missing values leave existing formatting intact.
namespace docx_format;
import std;
import koffice_xml;
import .replace_runs;

const HIGHLIGHTS: const u8[:] = "none|black|blue|cyan|dark-blue|dark-cyan|dark-gray|dark-green|dark-magenta|dark-red|dark-yellow|green|light-gray|magenta|red|white|yellow";
const SCRIPTS: const u8[:] = "baseline|superscript|subscript";
const CASES: const u8[:] = "none|small-caps|all-caps";

// -1 leaves a switch untouched. Underline additionally supports 2 (double).
struct RunPatch {
    bold: i64 = -1,
    italic: i64 = -1,
    underline: i64 = -1,
    strike: i64 = -1,
    double_strike: i64 = -1,
    family: u8[..255] = "",
    language: u8[..35] = "",
    half_points: i64 = 0,
    color: u8[..6] = "",
    highlight: u8[..16] = "",
    script: u8[..16] = "",
    text_case: i64 = -1,
}

fn has_style(patch: const RunPatch&) -> bool {
    return patch.bold >= 0 || patch.italic >= 0 || patch.underline >= 0 ||
           patch.strike >= 0 || patch.double_strike >= 0 || patch.family.len > 0 ||
           patch.language.len > 0 || patch.half_points > 0 || patch.color.len > 0 ||
           patch.highlight.len > 0 || patch.script.len > 0 || patch.text_case >= 0;
}

fn set_family(patch: RunPatch&, value: const u8[:]) -> bool {
    if value.len == 0 || value.len > 255 || !docx_search::valid_text(value) { return false; }
    var first = true;
    var space = false;
    each_utf8(value) { cp =>
        if cp < 32 || (cp >= 127 && cp <= 159) { return false; }
        space = cp == 32 || cp == 160 || cp == 0x1680 || (cp >= 0x2000 && cp <= 0x200a) ||
                cp == 0x2028 || cp == 0x2029 || cp == 0x202f || cp == 0x205f || cp == 0x3000;
        if first && space { return false; }
        first = false;
    }
    if space { return false; }
    patch.family.clear();
    patch.family.append(value);
    return true;
}

fn set_language(patch: RunPatch&, value: const u8[:]) -> bool {
    if value.len < 2 || value.len > 35 { return false; }
    for part,i in split(value,'-') {
        if part.len == 0 || part.len > 8 { return false; }
        if i == 0 && part.len == 1 && part != "x" && part != "X" { return false; }
        for ch in part {
            if !ascii::is_alpha(ch) && !(i > 0 && ascii::is_digit(ch)) { return false; }
        }
    }
    patch.language.clear();
    patch.language.append(value);
    return true;
}

// Parse decimal points without rounding into Word half-points.
fn centipoints(value: const u8[:]) -> i64 {
    let invalid = 0;
    var end = value.len;
    if end >= 2 && (value[end-2] | 32) == 'p' && (value[end-1] | 32) == 't' { end -= 2; }
    var whole = 0;
    var i = 0;
    while i < end && ascii::is_digit(value[i]) {
        whole = whole*10 + (value[i]-'0');
        if whole > 400 { return invalid; }
        i++;
    }
    if i == 0 || whole == 0 { return invalid; }
    var fraction = 0;
    if i < end {
        if value[i] != '.' || end-i > 3 { return invalid; }
        for ch,j in value[i+1..end] {
            if !ascii::is_digit(ch) { return invalid; }
            fraction += (ch-'0') * (if j == 0 { 10 } else { 1 });
        }
    }
    if whole == 400 && fraction != 0 { return invalid; }
    return whole*100+fraction;
}

fn set_size(patch: RunPatch&, value: const u8[:]) -> const u8[:] {
    let n = centipoints(value);
    if n == 0 { return "use.cli.invalid_usage"; }
    if n%50 != 0 { return "use.office.font_size_unsupported"; }
    patch.half_points = n/50;
    return "";
}

fn set_color(patch: RunPatch&, value: const u8[:]) -> bool {
    return xml_dom::parse_rgb(value,patch.color);
}

fn normalized_label(value: const u8[:]) -> u8[>..] {
    var label: u8[>..] = [];
    for ch in value {
        if ch != '-' && ch != '_' { label.push(if ch >= 'A' && ch <= 'Z' { ch+32 } else { ch }); }
    }
    return label;
}

fn set_highlight(patch: RunPatch&, value: const u8[:]) -> bool {
    var key = normalized_label(value);
    if key[..] == "darkgrey" || key[..] == "lightgrey" { key[key.len-2] = 'a'; }
    for name in split(HIGHLIGHTS,'|') {
        if normalized_label(name)[..] != key[..] { continue; }
        patch.highlight.clear();
        var upper = false;
        for ch in name {
            if ch == '-' { upper = true; continue; }
            patch.highlight.push(if upper { ch-32 } else { ch });
            upper = false;
        }
        return true;
    }
    return false;
}

fn set_case(patch: RunPatch&, value: const u8[:]) -> bool {
    let key = normalized_label(value);
    if key[..] == "none" { patch.text_case = 0; }
    else if key[..] == "small" || key[..] == "smallcaps" { patch.text_case = 1; }
    else if key[..] == "all" || key[..] == "allcaps" { patch.text_case = 2; }
    else { return false; }
    return true;
}

fn set_script(patch: RunPatch&, value: const u8[:]) -> bool {
    let key = normalized_label(value);
    if key.len != value.len { return false; }
    for name in split(SCRIPTS,'|') {
        if key[..] == name {
            patch.script.clear();
            patch.script.append(name);
            return true;
        }
    }
    return false;
}
