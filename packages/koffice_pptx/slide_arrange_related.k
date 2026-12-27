// PresentationML owns each slide's speaker notes in both directions.
// Never leave a duplicate pointing at its source's editable notes part.
namespace slide_arrange;
import std;
import koffice_opc;
import koffice_docx;
import koffice_xml;
import .slide_notes;

fn edge_type(kind: const u8[:], role: const u8[:]) -> bool {
    return kind == str(opc::R,"/",role)[..] || kind == str(ooxml::PART_R_STRICT,"/",role)[..];
}

// The local editor only shares the conventional resource parts. A declared
// image relationship alone must not pull another slide into a selection.
fn shared_edge(kind: const u8[:], path: const u8[:]) -> bool {
    if edge_type(kind,"image") {
        return starts_with(path,"ppt/media/") && rfind(path,"/") == "ppt/media".len;
    }
    if !ends_with(path,".xml") { return false; }
    if edge_type(kind,"slideLayout") { return starts_with(path,"ppt/slideLayouts/") && rfind(path,"/") == "ppt/slideLayouts".len; }
    if edge_type(kind,"slideMaster") { return starts_with(path,"ppt/slideMasters/") && rfind(path,"/") == "ppt/slideMasters".len; }
    if edge_type(kind,"notesMaster") { return starts_with(path,"ppt/notesMasters/") && rfind(path,"/") == "ppt/notesMasters".len; }
    return edge_type(kind,"theme") && starts_with(path,"ppt/theme/") && rfind(path,"/") == "ppt/theme".len;
}

fn slide_edge(book: const opc::Book&, part: const u8[:], role: const u8[:],
              target: u8[>..]&, id: u8[>..]&) -> bool {
    let data = opc::read(book,ooxml::table_rel_part(part)[..]);
    if data.len == 0 { return true; }
    var links: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(data,"Relationship",2,links) || links.len > opc::MAX_PARTS { return false; }
    var ids: u8[>..] = [];
    var seen: i64[>..] = [];
    for item in links {
        let edge = data[item.start..item.end];
        let key = ooxml::element_attr(edge,"Id");
        if key.len == 0 { return false; }
        ids.append(key[..]);
        seen.push(ids.len);
        let kind = ooxml::element_attr(edge,"Type");
        let mode = ooxml::element_attr(edge,"TargetMode");
        let to = ooxml::element_attr(edge,"Target");
        if to.len == 0 { return false; }
        if mode[..] == "External" && edge_type(kind[..],"hyperlink") { continue; }
        if mode.len > 0 && mode[..] != "Internal" { return false; }
        let path = ooxml::table_rel_target(part,to[..]);
        if path.len == 0 || opc::index(book,path[..]) < 0 { return false; }
        if edge_type(kind[..],role) {
            if id.len > 0 { return false; }
            id.append(key[..]);
            target.append(path[..]);
        } else if !shared_edge(kind[..],path[..]) || (!edge_type(kind[..],"image") &&
            !edge_type(kind[..],if role == "slide" { "notesMaster" } else { "slideLayout" })) {
            return false;
        }
    }
    return ooxml::unique_keys(ids[..],seen[..]);
}

fn retarget_slide_edge(book: opc::Book&, part: const u8[:], id: const u8[:], target: const u8[:]) -> bool {
    let key = ooxml::table_rel_part(part);
    let data = opc::read(book,key[..]);
    var links: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(data,"Relationship",2,links) { return false; }
    for span in links {
        if ooxml::element_attr(data[span.start..span.end],"Id")[..] != id { continue; }
        var attrs = ooxml::ViewProperties { .. };
        var xml: u8[>..] = [];
        ooxml::view_property(attrs,"Target",ooxml::part_relative_target(part,target)[..]);
        ooxml::comment_patch(data,span,attrs,"",xml);
        return ooxml::annotation_replace(book,key[..],span,xml[..]);
    }
    return false;
}

fn copy_slide_edges(book: const opc::Book&, stage: opc::Book&, source: const u8[:], dest: const u8[:]) -> bool {
    var note: u8[>..] = [];
    var rid: u8[>..] = [];
    if !slide_edge(book,source,"notesSlide",note,rid) { return false; }
    if note.len == 0 { return true; }
    var owner: u8[>..] = [];
    var back: u8[>..] = [];
    var copy: u8[>..] = [];
    // All other supported links keep their targets because each copy is
    // created in the original directory. Do not move relative links.
    if !starts_with(note[..],"ppt/notesSlides/") || rfind(note[..],"/") != "ppt/notesSlides".len ||
       !slide_edge(book,note[..],"slide",owner,back) || owner[..] != source ||
       !slide_notes::allocate(stage,"notesSlide",copy) ||
       !slide_notes::register_part(stage,copy[..],"presentationml.notesSlide",opc::read(book,note[..])) ||
       !opc::set_part(stage,ooxml::table_rel_part(copy[..])[..],opc::read(book,ooxml::table_rel_part(note[..])[..])) {
        return false;
    }
    return retarget_slide_edge(stage,dest,rid[..],copy[..]) && retarget_slide_edge(stage,copy[..],back[..],dest);
}

fn remove_slide_note(stage: opc::Book&, source: const u8[:]) -> bool {
    var note: u8[>..] = [];
    var rid: u8[>..] = [];
    if !ooxml::annotation_part(stage,source,"notesSlide",note,rid) { return false; }
    if note.len == 0 { return true; }
    var path: u8[>..] = [];
    var owner: u8[>..] = [];
    var back: u8[>..] = [];
    return slide_notes::related(stage,source,"notesSlide",path) && path[..] == note[..] &&
        slide_edge(stage,note[..],"slide",owner,back) && owner[..] == source &&
        ooxml::annotation_unlink(stage,source,rid[..],note[..]) && opc::index(stage,note[..]) < 0;
}
