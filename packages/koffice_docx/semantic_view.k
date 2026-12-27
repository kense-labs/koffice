// Text, outline and statistics consume the same bounded subtrees as query.
// A nested table contributes all its nodes to statistics, but its visible
// text is already part of the outer table's text block.
namespace ooxml;
import std;
import json;
import koffice_opc;
import koffice_xml;
import koffice_grapheme;
import .selector_nodes;

const TEXT_VIEW: i64 = 1;
const OUTLINE_VIEW: i64 = 2;
const STATS_VIEW: i64 = 3;

struct ViewMetric {
    key: u8[..48] = "",
    count: i64 = 0,
}

root struct SemanticView {
    mode: i64 = 0,
    kind: i64 = 0,
    entries: u8[>..] = [],
    text: u8[>..] = [],
    counts: ViewMetric[>..] = [],
    nodes: i64 = 0,
    formulas: i64 = 0,
    characters: i64 = 0,
    words: i64 = 0,
    blocks: i64 = 0,
    flat: bool = false,
}

fn semantic_view(book: const opc::Book&, mode: const u8[:], result: u8[>..]&, human: u8[>..]&, flat: bool = false) -> bool {
    result.clear();
    human.clear();
    let kind = opc::detect_kind(book);
    let request = if mode == "text" { TEXT_VIEW } else if mode == "outline" { OUTLINE_VIEW }
                  else if mode == "stats" { STATS_VIEW } else { 0 };
    if request == 0 { return false; }
    var view = SemanticView { mode:request,kind:kind,flat:flat && request == TEXT_VIEW,.. };
    var plan = SelectorPlan { .. };
    var tree = SelectorTree { .. };
    var total = 0;
    // Flat action sessions expose one block per direct Word paragraph or
    // slide, including empty ones, and join spreadsheet values without paths.
    if view.flat && kind == opc::KIND_WORD {
        let doc = opc::read(book,"word/document.xml");
        var paragraphs: xml_dom::Span[>..] = [];
        if !word_body_spans(doc,"p",paragraphs) { return false; }
        for sp,i in paragraphs {
            var text: u8[>..] = [];
            if !xml_dom::extract_t_text(doc[sp.start..sp.end],text) { return false; }
            text_entry(view,str("/body/p[",i+1,"]")[..],text[..]);
        }
    } else if kind == opc::KIND_WORD {
        let outline = request == OUTLINE_VIEW;
        let stats = request == STATS_VIEW;
        var word = WordQuery { body:outline, paragraphs:true, inlines:stats, tables:true,
                               rows:outline || stats, cells:outline || stats, .. };
        var root: u8[>..] = [];
        append_node_json(root,"/","document","document","",0);
        if !query_word_root(book,root[..],word,tree,plan,0,result,total,view) { return false; }
        if stats {
            var comments = 0;
            if !comment_nodes(book,"","",0,result,comments) { return false; }
            if comments > 0 { record_metric(view,"comment",comments); }
        }
    } else if kind == opc::KIND_SPREADSHEET {
        var sheets = SheetList { .. };
        if !list_sheets(book,sheets) || !read_workbook(book,sheets,plan,0,result,total,view) { return false; }
    } else if kind == opc::KIND_PRESENTATION {
        var slides = SheetList { .. };
        if !list_slides(book,slides) { return false; }
        if request == STATS_VIEW { record_metric(view,"presentation",1); }
        for i in slides.items.len {
            var page: u8[>..] = [];
            var text: u8[>..] = [];
            if view.flat {
                if !xml_dom::extract_t_text(opc::read(book,sheet_part(slides,i)),text) { return false; }
                text_entry(view,str("/slide[",i+1,"]")[..],text[..]);
                continue;
            }
            selector_reset(tree,0);
            if !slide_tree_node(book,slides,i,if request == TEXT_VIEW { 0 } else { 127 },page,text) ||
               !selector_index(page[..],tree) || !project_nodes(tree,0,view) { return false; }
        }
    } else { return false; }
    if request == STATS_VIEW {
        finish_statistics(view,result,human);
    } else {
        human.append(view.text[..]);
        if request == TEXT_VIEW {
            format(result,"{\"kind\":\"",opc::kind_name(kind),"\",\"text\":");
            json::format_string(result,view.text[..]);
            format(result,",\"blocks\":[",view.entries[..],"]}");
        } else { format(result,"[",view.entries[..],"]"); }
    }
    return result.len <= opc::MAX_INFLATED;
}

fn view_text_json(book: const opc::Book&, out: u8[>..]&) -> bool {
    var human: u8[>..] = [];
    return semantic_view(book,"text",out,human);
}

fn view_outline_json(book: const opc::Book&, out: u8[>..]&) -> bool {
    var human: u8[>..] = [];
    return semantic_view(book,"outline",out,human);
}

fn view_stats_json(book: const opc::Book&, out: u8[>..]&) -> bool {
    var human: u8[>..] = [];
    return semantic_view(book,"stats",out,human);
}

fn collect_semantics(src: const u8[:], tree: const SelectorTree&, plan: const SelectorPlan&, limit: i64,
                     out: u8[>..]&, total: i64&, first: i64, view: SemanticView&) -> bool {
    if view.mode > 0 { return project_nodes(tree,first,view); }
    selector_collect(src,tree,plan,limit,out,total,first);
    return true;
}

fn outline_kind(kind: i64, tag: const u8[:]) -> bool {
    if kind == opc::KIND_WORD {
        return tag == "body" || tag == "paragraph" || tag == "table" || tag == "table-row" || tag == "table-cell";
    }
    if kind == opc::KIND_SPREADSHEET { return tag == "worksheet" || tag == "row"; }
    return tag == "slide" || tag == "shape" || tag == "placeholder" ||
           tag == "picture" || tag == "table" || tag == "chart";
}

