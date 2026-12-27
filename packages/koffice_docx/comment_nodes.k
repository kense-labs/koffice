namespace ooxml;
import std;
import koffice_formula;
import koffice_opc;
import koffice_xml;
import .annotation_parts;

fn comment_path(path: const u8[:]) -> bool {
    let last = path[rfind(path,"/")+1..];
    return rfind(path,"/") > 0 && (last == "comment" || starts_with(last,"comment["));
}

fn comment_properties(kind: i64, source: const u8[:], props: ViewProperties&,
                      text: u8[>..]&, authors: const u8[:], author_spans: const xml_dom::Span[:]) -> bool {
    if kind == opc::KIND_WORD {
        view_copy(props,source,"id","id");
        view_copy(props,source,"author","author");
        view_copy(props,source,"initials","initials");
        view_copy(props,source,"date","date");
        return word_view_text(source,text);
    }
    view_copy(props,source,"authorId","authorId");
    if kind == opc::KIND_SPREADSHEET {
        let index,ok = parse_int(view_value(props,"authorId"));
        if ok && index >= 0 && index < author_spans.len {
            let span = author_spans[index];
            view_property(props,"author",view_leaf(authors[span.start..span.end])[..],true);
        }
        view_property(props,"ref",formula::upper_ascii(view_attr(source,"ref")[..])[..]);
        return xml_dom::extract_t_text(source,text);
    }
    for sp in author_spans {
        let item = authors[sp.start..sp.end];
        if view_attr(item,"id")[..] != view_value(props,"authorId") { continue; }
        view_copy(props,item,"name","author");
        view_copy(props,item,"initials","initials");
        break;
    }
    view_copy(props,source,"idx","index");
    view_copy(props,source,"dt","date");
    let pos = view_first(source,"pos");
    view_copy(props,pos,"x","xEmu");
    view_copy(props,pos,"y","yEmu");
    text.append(view_leaf(view_first(source,"text"))[..]);
    return true;
}

fn comment_nodes(book: const opc::Book&, target: const u8[:], filters: const u8[:], limit: i64,
                 out: u8[>..]&, count: i64&) -> bool {
    var plan = SelectorPlan { .. };
    var tree = SelectorTree { .. };
    return visit_comment_nodes(book,target,filters,limit,out,count,plan,tree);
}

fn visit_comment_nodes(book: const opc::Book&, target: const u8[:], filters: const u8[:], limit: i64,
                       out: u8[>..]&, count: i64&, plan: const SelectorPlan&, tree: SelectorTree&) -> bool {
    let kind = opc::detect_kind(book);
    let word = kind == opc::KIND_WORD;
    let slides = kind == opc::KIND_PRESENTATION;
    var owners = SheetList { .. };
    if !annotation_owners(book,owners) { return false; }
    var report = Inspection { limit: 0, .. };
    if word && limit > 0 {
        let doc = opc::read(book,"word/document.xml");
        if !inspect_word_blocks(book,report,view_first(doc,"body"),"word/document.xml","/body",0) { return false; }
    }
    var author_part: u8[>..] = [];
    if slides { author_part.append(view_related_part(book,"ppt/presentation.xml","/commentAuthors")[..]); }
    for _,i in owners.items {
        let owner = sheet_part(owners,i);
        let name = sheet_name(owners,i);
        let key = view_related_part(book,owner,"/comments");
        if key.len == 0 { continue; }
        let src = opc::read(book,key[..]);
        let authors = if slides { opc::read(book,author_part[..]) } else { src };
        var author_spans: xml_dom::Span[>..] = [];
        var comments: xml_dom::Span[>..] = [];
        if !word && !xml_dom::find_spans_at_depth(authors,if slides { "cmAuthor" } else { "author" },
                                               if slides { 2 } else { 3 },author_spans) { return false; }
        if !xml_dom::find_spans_at_depth(src,if slides { "cm" } else { "comment" },
                                        if word || slides { 2 } else { 3 },comments) { return false; }
        if plan.branches.len == 0 && target.len == 0 && filters.len == 0 && count >= limit { count += comments.len; continue; }
        for sp,j in comments {
            let source = src[sp.start..sp.end];
            var path: u8[>..] = [];
            if word { format(path,"/comments/comment[",j+1,"]"); }
            else if slides { format(path,"/",name,"/comment[",j+1,"]"); }
            else { format(path,"/",name,"/",formula::upper_ascii(view_attr(source,"ref")[..])[..],"/comment"); }
            if target.len > 0 && target != path[..] { continue; }
            var props = ViewProperties { .. };
            view_property(props,"part",key[..]);
            if !word { view_property(props,"ownerPart",owner); }
            var text: u8[>..] = [];
            if !comment_properties(kind,source,props,text,authors,author_spans[..]) { return false; }
            if word { word_comment_anchor(report,props); }
            if plan.branches.len > 0 {
                var node: u8[>..] = [];
                slide_node(node,path[..],"comment","comment",text[..],0,"",props);
                if !selector_index(node[..],tree,0) { return false; }
                tree.nodes[1].last = if j+1 == comments.len { 1 } else { 0 };
                selector_collect(node[..],tree,plan,limit,out,count,1);
                selector_reset(tree,1);
                continue;
            }
            if !slide_node_matches(filters,j+1,path[..],"comment",text[..],props) { continue; }
            if count < limit { slide_node(out,path[..],"comment","comment",text[..],0,"",props); }
            count++;
            if target.len > 0 { return true; }
        }
    }
    return target.len == 0;
}

