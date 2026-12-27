namespace ooxml;
import std;
import encoding.xml;
import koffice_xml;
import koffice_opc;

fn word_view_text(src: const u8[:], out: u8[>..]&) -> bool {
    var parser = xml::parser_new(src);
    var text = false;
    loop {
        let t = xml::next_token(parser);
        if t.kind == xml::TOK_ERR { return false; }
        if t.kind == xml::TOK_EOF { return true; }
        if t.kind == xml::TOK_END_ELEM { text = false; continue; }
        if t.kind == xml::TOK_TEXT && text {
            if !xml::unescape(src[t.data_start..t.data_start+t.data_len],out) { return false; }
        } else if t.kind == xml::TOK_CDATA && text { out.append(src[t.data_start..t.data_start+t.data_len]); }
        if t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE { continue; }
        let tag = xml_dom::local_name(src[t.name_start..t.name_start+t.name_len]);
        text = t.kind == xml::TOK_START_ELEM && (tag == "t" || tag == "delText" || tag == "instrText");
        if tag == "tab" { out.push('\t'); }
        if tag == "br" || tag == "cr" { out.push('\n'); }
        if tag == "noBreakHyphen" { out.append("‑"); }
        if tag == "softHyphen" { out.append("\xc2\xad"); }
    }
}

fn word_view_style(book: const opc::Book&, style: const u8[:], props: ViewProperties&) {
    let id = view_attr(style,"val");
    if id.len == 0 { return; }
    props.style.append(id[..]);
    let src = opc::read(book,"word/styles.xml");
    var spans: xml_dom::Span[>..] = [];
    if src.len == 0 || !xml_dom::find_spans_at_depth(src,"style",2,spans) { return; }
    for span in spans {
        let item = src[span.start..span.end];
        if view_attr(item,"styleId")[..] == id[..] {
            view_copy(props,view_first(item,"name"),"val","styleName");
            return;
        }
    }
}

fn word_link_properties(book: const opc::Book&, owner: const u8[:], src: const u8[:], props: ViewProperties&) {
    view_copy(props,src,"tooltip","tooltip");
    view_copy(props,src,"history","history");
    view_copy(props,src,"docLocation","docLocation");
    view_copy(props,src,"tgtFrame","targetFrame");
    let anchor = view_attr(src,"anchor","\x00");
    if anchor[..] != "\x00" {
        view_property(props,"targetKind","internal");
        view_property(props,"target",anchor[..],true);
        return;
    }
    let id = view_attr(src,"id");
    view_property(props,"relationshipId",id[..]);
    var rel = HyperlinkRel { .. };
    if !read_hyperlink_rel(book,owner,id[..],rel) || rel.kind[..] != "hyperlink" { return; }
    view_property(props,"targetKind",if rel.external { "external" } else { "internal" });
    if rel.external { view_property(props,"target",rel.target[..]); }
    else { view_property(props,"target",table_rel_target(owner,rel.target[..])[..]); }
}

struct WordRunScope {
    attrs: const u8[:][..128] = [],
}

fn word_view_scope(scope: WordRunScope, element: const u8[:]) -> WordRunScope {
    var child = scope;
    let local = validation_attrs(element);
    if find(local,"xmlns") >= 0 { child.attrs.push(local); }
    return child;
}

fn word_view_bindings(scope: const WordRunScope&) -> u8[>..] {
    var out: u8[>..] = [];
    var i = scope.attrs.len;
    while i > 0 {
        i--;
        format(out,scope.attrs[i]," ");
    }
    return out;
}

recursive fn inspect_word_inline(book: const opc::Book&, report: Inspection&, src: const u8[:], owner: const u8[:],
                       path: const u8[:], level: i64, run: i64&, inherited: WordRunScope) -> bool {
    let scope = word_view_scope(inherited,src);
    var cursor = view_cursor(src);
    var links = 0;
    loop {
        let child = view_next(cursor);
        if child.len == 0 { break; }
        let tag = view_tag(child);
        if tag == "fldSimple" || tag == "sdt" || tag == "sdtContent" || tag == "smartTag" || tag == "ins" || tag == "del" {
            if !inspect_word_inline(book,report,child,owner,path,level,run,scope) { return false; }
            continue;
        }
        if tag != "r" && tag != "hyperlink" { continue; }
        if tag == "r" && view_first(child,"commentReference").len > 0 { continue; }
        if tag == "hyperlink" {
            links++;
            var target: u8[..4096] = "";
            format(target,path,"/hyperlink[",links,"]");
            {
                var props = ViewProperties { .. };
                var text: u8[>..] = [];
                if !word_view_text(child,text) { return false; }
                word_link_properties(book,owner,child,props);
                inspect_entry(book,report,target[..],"Hyperlink",level,text[..],props,owner);
            }
            if !inspect_word_inline(book,report,child,owner,target[..],level+1,run,scope) { return false; }
            continue;
        }
        var props = ViewProperties { .. };
        var text: u8[>..] = [];
        if !word_view_text(child,text) { return false; }
        run++;
        if !report.issues && report.count >= report.limit { report.count++; continue; }
        let blip = view_first(child,"blip",0);
        if report.issues && blip.len == 0 { continue; }
        var info: u8[>..] = [];
        if !run_format(child,info,word_view_bindings(scope)[..]) || !view_format(props,info[..]) { return false; }
        if blip.len > 0 { word_picture_fields(child,props,false); }
        inspect_entry(book,report,str(path,"/r[",run,"]")[..],if blip.len > 0 { "Picture" } else { "Run" },
                      level,text[..],props,owner);
    }
    return true;
}

