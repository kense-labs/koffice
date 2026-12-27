// Creating a part establishes its package relationship and content type. It
// does not place a chart on the canvas or select a Word section's header.
namespace ooxml;
import std;
import json;
import encoding.xml;
import koffice_opc;
import koffice_xml;
import koffice_formula;
import .semantic;
import .add_part_drawing;
import .add_part_word;

const PART_PARENT: const u8[:] = "use.office.part_parent_unsupported";
const PART_MISSING: const u8[:] = "use.office.node_not_found";
const PART_TYPE: const u8[:] = "use.office.part_type_unsupported";
const PART_DIALECT: const u8[:] = "use.office.part_dialect_unsupported";
const PART_WORD_STRICT: const u8[:] = "http://purl.oclc.org/ooxml/wordprocessingml/main";

root struct CreatedPart {
    parent: u8[>..] = [],
    path: u8[>..] = [],
    owner: u8[>..] = [],
    part: u8[>..] = [],
    rid: u8[>..] = [],
    kind: u8[>..] = [],
}

fn created_part_json(created: const CreatedPart&, out: u8[>..]&) {
    var fields: u8[>..] = [];
    format_property(fields,"path",created.path[..]);
    format_property(fields,"part",str("/",created.part[..])[..]);
    format_property(fields,"parent",created.parent[..]);
    format_property(fields,"ownerPart",str("/",created.owner[..])[..]);
    format_property(fields,"relationshipId",created.rid[..]);
    format_property(fields,"type",created.kind[..]);
    fields.push('}');
    out.append(fields[..]);
}

fn part_dialect(book: const opc::Book&, kind: i64, strict: bool&) -> bool {
    let word = kind == opc::KIND_WORD;
    let sheet = kind == opc::KIND_SPREADSHEET;
    let main = if word { "word/document.xml" } else if sheet { "xl/workbook.xml" } else { "ppt/presentation.xml" };
    var name: u8[>..] = [];
    var ns: u8[>..] = [];
    if !xml_dom::root_info(opc::read(book,main),name,ns) { return false; }
    let regular = if word { markup::WORD_NS } else if sheet { markup::XL_NS } else { markup::PPT_NS };
    let alternate = if word { PART_WORD_STRICT }
        else if sheet { "http://purl.oclc.org/ooxml/spreadsheetml/main" }
        else { "http://purl.oclc.org/ooxml/presentationml/main" };
    strict = ns[..] == alternate;
    return strict || ns[..] == regular;
}

fn add_part_owner(book: opc::Book&, kind: i64, parent: const u8[:], strict: bool, created: CreatedPart&) -> const u8[:] {
    if kind == opc::KIND_WORD {
        if parent != "/" { return PART_PARENT; }
        created.parent.push('/');
        created.owner.append("word/document.xml");
        return "";
    }
    if !starts_with(parent,"/") { return "use.office.path_invalid"; }
    if parent == "/" { return PART_PARENT; }
    let sheet = kind == opc::KIND_SPREADSHEET;
    var members = SheetList { .. };
    if sheet {
        if !list_sheets(book,members) { return PART_INVALID; }
    } else if !list_slides(book,members) { return PART_INVALID; }
    for i in members.items.len {
        let name = sheet_name(members,i);
        let matches = if sheet { sheet_equal(parent[1..],name) } else { parent[1..] == name };
        if !matches { continue; }
        let part = sheet_part(members,i);
        if opc::index(book,part) < 0 { return PART_INVALID; }
        format(created.parent,"/",name);
        if sheet { return prepare_chart_drawing(book,part,strict,created.owner); }
        created.owner.append(part);
        return "";
    }
    let slash = find(parent[1..],"/")+1;
    if slash > 1 && slash+1 < parent.len {
        // Spreadsheet reads can synthesize a blank cell. Creation requires
        // an actual parent, so distinguish a missing cell from a wrong kind.
        let address = parent[slash+1..];
        let _,_,cell = formula::parse_a1(address);
        if sheet && cell {
            for i in members.items.len {
                if !sheet_equal(parent[1..slash],sheet_name(members,i)) { continue; }
                let src = opc::read(book,sheet_part(members,i));
                var cells: xml_dom::Span[>..] = [];
                if !xml_dom::find_spans_at_depth(src,"c",4,cells) { return PART_INVALID; }
                for span in cells {
                    let attrs = validation_attrs(src[span.start..span.end]);
                    if sheet_equal(xml_dom::get_attr(attrs,"r")[..],address) { return PART_PARENT; }
                }
            }
            return PART_MISSING;
        }
        var node: u8[>..] = [];
        if get_node_json(book,parent,0,node) { return PART_PARENT; }
    }
    return PART_MISSING;
}

fn add_part(book: opc::Book&, parent: const u8[:], part_type: const u8[:], text: const u8[:],
            created: CreatedPart&) -> const u8[:] {
    let kind = opc::detect_kind(book);
    let stem = formula::lower_ascii(part_type);
    let chart = stem[..] == "chart";
    if !chart && stem[..] != "header" && stem[..] != "footer" { return "use.cli.invalid_usage"; }
    if kind == opc::KIND_UNKNOWN || (kind != opc::KIND_WORD && !chart) { return PART_TYPE; }
    if (chart && text.len > 0) || !docx_search::valid_text(text) { return "use.cli.invalid_usage"; }
    if kind == opc::KIND_WORD {
        let invalid = word_part_dependencies(book);
        if invalid.len > 0 { return invalid; }
    }
    var strict = false;
    if !part_dialect(book,kind,strict) {
        return if kind == opc::KIND_WORD { "use.office.word_xml_invalid" } else { PART_DIALECT };
    }
    var next = opc::Book { .. };
    opc::clone_book(book,next);
    let issue = add_part_owner(next,kind,parent,strict,created);
    if issue.len > 0 { return issue; }
    let directory = if !chart { "word" } else if kind == opc::KIND_WORD { "word/charts" }
                    else if kind == opc::KIND_SPREADSHEET { "xl/charts" } else { "ppt/charts" };
    created.kind.append(stem[..]);
    created.part.append(allocate_part_key(next,directory,stem[..])[..]);
    var xml_data = str(opc::XML);
    var content: u8[>..] = [];
    if chart {
        content.append("drawingml.chart");
        let ns = if strict { "http://purl.oclc.org/ooxml/drawingml/chart" }
                 else { "http://schemas.openxmlformats.org/drawingml/2006/chart" };
        format(xml_data,"<c:chartSpace xmlns:c=\"",ns,"\"><c:chart><c:plotArea><c:layout/></c:plotArea></c:chart></c:chartSpace>");
    } else {
        format(content,"wordprocessingml.",stem[..]);
        let tag = if stem[..] == "header" { "w:hdr" } else { "w:ftr" };
        let ns = if strict { PART_WORD_STRICT } else { markup::WORD_NS };
        format(xml_data,"<",tag," xmlns:w=\"",ns,"\">");
        if text.len == 0 { xml_data.append("<w:p/>"); }
        else {
            xml_data.append("<w:p><w:r><w:t xml:space=\"preserve\">");
            xml::escape_text(text,xml_data);
            xml_data.append("</w:t></w:r></w:p>");
        }
        format(xml_data,"</",tag,">");
    }
    var position = 0;
    let error = add_owned_part(next,created.owner[..],created.part[..],stem[..],content[..],xml_data[..],strict,created.rid,position);
    if error.len > 0 { return error; }
    if created.parent.len > 1 { created.path.append(created.parent[..]); }
    format(created.path,"/",stem[..],"[",position,"]");
    opc::clone_book(next,book);
    return "";
}
