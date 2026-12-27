// A clipboard entry contains the selected slide, its private notes and the
// resources reachable from their relationships. Never include other slides.
namespace slide_arrange;
import std;
import koffice_opc;
import koffice_docx;
import koffice_xml;
import .slide_arrange_related;

fn capture_slide(book: const opc::Book&, page: i64, archive: u8[>..]&) -> bool {
    archive.clear();
    var slides = ooxml::SheetList { .. };
    if !ooxml::list_slides(book,slides) || page < 0 || page >= slides.items.len { return false; }
    let source = ooxml::sheet_part(slides,page);
    let first = opc::index(book,source);
    if first < 0 || !starts_with(source,"ppt/slides/") || rfind(source,"/") != "ppt/slides".len { return false; }
    var layout: u8[>..] = [];
    var layout_id: u8[>..] = [];
    var note: u8[>..] = [];
    var rid: u8[>..] = [];
    if !ooxml::annotation_part(book,source,"slideLayout",layout,layout_id) || layout.len == 0 ||
       !slide_edge(book,source,"notesSlide",note,rid) { return false; }
    if note.len > 0 {
        var owner: u8[>..] = [];
        var back: u8[>..] = [];
        if !starts_with(note[..],"ppt/notesSlides/") || rfind(note[..],"/") != "ppt/notesSlides".len ||
           !slide_edge(book,note[..],"slide",owner,back) || owner[..] != source { return false; }
    }

    var clip = opc::Book { .. };
    var seen: bool[>..] = [];
    seen.resize(book.parts.len,false);
    seen[first] = true;
    var queue: i64[>..] = [];
    queue.push(first);
    var at = 0;
    while at < queue.len {
        let key = opc::name(book,queue[at]);
        at++;
        if !opc::set_part(clip,key,opc::read(book,key)) { return false; }
        let rels = ooxml::table_rel_part(key);
        let data = opc::read(book,rels[..]);
        if data.len == 0 { continue; }
        if !opc::set_part(clip,rels[..],data) { return false; }
        var spans: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(data,"Relationship",2,spans) || spans.len > opc::MAX_PARTS { return false; }
        for span in spans {
            let link = data[span.start..span.end];
            let kind = ooxml::element_attr(link,"Type");
            let mode = ooxml::element_attr(link,"TargetMode");
            if mode[..] == "External" && edge_type(kind[..],"hyperlink") { continue; }
            if mode.len != 0 && mode[..] != "Internal" { return false; }
            let target = ooxml::table_rel_target(key,ooxml::element_attr(link,"Target")[..]);
            let owns = key == source && note.len > 0 && target[..] == note[..] && edge_type(kind[..],"notesSlide");
            let back = key == note[..] && target[..] == source && edge_type(kind[..],"slide");
            if !owns && !back && !shared_edge(kind[..],target[..]) { return false; }
            let index = opc::index(book,target[..]);
            if index < 0 { return false; }
            if !seen[index] { seen[index] = true; queue.push(index); }
        }
    }
    return opc::save_book(clip,archive);
}

// Only the page and its notes are cloned. Shared resources must still be the
// same in the target deck, including when a different tab uses the same paths.
fn shared_slide_resources(clip: const opc::Book&, target: const opc::Book&) -> bool {
    if clip.parts.len < 2 { return false; }
    let slide = opc::name(clip,0);
    let rels = ooxml::table_rel_part(slide);
    var note: u8[>..] = [];
    var rid: u8[>..] = [];
    if !ooxml::annotation_part(clip,slide,"notesSlide",note,rid) { return false; }
    let back = ooxml::table_rel_part(note[..]);
    for _,i in clip.parts {
        let key = opc::name(clip,i);
        if key == slide || key == rels[..] || (note.len > 0 && (key == note[..] || key == back[..])) { continue; }
        if opc::index(target,key) < 0 || opc::read(target,key) != opc::read(clip,key) { return false; }
        if !ends_with(key,".rels") {
            let links = ooxml::table_rel_part(key);
            if opc::index(clip,links[..]) < 0 && opc::index(target,links[..]) >= 0 { return false; }
        }
    }
    return true;
}