recursive fn inspect_word_table(book: const opc::Book&, report: Inspection&, src: const u8[:], owner: const u8[:],
                      path: const u8[:], level: i64, inherited: WordRunScope) -> bool {
    let scope = word_view_scope(inherited,src);
    {
        var props = ViewProperties { .. };
        var text: u8[>..] = [];
        var children: u8[>..] = [];
        if !table_node(book,owner,src,path,-1,text,children) { return false; }
        word_view_style(book,view_first(view_first(src,"tblPr"),"tblStyle"),props);
        inspect_entry(book,report,path,"Table",level,text[..],props,owner);
    }
    var rows = view_cursor(src);
    var r = 0;
    loop {
        let row = view_next(rows);
        if row.len == 0 { break; }
        if view_tag(row) != "tr" { continue; }
        r++;
        let row_scope = word_view_scope(scope,row);
        var cells = view_cursor(row);
        var c = 0;
        loop {
            let cell = view_next(cells);
            if cell.len == 0 { break; }
            if view_tag(cell) != "tc" { continue; }
            c++;
            var target: u8[..4096] = "";
            format(target,path,"/tr[",r,"]/tc[",c,"]");
            if !inspect_word_blocks_scoped(book,report,cell,owner,target[..],level+1,row_scope) { return false; }
        }
    }
    return true;
}

fn inspect_word_blocks(book: const opc::Book&, report: Inspection&, src: const u8[:], owner: const u8[:],
                       path: const u8[:], level: i64) -> bool {
    var scope = WordRunScope { .. };
    let story = word_story_attrs(opc::read(book,owner));
    scope.attrs.push(story[..]);
    return inspect_word_blocks_scoped(book,report,src,owner,path,level,scope);
}

recursive fn inspect_word_blocks_scoped(book: const opc::Book&, report: Inspection&, src: const u8[:], owner: const u8[:],
                       path: const u8[:], level: i64, inherited: WordRunScope) -> bool {
    let scope = word_view_scope(inherited,src);
    var cursor = view_cursor(src);
    var p = 0;
    var tables = 0;
    loop {
        let section = view_next(cursor);
        if section.len == 0 { break; }
        let tag = view_tag(section);
        if tag == "tbl" {
            tables++;
            var target: u8[..4096] = "";
            format(target,path,"/tbl[",tables,"]");
            if !inspect_word_table(book,report,section,owner,target[..],level,scope) { return false; }
        }
        if tag != "p" { continue; }
        p++;
        let target = str(path,"/p[",p,"]");
        if !report.issues && owner == "word/document.xml" { inspect_anchor(report,section,target[..]); }
        if !report.issues && report.count < report.limit {
            var text: u8[>..] = [];
            if !word_view_text(section,text) { return false; }
            var props = ViewProperties { .. };
            let properties = view_first(section,"pPr");
            if properties.len > 0 {
                word_view_style(book,view_first(properties,"pStyle"),props);
                view_copy(props,view_first(properties,"jc"),"val","alignment");
                let list = view_first(properties,"numPr");
                view_copy(props,view_first(list,"numId"),"val","numId");
                view_copy(props,view_first(list,"ilvl"),"val","numLevel");
                let bidi = view_first(properties,"bidi");
                if bidi.len > 0 {
                    let val = view_attr(bidi,"val","1");
                    view_property(props,"direction",if val[..] == "false" || val[..] == "0" || val[..] == "off" { "ltr" } else { "rtl" });
                }
            }
            inspect_entry(book,report,target[..],"Paragraph",level,text[..],props,owner);
        } else if !report.issues { report.count++; }
        var runs = 0;
        if !inspect_word_inline(book,report,section,owner,target[..],level+1,runs,scope) { return false; }
    }
    return true;
}

fn inspect_word(book: const opc::Book&, report: Inspection&) -> bool {
    let owner = "word/document.xml";
    let src = opc::read(book,owner);
    var items: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"body",2,items) || items.len != 1 { return false; }
    let body = src[items[0].start..items[0].end];
    if !inspect_word_blocks(book,report,body,owner,"/body",0) { return false; }
    if !report.issues && !inspect_word_comments(book,report) { return false; }
    let rels = opc::read(book,"word/_rels/document.xml.rels");
    if rels.len == 0 { return true; }
    if !xml_dom::find_spans_at_depth(rels,"Relationship",2,items) { return false; }
    var headers = 0;
    var footers = 0;
    for item in items {
        let rel = rels[item.start..item.end];
        let kind = element_attr(rel,"Type");
        let header = ends_with(kind[..],"/header");
        if !header && !ends_with(kind[..],"/footer") { continue; }
        if header { headers++; } else { footers++; }
        if element_attr(rel,"TargetMode")[..] == "External" { continue; }
        let part = table_rel_target(owner,element_attr(rel,"Target")[..]);
        let story = opc::read(book,part[..]);
        if story.len == 0 { continue; }
        let path = str(if header { "/header[" } else { "/footer[" },if header { headers } else { footers },"]");
        var props = ViewProperties { .. };
        var text: u8[>..] = [];
        var children: u8[>..] = [];
        var count = 0;
        if !word_story_content(book,part[..],path[..],0,text,children,count) { return false; }
        inspect_entry(book,report,path[..],if header { "Header" } else { "Footer" },0,text[..],props,part[..]);
        if !inspect_word_blocks(book,report,story,part[..],path[..],1) { return false; }
    }
    return true;
}
