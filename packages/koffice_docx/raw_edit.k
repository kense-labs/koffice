// Raw edits preserve the part identity, its expanded XML root name and
// the relationship graph. Metadata updates belong to the typed editors.
namespace ooxml_edit;
import std;
import encoding.xml;
import koffice_opc;
import koffice_xml;
import .semantic;
import .replace_runs;

const RAW_LIMIT: i64 = 8388608;
const RAW_INVALID: const u8[:] = "use.office.xml_invalid";
const RAW_NAMESPACE: const u8[:] = "use.office.xml_namespace_invalid";

fn replace_xml_part(book: opc::Book&, part: const u8[:], xml_data: const u8[:], path: u8[>..]&) -> const u8[:] {
    let clean = opc::normalize_part_key(part);
    if starts_with(clean,"/") || opc::index(book,clean) < 0 { return "use.office.package_part_missing"; }
    if ooxml::sheet_equal(clean,"[Content_Types].xml") ||
       (clean.len >= 5 && ooxml::sheet_equal(clean[clean.len-5..],".rels")) { return "use.office.raw_part_protected"; }
    if xml_data.len > RAW_LIMIT { return "use.office.raw_input_too_large"; }
    var old: u8[>..] = [];
    if xml_dom::xml_encoding(opc::read(book,clean),old).len == 0 { return "use.office.xml_encoding_invalid"; }
    var before: u8[>..] = [];
    var uri: u8[>..] = [];
    if !xml_dom::validate(old[..]) || !xml_dom::root_info(old[..],before,uri) { return RAW_INVALID; }
    var decoded: u8[>..] = [];
    if xml_dom::xml_encoding(xml_data,decoded) != "utf8" { return "use.office.raw_encoding_unsupported"; }
    let next = decoded[..];
    if !docx_search::valid_text(next) || find(next,"<!DOCTYPE") >= 0 || find(next,"<!ENTITY") >= 0 { return RAW_INVALID; }
    let issue = check_raw_names(next);
    if issue.len > 0 { return issue; }
    var after: u8[>..] = [];
    var namespace_uri: u8[>..] = [];
    if !xml_dom::root_info(next,after,namespace_uri) { return RAW_INVALID; }
    if before[..] != after[..] || uri[..] != namespace_uri[..] { return "use.office.raw_root_mismatch"; }
    if !opc::set_part(book,clean,xml_data) { return "use.office.raw_set_failed"; }
    format(path,"/",clean);
    return "";
}

// xml_dom::validate already checked nesting. Closing a tag removes its
// prefix declarations from the lookup chain, including for later siblings.
// The document root is identified by its expanded name, independently of
// the prefix the producer chose. Raw inspection may decode a UTF-16 part.
fn main_xml_error(kind: i64, data: const u8[:], inspected: bool) -> const u8[:] {
    var decoded: u8[>..] = [];
    let encoded = inspected || (data.len >= 3 && data[0] == 239 && data[1] == 187 && data[2] == 191);
    if encoded && xml_dom::xml_encoding(data,decoded).len == 0 { return "use.office.xml_encoding_invalid"; }
    let src = if encoded { decoded[..] } else { data };
    if find(src,"<!DOCTYPE") >= 0 { return "use.office.xml_doctype_forbidden"; }
    if contains(src,0) || find(src,"<!ENTITY") >= 0 { return RAW_INVALID; }
    let issue = check_raw_names(src,!inspected);
    if issue.len > 0 { return issue; }
    var local: u8[>..] = [];
    var uri: u8[>..] = [];
    if !xml_dom::root_info(src,local,uri) { return RAW_INVALID; }
    if kind == opc::KIND_WORD {
        if local[..] != "document" || (uri[..] != markup::WORD_NS && uri[..] != "http://purl.oclc.org/ooxml/wordprocessingml/main") {
            return "use.office.word_xml_invalid";
        }
    } else if kind == opc::KIND_SPREADSHEET {
        if local[..] != "workbook" || (uri[..] != markup::XL_NS && uri[..] != "http://purl.oclc.org/ooxml/spreadsheetml/main") {
            return "use.office.spreadsheet_xml_invalid";
        }
    } else if kind == opc::KIND_PRESENTATION {
        if local[..] != "presentation" || (uri[..] != markup::PPT_NS && uri[..] != "http://purl.oclc.org/ooxml/presentationml/main") {
            return "use.office.presentation_xml_invalid";
        }
    }
    return "";
}

fn check_raw_names(src: const u8[:], utf8_required: bool = true) -> const u8[:] {
    var parser = xml::parser_new(src);
    var nesting = xml_dom::Nest { .. };
    var key: u8[>..] = [];
    var value: u8[>..] = [];
    var names: u8[>..] = [];
    loop {
        let token = xml::next_token(parser);
        if !xml_dom::step_nest(nesting,src,token) { return RAW_INVALID; }
        if token.kind == xml::TOK_EOF { return ""; }
        let attrs = src[token.data_start..token.data_start+token.data_len];
        if token.kind == xml::TOK_PI {
            if utf8_required && starts_with(attrs,"xml") && attrs.len > 3 && xml::is_ws(attrs[3]) {
                let encoding = xml_dom::get_attr(attrs[3..],"encoding","UTF-8");
                if !ooxml::sheet_equal(encoding[..],"UTF-8") { return "use.office.raw_encoding_unsupported"; }
            }
        } else if token.kind == xml::TOK_TEXT && contains(attrs,'&') {
            value.clear();
            if !xml::unescape(attrs,value) || !docx_search::valid_text(value[..]) { return RAW_INVALID; }
        } else if token.kind == xml::TOK_START_ELEM || token.kind == xml::TOK_SELF_CLOSE {
            if token.kind == xml::TOK_SELF_CLOSE { nesting.names.push(token); }
            let name = src[token.name_start..token.name_start+token.name_len];
            if !bound_name(src,nesting.names[..],name) { return RAW_NAMESPACE; }
            names.clear();
            var at = 0;
            while at < attrs.len {
                let previous = at;
                if !xml::next_attr(attrs,at,key,value) {
                    if trim(attrs[previous..]).len > 0 { return RAW_INVALID; }
                    break;
                }
                if !docx_search::valid_text(value[..]) || contains(attrs[previous..at],'<') { return RAW_INVALID; }
                for used in split(names[..],0) { if used == key[..] { return RAW_INVALID; } }
                names.append(key[..]);
                names.push(0);
                if !starts_with(key[..],"xmlns:") && !bound_name(src,nesting.names[..],key[..]) { return RAW_NAMESPACE; }
                if starts_with(key[..],"xmlns:") && (key.len == 6 || value.len == 0) { return RAW_NAMESPACE; }
            }
            if token.kind == xml::TOK_SELF_CLOSE { nesting.names.pop(); }
        }
    }
}

fn bound_name(src: const u8[:], ancestors: const xml::Token[:], name: const u8[:]) -> bool {
    let colon = find(name,":");
    if colon < 0 { return true; }
    if colon == 0 || colon == name.len-1 || find(name[colon+1..],":") >= 0 { return false; }
    if name[..colon] == "xml" { return true; }
    let declaration = str("xmlns:",name[..colon]);
    var i = ancestors.len;
    while i > 0 {
        i--;
        let tag = ancestors[i];
        let attrs = src[tag.data_start..tag.data_start+tag.data_len];
        if xml_dom::get_attr(attrs,declaration[..])[..].len > 0 { return true; }
    }
    return false;
}
