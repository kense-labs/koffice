// Word numbers runs across a paragraph, including the runs inside every
// hyperlink. Hyperlinks have their own one-based index within the paragraph.
namespace ooxml;
import std;
import json;
import koffice_xml;
import koffice_opc;
import koffice_formula;
import .word_inline;

fn word_run_node(src: const u8[:], path: const u8[:], value: const u8[:], out: u8[>..]&,
                 attrs: const u8[:] = "") -> bool {
    var info: u8[>..] = [];
    if view_first(src,"blip",0).len > 0 {
        var props = ViewProperties { .. };
        word_picture_fields(src,props);
        picture_node(path,props,out);
        return true;
    }
    if !run_format(src,info,attrs) { return false; }
    append_node_json(out,path,"r","run",value[..],0,"",info[..]);
    return true;
}

fn word_inline_run(paragraph: const u8[:], path: const u8[:], run: WordInline, content: const WordInlines&,
                   attrs: const u8[:], out: u8[>..]&) -> bool {
    let src = paragraph[run.start..run.end];
    let value = content.text[run.first..run.last];
    if run.scope_len == 0 { return word_run_node(src,path,value,out,attrs); }
    var scope: u8[>..] = [];
    for decl in content.scopes[run.scope_off..run.scope_off+run.scope_len] {
        format(scope,paragraph[decl.start..decl.end]," ");
    }
    scope.append(attrs);
    return word_run_node(src,path,value,out,scope[..]);
}

fn word_hyperlink_node(book: const opc::Book&, owner: const u8[:], src: const u8[:], path: const u8[:],
                       content: const WordInlines&, index: i64, depth: i64, out: u8[>..]&, attrs: const u8[:] = "") -> bool {
    let link = content.items[index];
    var props = ViewProperties { .. };
    word_link_properties(book,owner,src[link.start..link.end],props);
    var info: u8[>..] = [];
    for field in props.fields { format_property(info,field.key[..],field_value(props,field)); }
    if info.len > 0 { info.push('}'); }
    var children: u8[>..] = [];
    if depth > 0 {
        for i in link.children {
            let run = content.items[index+1+i];
            if i > 0 { children.push(','); }
            let target = str(path,"/r[",run.number,"]");
            if !word_inline_run(src,target[..],run,content,attrs,children) { return false; }
        }
    }
    append_node_json(out,path,"hyperlink","hyperlink",content.text[link.first..link.last],link.children,children[..],info[..]);
    return true;
}

fn word_paragraph_node(book: const opc::Book&, owner: const u8[:], src: const u8[:], path: const u8[:],
                       requested: const u8[:], depth: i64, text: u8[>..]&, out: u8[>..]&, attrs: const u8[:] = "") -> bool {
    var content = WordInlines { .. };
    var story: u8[>..] = [];
    if attrs.len == 0 { story = word_story_attrs(opc::read(book,owner)); }
    let scope = if attrs.len == 0 { story[..] } else { attrs };
    if !word_inlines(src,scope,content) { return false; }
    text.clear();
    text.append(content.text[..]);
    if depth < 0 { return true; }
    let paragraph = requested.len == 0 || requested == path;
    var children: u8[>..] = [];
    for item,i in content.items {
        if paragraph && depth == 0 { break; }
        if paragraph && item.link > 0 && item.number > 0 { continue; }
        var target = str(path);
        if item.link > 0 { format(target,"/hyperlink[",item.link,"]"); }
        if item.number > 0 { format(target,"/r[",item.number,"]"); }
        if !paragraph && requested != target[..] { continue; }
        if paragraph && children.len > 0 { children.push(','); }
        if item.number == 0 {
            if !paragraph { return word_hyperlink_node(book,owner,src,target[..],content,i,depth,out,scope); }
            if !word_hyperlink_node(book,owner,src,target[..],content,i,depth-1,children,scope) { return false; }
        } else {
            if !paragraph { return word_inline_run(src,target[..],item,content,scope,out); }
            if !word_inline_run(src,target[..],item,content,scope,children) { return false; }
        }
    }
    if !paragraph { return false; }
    var info: u8[>..] = [];
    var props = ViewProperties { .. };
    let style = src[content.style.start..content.style.end];
    let alignment = src[content.alignment.start..content.alignment.end];
    word_view_style(book,style,props);
    view_copy(props,alignment,"val","alignment");
    for field in props.fields { format_property(info,field.key[..],field_value(props,field)); }
    if info.len > 0 { info.push('}'); }
    append_node_json(out,path,"p","paragraph",text[..],content.count,children[..],info[..],"",view_attr(style,"val","\x00")[..]);
    return true;
}

fn word_paragraph_get(book: const opc::Book&, target: const u8[:], depth: i64, out: u8[>..]&) -> bool {
    let start = find(target,"/p[");
    let slash = if target.len > 1 { find(target[1..],"/")+1 } else { 0 };
    if start < 0 || slash <= 0 { return false; }
    let finish = find(target[start..],"]");
    if finish <= 3 { return false; }
    let path = target[..start+finish+1];
    let story = target[..slash];
    let part = word_story_part(book,story);
    if part.len == 0 { return false; }
    let src = opc::read(book,part[..]);
    var paragraph = xml_dom::Span { .. };
    var attrs: u8[>..] = [];
    if !word_location_with_attrs(src,story,path[slash+1..],paragraph,attrs) { return false; }
    var text: u8[>..] = [];
    return word_paragraph_node(book,part[..],src[paragraph.start..paragraph.end],path,target,depth,text,out,attrs[..]);
}

