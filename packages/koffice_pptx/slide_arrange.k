// The original XML is immutable while both content and relationships are
// staged. A failed edit cannot leave a half-created slide in the caller.
namespace slide_arrange;
import std;
import koffice_opc;
import koffice_docx;
import koffice_xml;
import .slide_arrange_index;
import .slide_arrange_parts;

fn edit(book: opc::Book&, op: const u8[:], source: const u8[:], parent: const u8[:],
        placement: ooxml_rich::BlockPosition, other: const u8[:], result: u8[>..]&,
        second: u8[>..]&, changed: bool&, related: bool = false, clipboard: const u8[:] = "") -> const u8[:] {
    changed = false;
    result.clear();
    second.clear();
    if opc::detect_kind(book) != opc::KIND_PRESENTATION { return UNSUPPORTED; }
    let swap = op == "swap";
    let copy = op == "copy";
    let remove = op == "remove";
    if !swap && !copy && !remove && op != "move" { return UNSUPPORTED; }
    var target = Target { .. };
    var peer = Target { .. };
    if !parse_target(source,target) { return MISSING; }
    let pages = target.role == 0;
    if clipboard.len != 0 && (!pages || !copy || !related) { return UNSUPPORTED; }
    if swap {
        if !parse_target(other,peer) { return MISSING; }
        if pages != (peer.role == 0) { return UNSUPPORTED; }
        if !pages && peer.page != target.page { return PARENT; }
    }
    if parent.len > 0 {
        if pages {
            if parent != "/" && parent != "/presentation" { return PARENT; }
        } else if parent != str("/slide[",target.page,"]")[..] { return PARENT; }
    }
    var slides = ooxml::SheetList { .. };
    if !ooxml::list_slides(book,slides) { return INVALID; }
    if target.page > slides.items.len { return MISSING; }
    let part = ooxml::sheet_part(slides,target.page-1);
    let key = if pages { DECK } else { part };
    let src = opc::read(book,key);
    var items: Item[>..] = [];
    var end = 0;
    if !read_items(src,pages,items,end) || (pages && items.len != slides.items.len) { return INVALID; }
    let index = item_index(items[..],target);
    if index < 0 { return MISSING; }
    let item = items[index];
    let fragment = src[item.start..item.end];
    var stage = opc::Book { .. };
    opc::clone_book(book,stage);
    var out: u8[>..] = [];
    var order: i64[>..] = [];
    for i in items.len { if swap || copy || i != index { order.push(i); } }
    if remove {
        if pages {
            if related && (slides.items.len == 1 || !remove_slide_note(stage,part)) { return UNSUPPORTED; }
            let issue = remove_page(stage,part,fragment);
            if issue.len > 0 { return issue; }
        } else if target.role != 1 || ooxml::view_first(fragment,"ph",0).len > 0 { return UNSUPPORTED; }
        format(out,src[..item.start],src[item.end..]);
        result.append(source);
    } else if swap {
        let b = item_index(items[..],peer);
        if b < 0 { return MISSING; }
        order[b] = index;
        order[index] = b;
        item_path(items[..],order[..],b,target.page,result);
        item_path(items[..],order[..],index,target.page,second);
        if index == b { return ""; }
        let left = items[min(index,b)];
        let right = items[max(index,b)];
        format(out,src[..left.start],src[right.start..right.end],src[left.end..right.start],
               src[left.start..left.end],src[right.end..]);
    } else {
        var duplicate: u8[>..] = [];
        if copy {
            let issue = if pages { copy_page(book,stage,slides,target.page,fragment,duplicate,related,clipboard) }
                        else { copy_shape(src,fragment,duplicate) };
            if issue.len > 0 { return issue; }
        }
        var slot = 0;
        let issue = resolve_slot(items[..],order[..],target,index,placement,copy,slot);
        if issue.len > 0 { return issue; }
        let at = if slot == order.len { end } else { items[order[slot]].start };
        order.push(index);
        var j = order.len-1;
        while j > slot { order[j] = order[j-1]; j--; }
        order[slot] = index;
        item_path(items[..],order[..],slot,target.page,result);
        if copy { format(out,src[..at],duplicate[..],src[at..]); }
        else if at < item.start { format(out,src[..at],fragment,src[at..item.start],src[item.end..]); }
        else if at >= item.end { format(out,src[..item.start],src[item.end..at],fragment,src[at..]); }
        else { return INVALID; }
    }
    if out[..] == src { return ""; }
    if !xml_dom::validate(out[..]) || !opc::set_part(stage,key,out[..]) { return INVALID; }
    if remove && !pages {
        let issue = remove_shape_links(stage,part,fragment);
        if issue.len > 0 { return issue; }
    }
    if pages {
        var verify = ooxml::SheetList { .. };
        if !ooxml::list_slides(stage,verify) || verify.items.len != order.len { return INVALID; }
        for i in verify.items.len {
            if opc::index(stage,ooxml::sheet_part(verify,i)) < 0 { return INVALID; }
        }
    }
    changed = true;
    opc::clone_book(stage,book);
    return "";
}
