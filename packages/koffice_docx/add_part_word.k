// Validate existing OPC dependencies before a new part can claim a name or
// relationship ID. A dangling reference must not silently acquire new content.
namespace ooxml;
import std;
import dictionary;
import encoding.xml;
import koffice_xml;
import koffice_opc;
import koffice_formula;
import .add_part_opc;

const WORD_TYPES_NS: const u8[:] = "http://schemas.openxmlformats.org/package/2006/content-types";
const WORD_TYPES_INVALID: const u8[:] = "use.office.content_types_invalid";
const PART_ATTR_MISSING: const u8[:] = "use.office.xml_attribute_missing";

fn word_part_dependencies(book: const opc::Book&) -> const u8[:] {
    let issue = word_part_metadata(book,"[Content_Types].xml","",true);
    if issue.len > 0 { return issue; }
    for part,i in book.parts {
        if part.deleted { continue; }
        let name = opc::name(book,i);
        if !ends_with(name,".rels") { continue; }
        var owner: u8[>..] = [];
        if name != "_rels/.rels" {
            let split_at = rfind(name,"/_rels/");
            if split_at < 1 || split_at+7 >= name.len-5 { continue; }
            let leaf = name[split_at+7..name.len-5];
            if contains(leaf,'/') { continue; }
            format(owner,name[..split_at],"/",leaf);
            if opc::index(book,owner[..]) < 0 { return "use.office.relationship_source_missing"; }
        }
        let error = word_part_metadata(book,name,owner[..],false);
        if error.len > 0 { return error; }
    }
    return "";
}

// The dictionary borrows the finished pool of decoded attribute values.
// Checking after collection keeps its keys stable across buffer reallocations.
fn unique_keys(pool: const u8[:], ends: const i64[:]) -> bool {
    var seen = dictionary<const u8[:],i64> { .. };
    var start = 0;
    for end in ends {
        if !insert(seen,pool[start..end],1) { return false; }
        start = end;
    }
    return true;
}

fn word_part_metadata(book: const opc::Book&, key: const u8[:], owner: const u8[:], types: bool) -> const u8[:] {
    let src = opc::read(book,key);
    let expected = if types { WORD_TYPES_NS } else { opc::REL };
    let root = if types { "Types" } else { "Relationships" };
    let invalid = if types { WORD_TYPES_INVALID } else { PART_RELS_INVALID };
    var pool: u8[>..] = [];
    var ends: i64[>..] = [];
    var parser = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    var root_attrs = src[..0];
    var main_count = 0;
    loop {
        let t = xml::next_token(parser);
        let depth = nest.names.len;
        if !xml_dom::step_nest(nest,src,t) { return "use.office.xml_invalid"; }
        if t.kind == xml::TOK_EOF { break; }
        if depth > 1 || (t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE) { continue; }
        let name = xml_dom::local_name(src[t.name_start..t.name_start+t.name_len]);
        let attrs = src[t.data_start..t.data_start+t.data_len];
        let uri = validation_namespace(src,t,root_attrs);
        if depth == 0 {
            if name != root || uri[..] != expected { return invalid; }
            root_attrs = attrs;
            continue;
        }
        if uri[..] != expected { continue; }
        if types && (name == "Override" || name == "Default") {
            let override = name == "Override";
            let field = xml_dom::get_attr(attrs,if override { "PartName" } else { "Extension" },"\x00");
            let mime = xml_dom::get_attr(attrs,"ContentType","\x00");
            if field[..] == "\x00" || mime[..] == "\x00" { return PART_ATTR_MISSING; }
            if field.len == 0 || !contains(mime[..],'/') { return WORD_TYPES_INVALID; }
            if override {
                if field[0] != '/' { return WORD_TYPES_INVALID; }
                if opc::index(book,field[1..]) < 0 { return "use.office.content_type_part_missing"; }
                if field[..] == "/word/document.xml" && mime[..] != "application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml" {
                    return "use.office.content_type_mismatch";
                }
            } else if field[0] == '.' || contains(field[..],'/') || contains(field[..],'\\') {
                return WORD_TYPES_INVALID;
            }
            pool.append(formula::lower_ascii(field[..])[..]);
        } else if !types && name == "Relationship" {
            let id = xml_dom::get_attr(attrs,"Id","\x00");
            let relationship = xml_dom::get_attr(attrs,"Type","\x00");
            let target = xml_dom::get_attr(attrs,"Target","\x00");
            if id[..] == "\x00" || relationship[..] == "\x00" || target[..] == "\x00" { return PART_ATTR_MISSING; }
            if id.len == 0 || contains(id[..],' ') { return PART_RELS_INVALID; }
            let mode = xml_dom::get_attr(attrs,"TargetMode","Internal");
            if mode[..] != "Internal" && mode[..] != "External" { return "use.office.relationship_mode_invalid"; }
            if target.len == 0 || relationship.len == 0 || contains(target[..],'\\') { return "use.office.relationship_target_invalid"; }
            let main = owner.len == 0 && (relationship[..] == str(opc::R,"/officeDocument")[..] ||
                relationship[..] == str(PART_R_STRICT,"/officeDocument")[..]);
            if mode[..] == "Internal" {
                let hash = find(target[..],"#");
                let path = target[..if hash < 0 { target.len } else { hash }];
                let part = table_rel_target(owner,path);
                if part.len == 0 {
                    if find(path,"../") >= 0 { return "use.office.relationship_target_escape"; }
                    return "use.office.relationship_target_invalid";
                }
                if opc::index(book,part[..]) < 0 { return "use.office.relationship_target_missing"; }
                if main && part[..] == "word/document.xml" { main_count++; }
            }
            pool.append(id[..]);
        } else { continue; }
        ends.push(pool.len);
    }
    if !unique_keys(pool[..],ends[..]) {
        return if types { "use.office.content_types_duplicate" } else { "use.office.relationship_id_duplicate" };
    }
    if !types && owner.len == 0 && main_count != 1 { return "use.office.main_relationship_invalid"; }
    return "";
}