fn word_story_node(book: const opc::Book&, owner: const u8[:], path: const u8[:], depth: i64, out: u8[>..]&,
                   filters: const u8[:] = "", index: i64 = 1) -> bool {
    var text: u8[>..] = [];
    var children: u8[>..] = [];
    var count = 0;
    if !word_story_content(book,owner,path,depth,text,children,count) { return false; }
    var info: u8[>..] = [];
    format_property(info,"part",owner);
    info.push('}');
    let label = if path == "/body" { "body" } else if starts_with(path,"/header[") { "header" } else { "footer" };
    if filters.len > 0 {
        var props = ViewProperties { .. };
        view_property(props,"part",owner);
        if !slide_node_matches(filters,index,path,label,text[..],props) { return true; }
    }
    append_node_json(out,path,label,label,text[..],count,children[..],info[..]);
    return true;
}

fn word_story_content(book: const opc::Book&, owner: const u8[:], path: const u8[:], depth: i64,
                      text: u8[>..]&, children: u8[>..]&, count: i64&) -> bool {
    let doc = opc::read(book,owner);
    let attrs = word_story_attrs(doc);
    let src = if path == "/body" { view_first(doc,"body") } else { doc };
    var items: xml_dom::Span[>..] = [];
    if !view_children(src,items) { return false; }
    count = 0;
    var p = 0;
    var tables = 0;
    text.clear();
    children.clear();
    for item in items {
        let fragment = src[item.start..item.end];
        let tag = view_tag(fragment);
        if (tag != "p" && tag != "tbl") || !word_fragment(fragment,attrs[..]) { continue; }
        if count > 0 { text.push('\n'); }
        count++;
        if children.len > 0 { children.push(','); }
        var value: u8[>..] = [];
        if tag == "p" {
            p++;
            if !word_paragraph_node(book,owner,fragment,str(path,"/p[",p,"]")[..],"",depth-1,value,children) { return false; }
        } else {
            tables++;
            if !table_node(book,owner,fragment,str(path,"/tbl[",tables,"]")[..],depth-1,value,children) { return false; }
        }
        text.append(value[..]);
    }
    return true;
}

fn word_extra_stories(book: const opc::Book&, selector: const u8[:], limit: i64, depth: i64,
                      out: u8[>..]&, total: i64&) -> bool {
    var plan = SelectorPlan { .. };
    var tree = SelectorTree { .. };
    var query = WordQuery { .. };
    if selector.len > 0 {
        if !selector_plan(selector,plan) { return false; }
        word_interest(plan,query);
        var root: u8[>..] = [];
        append_node_json(root,"/","document","document","",0);
        if !selector_index(root[..],tree) { return false; }
    }
    var view = SemanticView { .. };
    return visit_word_stories(book,depth,out,total,query,tree,plan,limit,view);
}

fn visit_word_stories(book: const opc::Book&, depth: i64, out: u8[>..]&, total: i64&, query: WordQuery&,
                      tree: SelectorTree&, plan: const SelectorPlan&, limit: i64, view: SemanticView&) -> bool {
    let rels = opc::read(book,"word/_rels/document.xml.rels");
    var cursor = view_cursor(rels);
    var last_header = 0;
    var last_footer = 0;
    if query.last {
        var scan = view_cursor(rels);
        loop {
            let item = view_next(scan);
            if item.len == 0 { break; }
            let kind = element_attr(item,"Type");
            if ends_with(kind[..],"/header") { last_header = scan.pos; }
            if ends_with(kind[..],"/footer") { last_footer = scan.pos; }
        }
    }
    var headers = 0;
    var footers = 0;
    loop {
        let rel = view_next(cursor);
        if rel.len == 0 { break; }
        let kind = element_attr(rel,"Type");
        let header = ends_with(kind[..],"/header");
        if !header && !ends_with(kind[..],"/footer") { continue; }
        if header { headers++; } else { footers++; }
        if element_attr(rel,"TargetMode")[..] == "External" { continue; }
        let owner = table_rel_target("word/document.xml",element_attr(rel,"Target")[..]);
        let src = opc::read(book,owner[..]);
        if src.len == 0 { continue; }
        let path = str(if header { "/header[" } else { "/footer[" },if header { headers } else { footers },"]");
        if plan.branches.len == 0 && view.mode == 0 {
            total++;
            if depth < 0 { continue; }
            if out.len > 0 { out.push(','); }
            if !word_story_node(book,owner[..],path[..],depth,out) { return false; }
        } else if !xml_dom::validate(src) || !word_story_query(book,owner[..],src,path[..],query,tree,plan,limit,out,total,
                                  cursor.pos == (if header { last_header } else { last_footer }),view) {
            return false;
        }
    }
    return true;
}