fn word_comment_anchor(report: const Inspection&, props: ViewProperties&) {
    let id = view_value(props,"id");
    for anchor in report.anchors {
        if report.at[anchor.start..anchor.path] == id {
            view_property(props,"anchoredTo",report.at[anchor.path..anchor.end]);
            break;
        }
    }
}

struct SheetComment {
    key: i64,
    span: xml_dom::Span,
    emitted: bool = false,
}

root struct SheetNotes {
    part: u8[>..] = [],
    comments: SheetComment[>..] = [],
    order: i64[>..] = [],
    authors: xml_dom::Span[>..] = [],
}

fn sheet_comments(src: const u8[:], notes: SheetNotes&) -> bool {
    if src.len == 0 { return true; }
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"author",3,notes.authors) ||
       !xml_dom::find_spans_at_depth(src,"comment",3,spans) { return false; }
    for span,i in spans {
        let address = view_attr(src[span.start..span.end],"ref");
        let r,c,ok = formula::parse_a1(address[..]);
        if !ok { return false; }
        notes.comments.push(SheetComment { key: r*16384+c, span: span, .. });
        notes.order.push(i);
    }
    if notes.order.len > 1 {
        sort(notes.order[..]) { a,b => notes.comments[a].key < notes.comments[b].key }
    }
    return true;
}

fn sheet_note_start(notes: const SheetNotes&, key: i64) -> i64 {
    var start = 0;
    var end = notes.order.len;
    while start < end {
        let mid = (start+end)/2;
        if notes.comments[notes.order[mid]].key < key { start = mid+1; } else { end = mid; }
    }
    return start;
}

fn read_sheet_notes(book: const opc::Book&, owner: const u8[:], notes: SheetNotes&) -> bool {
    notes.part.append(view_related_part(book,owner,"/comments")[..]);
    return notes.part.len == 0 || sheet_comments(opc::read(book,notes.part[..]),notes);
}

fn sheet_comment_node(book: const opc::Book&, owner: const u8[:], sheet: const u8[:],
                      notes: const SheetNotes&, item: SheetComment, out: u8[>..]&) -> bool {
    let src = opc::read(book,notes.part[..]);
    var props = ViewProperties { .. };
    view_property(props,"part",notes.part[..]);
    view_property(props,"ownerPart",owner);
    var text: u8[>..] = [];
    let source = src[item.span.start..item.span.end];
    if !comment_properties(opc::KIND_SPREADSHEET,source,props,text,src,notes.authors[..]) { return false; }
    let path = str("/",sheet,"/",view_value(props,"ref"),"/comment");
    slide_node(out,path[..],"comment","comment",text[..],0,"",props);
    return true;
}

fn attach_sheet_notes(book: const opc::Book&, owner: const u8[:], sheet: const u8[:], notes: SheetNotes&,
                      key: i64, render: bool, children: u8[>..]&, count: i64&) -> bool {
    var i = sheet_note_start(notes,key);
    while i < notes.order.len {
        let index = notes.order[i];
        let item = notes.comments[index];
        if item.key != key { break; }
        if render && !sheet_comment_node(book,owner,sheet,notes,item,children) { return false; }
        notes.comments[index].emitted = true;
        count++;
        i++;
    }
    return true;
}
