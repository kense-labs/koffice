// Shared body mutation primitives. Address only canonical paths that get can
// resolve and publish a part only after resolving the resulting node.
namespace word_edit;
import std;
import .word_rewrite;
import koffice_xml;
import koffice_opc;
import .semantic;

const DOCUMENT: const u8[:] = "word/document.xml";
const MISSING: const u8[:] = "use.office.node_not_found";
const INVALID: const u8[:] = "use.office.path_invalid";
const PATH: const u8[:] = "use.office.mutation_path_unsupported";
const TYPE: const u8[:] = "use.office.mutation_type_unsupported";
const XML_ERROR: const u8[:] = "use.office.word_xml_invalid";

fn lookup(src: const u8[:], path: const u8[:], span: xml_dom::Span&, attrs: u8[>..]&) -> const u8[:] {
    if path.len < 2 || path[0] != '/' || ends_with(path,"/") || find(path,"//") >= 0 { return INVALID; }
    if path != "/body" && !starts_with(path,"/body/") { return PATH; }
    let relative = if path.len == 5 { "" } else { path[6..] };
    if relative.len > 0 {
        for segment in split(relative,'/') {
            let tag = ooxml::named_base(segment);
            if tag == "table" || tag == "cell" || tag == "paragraph" || tag == "run" { return MISSING; }
            if tag != "tbl" && tag != "tr" && tag != "tc" && tag != "p" && tag != "hyperlink" { return PATH; }
            if tag == segment { return MISSING; }
            if ooxml::parse_one_based_index(segment,str(tag,"[")[..]) < 1 { return INVALID; }
        }
    }
    if !ooxml::word_location_with_attrs(src,"/body",relative,span,attrs) { return MISSING; }
    return "";
}

fn store(book: opc::Book&, updated: const u8[:], target: const u8[:], node: u8[>..]&, depth: i64) -> const u8[:] {
    if !xml_dom::validate(updated) { return XML_ERROR; }
    var staged = opc::Book { .. };
    opc::clone_book(book,staged);
    if !opc::set_part(staged,DOCUMENT,updated) { return XML_ERROR; }
    node.clear();
    if !ooxml::get_node_json(staged,target,depth,node) { return MISSING; }
    opc::clone_book(staged,book);
    return "";
}

// Section properties can also be nested in pPr. Only the body's own
// sectPr terminates the body. A cell keeps its last paragraph after tables.
fn insert_block(src: const u8[:], parent: xml_dom::Span, attrs: const u8[:], entry: const u8[:],
                out: u8[>..]&) -> bool {
    let fragment = src[parent.start..parent.end];
    let cell = ooxml::view_tag(fragment) == "tc";
    var ends: xml_dom::Span[>..] = [];
    if !ooxml::word_children(fragment,attrs,if cell { "p" } else { "sectPr" },ends) { return false; }
    if ends.len > 0 {
        let index = if cell { ends.len-1 } else { 0 };
        let pos = parent.start+ends[index].start;
        format(out,src[..pos],entry,src[pos..]);
    } else if cell {
        let block_xml = str(entry,"<",xml_dom::tag_prefix(fragment),"p/>");
        ooxml::insert_word_child(src,parent,block_xml[..],out);
    } else { ooxml::insert_word_child(src,parent,entry,out); }
    return true;
}