fn project_nodes(tree: const SelectorTree&, first: i64, view: SemanticView&) -> bool {
    for i in first..tree.nodes.len {
        let tag = selector_get(tree,i,"type");
        let path = selector_get(tree,i,"path");
        let text = selector_get(tree,i,"text");
        if view.mode == STATS_VIEW {
            record_metric(view,tag,1);
            if selector_get(tree,i,"formula",true).len > 0 { view.formulas++; }
        }
        if view.mode == OUTLINE_VIEW {
            if !outline_kind(view.kind,tag) { continue; }
            var level = 0;
            var parent = tree.nodes[i].parent;
            while parent >= 0 {
                if outline_kind(view.kind,selector_get(tree,parent,"type")) { level++; }
                parent = tree.nodes[parent].parent;
            }
            outline_entry(view,path,tag,level,text);
        } else if view.kind == opc::KIND_SPREADSHEET && tag == "cell" {
            let value = view_number(text,if view.flat { "" } else { selector_get(tree,i,"numberFormat",true) });
            text_entry(view,path,value[..]);
        } else if view.kind == opc::KIND_WORD && (tag == "table" || tag == "paragraph") && text.len > 0 {
            var parent = tree.nodes[i].parent;
            while parent >= 0 && selector_get(tree,parent,"type") != "table" { parent = tree.nodes[parent].parent; }
            if parent < 0 { text_entry(view,path,text); }
        } else if view.kind == opc::KIND_PRESENTATION && tag == "slide" && text.len > 0 {
            text_entry(view,path,text);
        }
        if view.text.len + view.entries.len > opc::MAX_INFLATED { return false; }
    }
    return true;
}

fn text_entry(view: SemanticView&, path: const u8[:], text: const u8[:]) {
    let sheet = !view.flat && view.kind == opc::KIND_SPREADSHEET;
    if view.mode == STATS_VIEW {
        if view.blocks > 0 { view.characters++; }
        var space = true;
        if sheet {
            measure_view_text(view,path,space);
            view.characters++;
            if space { view.words++; }
            space = false;
        }
        measure_view_text(view,text,space);
    } else {
        if view.blocks > 0 {
            if !view.flat || (view.text.len > 0 && text.len > 0) { view.text.push('\n'); }
            view.entries.push(',');
        }
        if sheet { format(view.text,path,"="); }
        view.text.append(text);
        view.entries.append("{\"path\":");
        json::format_string(view.entries,path);
        view.entries.append(",\"text\":");
        json::format_string(view.entries,text);
        view.entries.push('}');
    }
    view.blocks++;
}

// Native Office counts Unicode scalar values. The editor still uses
// extended grapheme clusters for cursor movement and selection.
fn measure_view_text(view: SemanticView&, text: const u8[:], space: bool&) {
    each_utf8(text) { cp =>
        view.characters++;
        let white = (grapheme::traits(cp) & 128) != 0;
        if space && !white { view.words++; }
        space = white;
    }
}

fn node_label(tag: const u8[:]) -> u8[>..] {
    var result: u8[>..] = [];
    var upper = true;
    for ch in tag {
        if ch == '-' { upper = true; continue; }
        result.push(if upper && ch >= 'a' && ch <= 'z' { ch-32 } else { ch });
        upper = false;
    }
    return result;
}

fn outline_entry(view: SemanticView&, path: const u8[:], tag: const u8[:], level: i64, text: const u8[:]) {
    if view.entries.len > 0 { view.entries.push(','); view.text.push('\n'); }
    view.entries.append("{\"path\":");
    json::format_string(view.entries,path);
    format(view.entries,",\"type\":\"",tag,"\",\"level\":",level,",\"text\":");
    json::format_string(view.entries,text);
    view.entries.push('}');
    for i in level { view.text.append("  "); }
    format(view.text,path," (",node_label(tag)[..],") ");
    for ch in text {
        if ch == '\n' { view.text.append("\\n"); }
        else {
            if ch == '"' || ch == '\\' { view.text.push('\\'); }
            view.text.push(ch);
        }
    }
}

fn record_metric(view: SemanticView&, tag: const u8[:], n: i64) {
    view.nodes += n;
    for item,i in view.counts {
        if item.key[..] == tag { view.counts[i].count += n; return; }
    }
    var item = ViewMetric { count:n,.. };
    item.key.append(tag);
    view.counts.push(item);
}

fn metric(view: const SemanticView&, key: const u8[:]) -> i64 {
    for item in view.counts { if item.key[..] == key { return item.count; } }
    return 0;
}

fn finish_statistics(view: const SemanticView&, out: u8[>..]&, human: u8[>..]&) {
    format(human,view.nodes," nodes, ",view.words," words, ",view.characters," characters");
    format(out,"{\"kind\":\"",opc::kind_name(view.kind),"\",\"nodeCount\":",view.nodes,
           ",\"characterCount\":",view.characters,",\"wordCount\":",view.words,
           ",\"paragraphCount\":",metric(view,"paragraph"),",\"tableCount\":",metric(view,"table"),
           ",\"rowCount\":",metric(view,"row")+metric(view,"table-row"),
           ",\"cellCount\":",metric(view,"cell")+metric(view,"table-cell"),
           ",\"sheetCount\":",metric(view,"worksheet"),",\"slideCount\":",metric(view,"slide"),
           ",\"shapeCount\":",metric(view,"shape")+metric(view,"placeholder"),
           ",\"pictureCount\":",metric(view,"picture"),",\"formulaCount\":",view.formulas,",\"byType\":{");
    for item,i in view.counts {
        if i > 0 { out.push(','); }
        format(out,"\"",node_label(item.key[..])[..],"\":",item.count);
    }
    out.append("}}");
}
