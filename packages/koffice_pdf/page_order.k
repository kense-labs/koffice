// PDF page identity is shared by the page tree, annotations, vector commands
// and evidence overlays. Resolve the complete index map before modifying any.
namespace pdf;
import std;
import koffice_policy;
import .pdf;

fn can_change_page_order(doc: const PdfDocument&) -> bool {
    return doc.valid && doc.insert_allowed && doc.order_allowed && doc.pages.len <= 4096;
}

fn mapped_page(index: i64, to: const i64[:]) -> i64 {
    return if index >= 0 && index < to.len { to[index] } else { -1 };
}

// A shortened order deletes the omitted pages. Keep the selected page if
// possible, or follow the next surviving page when the selected one is gone.
fn set_page_order(doc: PdfDocument&, order: const i64[:]) -> bool {
    // Source-free models have no catalog or external page references.
    if doc.source.len > 0 && !can_change_page_order(doc) { return false; }
    let count = doc.pages.len;
    let removing = order.len < count;
    if order.len == 0 || order.len > count || (removing && !policy::pdf_delete_page_allowed(count)) { return false; }
    var to: i64[>..] = [];
    var next: PdfPage[>..] = [];
    to.resize(count,-1);
    for old,i in order {
        if old < 0 || old >= count || to[old] >= 0 { return false; }
        to[old] = i;
        next.push(doc.pages[old]);
    }
    var active = mapped_page(doc.active_page,to[..]);
    if active < 0 {
        active = order.len-1;
        for old,i in order {
            if old > doc.active_page { active = i; break; }
        }
    }
    doc.pages.clear();
    doc.pages.append(next[..]);
    for &anno in doc.annotations {
        anno.page_index = mapped_page(anno.page_index,to[..]);
        if anno.page_index < 0 { anno.deleted = true; }
    }
    for &cmd in doc.draw_cmds { cmd.page_index = mapped_page(cmd.page_index,to[..]); }
    for &ev in doc.evidence {
        ev.page_index = mapped_page(ev.page_index,to[..]);
        if ev.page_index < 0 { ev.active = false; }
    }
    if removing {
        doc.undo_ops.clear();
        doc.redo_ops.clear();
    }
    doc.active_page = active;
    doc.dirty = true;
    return true;
}

fn swap_pages(doc: PdfDocument&, a: i64, b: i64) -> bool {
    if a < 0 || b < 0 || a >= doc.pages.len || b >= doc.pages.len || a == b { return false; }
    var order: i64[>..] = [];
    for i in doc.pages.len { order.push(if i == a { b } else if i == b { a } else { i }); }
    return set_page_order(doc,order[..]);
}

fn delete_pages(doc: PdfDocument&, indexes: const i64[:]) -> bool {
    if indexes.len == 0 || indexes.len >= doc.pages.len { return false; }
    var removed: bool[>..] = [];
    removed.resize(doc.pages.len,false);
    for page in indexes {
        if page < 0 || page >= removed.len || removed[page] { return false; }
        removed[page] = true;
    }
    var order: i64[>..] = [];
    for i in removed.len { if !removed[i] { order.push(i); } }
    return set_page_order(doc,order[..]);
}

fn delete_page(doc: PdfDocument&, page_idx: i64) -> bool {
    let indexes: i64[1] = [page_idx];
    return delete_pages(doc,indexes[..]);
}
