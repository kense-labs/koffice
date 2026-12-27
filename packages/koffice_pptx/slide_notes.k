// Speaker notes are independent PresentationML parts. A slide's ordinal,
// numeric part name and notes part name need not agree.
namespace slide_notes;
import std;
import archive.zip;
import encoding.xml;
import koffice_opc;
import koffice_docx;
import .deck;
import koffice_xml;
import .slide_save;
import .slide_note_runs;

const LIMIT: i64 = 512;

fn rel_key(part: const u8[:]) -> u8[>..] {
    let at = rfind(part, "/") + 1;
    return str(part[..at], "_rels/", part[at..], ".rels");
}

// Resolve relative part URIs inside the package only, including the usual
// ../notesSlides/... path. Reject paths escaping the package root.
fn resolve(part: const u8[:], target: const u8[:], result: u8[>..]&) -> bool {
    if target.len == 0 || contains(target, '#') || contains(target, '?') { return false; }
    let root = target[0] == '/';
    if !root { result.append(part[..rfind(part,"/") + 1]); }
    var start = if root { 1 } else { 0 };
    for i in target.len + 1 {
        if i < start || (i < target.len && target[i] != '/') { continue; }
        let segment = target[start..i];
        start = i + 1;
        if segment == "." { continue; }
        if segment == ".." {
            if result.len == 0 { return false; }
            let n = rfind(result[..result.len-1],"/") + 1;
            result.resize(n,0);
        } else {
            if segment.len == 0 { return false; }
            result.append(segment);
            if i < target.len { result.push('/'); }
        }
    }
    return zip::is_safe_path(result[..]);
}

fn related(book: const opc::Book&, part: const u8[:], kind: const u8[:], path: u8[>..]&) -> bool {
    path.clear();
    let key = rel_key(part);
    if opc::index(book,key[..]) < 0 { return true; }
    let src = opc::read(book,key[..]);
    if !xml_dom::validate(src) { return false; }
    let rel_type = str(opc::R, "/", kind);
    var parser = xml::parser_new(src);
    loop {
        let tok = xml::next_token(parser);
        if tok.kind == xml::TOK_ERR { return false; }
        if tok.kind == xml::TOK_EOF { return true; }
        if tok.kind != xml::TOK_START_ELEM && tok.kind != xml::TOK_SELF_CLOSE { continue; }
        if xml_dom::local_name(src[tok.name_start..tok.name_start + tok.name_len]) != "Relationship" { continue; }
        let attrs = src[tok.data_start..tok.data_start + tok.data_len];
        if xml_dom::get_attr(attrs, "Type")[..] != rel_type[..] { continue; }
        if path.len > 0 || xml_dom::get_attr(attrs, "TargetMode", "Internal")[..] != "Internal" { return false; }
        let target = xml_dom::get_attr(attrs, "Target");
        if !resolve(part,target[..],path) || opc::index(book,path[..]) < 0 { return false; }
    }
}

fn body(src: const u8[:], result: xml_dom::Span&) -> bool {
    var root: u8[>..] = [];
    var ns: u8[>..] = [];
    if !xml_dom::root_info(src,root,ns) || root[..] != "notes" || ns[..] != markup::PPT_NS { return false; }
    var shapes: xml_dom::Span[>..] = [];
    var placeholders: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"sp",4,shapes) { return false; }
    for sp in shapes {
        let shape = src[sp.start..sp.end];
        if !xml_dom::find_spans_at_depth(shape,"ph",4,placeholders) { return false; }
        for ph in placeholders {
            let tag = shape[ph.start..ph.end];
            var parser = xml::parser_new(tag);
            let tok = xml::next_token(parser);
            let attrs = tag[tok.data_start..tok.data_start + tok.data_len];
            if xml_dom::get_attr(attrs,"type")[..] != "body" { continue; }
            if result.end != 0 { return false; }
            result = sp;
        }
    }
    return true;
}

fn read_note(book: const opc::Book&, slide: const u8[:], path: u8[>..]&, text: u8[>..]&) -> bool {
    text.clear();
    if !related(book,slide,"notesSlide",path) { return false; }
    if path.len == 0 { return true; }
    let src = opc::read(book,path[..]);
    var target = xml_dom::Span { .. };
    if !body(src,target) { return false; }
    if target.end == 0 { return true; }
    let shape = src[target.start..target.end];
    var tx: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(shape,"txBody",2,tx) || tx.len > 1 { return false; }
    if tx.len == 0 { return true; }
    let content = shape[tx[0].start..tx[0].end];
    var paragraphs: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(content,"p",2,paragraphs) { return false; }
    var line: u8[>..] = [];
    for p, i in paragraphs {
        if !xml_dom::extract_t_text(content[p.start..p.end],line) { return false; }
        if i > 0 { text.push('\n'); }
        text.append(line[..]);
        if text.len > LIMIT { break; }
    }
    return true;
}

fn load(book: const opc::Book&, deck: pptx::PresentationDeck&) -> bool {
    var slides = ooxml::SheetList { .. };
    if !ooxml::list_slides(book,slides) || slides.items.len != deck.slides.len { return false; }
    var path: u8[>..] = [];
    var text: u8[>..] = [];
    for i in slides.items.len {
        if !read_note(book,ooxml::sheet_part(slides,i),path,text) { return false; }
        deck.slides[i].notes.clear();
        // The deck has a fixed UTF-8 field. Preserve longer notes only in
        // the source part, and reject edits to them in both editable and set.
        if text.len <= LIMIT { deck.slides[i].notes.append(text[..]); }
    }
    return true;
}

fn editable(book: const opc::Book&, slide_idx: i64) -> bool {
    var slides = ooxml::SheetList { .. };
    if !ooxml::list_slides(book,slides) || slide_idx < 0 || slide_idx >= slides.items.len { return false; }
    var path: u8[>..] = [];
    var text: u8[>..] = [];
    return read_note(book,ooxml::sheet_part(slides,slide_idx),path,text) && text.len <= LIMIT;
}

fn paragraphs(text: const u8[:], out: u8[>..]&) {
    var start = 0;
    for i in text.len + 1 {
        if i < text.len && text[i] != '\n' { continue; }
        format(out,"<a:p xmlns:a=\"",markup::DRAW_NS,"\">");
        if i > start {
            out.append("<a:r><a:t>");
            xml::escape_text(text[start..i],out);
            out.append("</a:t></a:r>");
        }
        out.append("</a:p>");
        start = i + 1;
    }
}

fn new_body(id: i64, text: const u8[:]) -> u8[>..] {
    var out = str("<p:sp xmlns:p=\"",markup::PPT_NS,"\" xmlns:a=\"",markup::DRAW_NS,
        "\"><p:nvSpPr><p:cNvPr id=\"",id,"\" name=\"Notes\"/><p:cNvSpPr/><p:nvPr><p:ph type=\"body\" idx=\"1\"/>",
        "</p:nvPr></p:nvSpPr><p:spPr/><p:txBody><a:bodyPr/><a:lstStyle/>");
    paragraphs(text,out);
    out.append("</p:txBody></p:sp>");
    return out;
}

fn update(src: const u8[:], text: const u8[:], out: u8[>..]&) -> bool {
    var target = xml_dom::Span { .. };
    if !body(src,target) { return false; }
    if target.end == 0 {
        let id = slide_save::next_id(src,"cNvPr",2);
        if id < 2 { return false; }
        let added = new_body(id,text);
        return slide_save::insert_child(src,"spTree",3,added[..],out);
    }
    let shape = src[target.start..target.end];
    var tx: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(shape,"txBody",2,tx) || tx.len > 1 { return false; }
    var payload: u8[>..] = [];
    paragraphs(text,payload);
    if tx.len > 0 {
        let content = shape[tx[0].start..tx[0].end];
        var ps: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(content,"p",2,ps) { return false; }
        let at = target.start + tx[0].start;
        var plain = true;
        if !note_layout(src,target,at,at + content.len,plain) { return false; }
        if ps.len == 0 {
            let insert = target.start + tx[0].inner_end;
            format(out,src[..insert],payload[..],src[insert..]);
        } else if plain {
            format(out,src[..at + ps[0].start],payload[..],src[at + ps[ps.len-1].end..]);
        } else {
            var copied = 0;
            var start = 0;
            var line: u8[>..] = [];
            var canonical: u8[>..] = [];
            for para in ps {
                out.append(src[copied..at + para.start]);
                copied = at + para.end;
                let part = content[para.start..para.end];
                if !xml_dom::extract_t_text(part,line) || contains(line[..],'\n') { return false; }
                canonical.clear();
                paragraphs(line[..],canonical);
                if start > text.len {
                    // Only remove empty trailing paragraphs created by this writer.
                    if line.len != 0 || part != canonical[..] { return false; }
                    continue;
                }
                let next = find(text[start..],"\n");
                let until = if next < 0 { text.len } else { start + next };
                if part == canonical[..] { paragraphs(text[start..until],out); }
                else if !rewrite_note_line(part,text[start..until],out) { return false; }
                start = until + 1;
            }
            if start <= text.len { paragraphs(text[start..],out); }
            out.append(src[copied..]);
        }
        return xml_dom::validate(out[..]);
    }
    let body_xml = str("<p:txBody xmlns:p=\"",markup::PPT_NS,"\" xmlns:a=\"",markup::DRAW_NS,
        "\"><a:bodyPr/><a:lstStyle/>",payload[..],"</p:txBody>");
    var at = target.inner_end;
    if tx.len == 0 {
        var ext: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(shape,"extLst",2,ext) { return false; }
        if ext.len > 0 { at = target.start + ext[0].start; }
        format(out,src[..at],body_xml[..],src[at..]);
    } else {
        format(out,src[..target.start + tx[0].start],body_xml[..],src[target.start + tx[0].end..]);
    }
    return xml_dom::validate(out[..]);
}

fn relative(part: const u8[:], to: const u8[:]) -> u8[>..] {
    var common = 0;
    for i in min(part.len,to.len) {
        if part[i] != to[i] { break; }
        if part[i] == '/' { common = i + 1; }
    }
    var out: u8[>..] = [];
    for ch in part[common..] { if ch == '/' { out.append("../"); } }
    xml::escape_attr(to[common..],out);
    return out;
}

fn link(book: opc::Book&, part: const u8[:], kind: const u8[:], to: const u8[:]) -> i64 {
    let key = rel_key(part);
    let src = opc::read(book,key[..]);
    let id = if src.len == 0 { 1 } else { slide_save::next_id(src,"Relationship",1) };
    if id < 1 { return -1; }
    let rel = opc::relation(id,kind,relative(part,to));
    var out: u8[>..] = [];
    if src.len == 0 { out.append(opc::relations(rel[..])[..]); }
    else if !slide_save::insert_child(src,"Relationships",1,rel[..],out) { return -1; }
    if !opc::set_part(book,key[..],out[..]) { return -1; }
    return id;
}

fn allocate(book: const opc::Book&, stem: const u8[:], key: u8[>..]&) -> bool {
    let types = opc::read(book,slide_save::TYPES);
    for i in opc::MAX_PARTS {
        key.clear();
        format(key,"ppt/",stem,"s/",stem,i + 1,".xml");
        if opc::index(book,key[..]) < 0 && opc::index(book,rel_key(key[..])) < 0 && find(types,key[..]) < 0 {
            return true;
        }
    }
    return false;
}

fn register_part(book: opc::Book&, key: const u8[:], kind: const u8[:], content: const u8[:]) -> bool {
    let ct = opc::override(key,kind);
    var types: u8[>..] = [];
    return xml_dom::validate(content) &&
        slide_save::insert_child(opc::read(book,slide_save::TYPES),"Types",1,ct[..],types) &&
        opc::set_part(book,key,content) && opc::set_part(book,slide_save::TYPES,types[..]);
}

fn notes_tree(text: const u8[:]) -> u8[>..] {
    return str("<p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/>",
        "</p:nvGrpSpPr><p:grpSpPr/><p:sp><p:nvSpPr><p:cNvPr id=\"2\" name=\"Slide image\"/>",
        "<p:cNvSpPr/><p:nvPr><p:ph type=\"sldImg\"/></p:nvPr></p:nvSpPr><p:spPr/></p:sp>",
        new_body(3,text)[..],"</p:spTree></p:cSld>");
}

fn ensure_master(book: opc::Book&, key: u8[>..]&) -> bool {
    if !related(book,slide_save::PRES,"notesMaster",key) { return false; }
    if key.len > 0 { return true; }
    if !allocate(book,"notesMaster",key) { return false; }
    let master = str(opc::XML,"<p:notesMaster xmlns:p=\"",markup::PPT_NS,"\" xmlns:a=\"",markup::DRAW_NS,"\">",
        notes_tree("")[..],"<p:clrMap bg1=\"lt1\" tx1=\"dk1\" bg2=\"lt2\" tx2=\"dk2\" accent1=\"accent1\" ",
        "accent2=\"accent2\" accent3=\"accent3\" accent4=\"accent4\" accent5=\"accent5\" accent6=\"accent6\" ",
        "hlink=\"hlink\" folHlink=\"folHlink\"/></p:notesMaster>");
    if !register_part(book,key[..],"presentationml.notesMaster",master[..]) { return false; }
    // Reuse the deck theme when present. A minimal theme-free KOffice deck
    // inherits the consumer's defaults.
    var theme: u8[>..] = [];
    for part, i in book.parts {
        let name = opc::name(book,i);
        if !part.deleted && starts_with(name,"ppt/theme/") && ends_with(name,".xml") {
            theme.append(name);
            break;
        }
    }
    if theme.len > 0 && link(book,key[..],"theme",theme[..]) < 0 { return false; }
    let id = link(book,slide_save::PRES,"notesMaster",key[..]);
    if id < 1 { return false; }
    let pres = opc::read(book,slide_save::PRES);
    let item = str("<p:notesMasterId xmlns:p=\"",markup::PPT_NS,"\" xmlns:r=\"",opc::R,"\" r:id=\"rId",id,"\"/>");
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(pres,"notesMasterIdLst",2,spans) { return false; }
    var out: u8[>..] = [];
    if spans.len > 0 {
        if spans.len != 1 || trim(pres[spans[0].inner_start..spans[0].inner_end]).len != 0 { return false; }
        if !slide_save::insert_child(pres,"notesMasterIdLst",2,item[..],out) { return false; }
    } else {
        if !xml_dom::find_spans_at_depth(pres,"presentation",1,spans) || spans.len != 1 { return false; }
        var at = spans[0].inner_start;
        if !xml_dom::find_spans_at_depth(pres,"sldMasterIdLst",2,spans) { return false; }
        if spans.len > 0 { at = spans[0].end; }
        format(out,pres[..at],"<p:notesMasterIdLst xmlns:p=\"",markup::PPT_NS,"\">",
            item[..],"</p:notesMasterIdLst>",pres[at..]);
    }
    return xml_dom::validate(out[..]) && opc::set_part(book,slide_save::PRES,out[..]);
}

fn create(book: opc::Book&, slide: const u8[:], text: const u8[:]) -> bool {
    var master: u8[>..] = [];
    var key: u8[>..] = [];
    if !ensure_master(book,master) || !allocate(book,"notesSlide",key) { return false; }
    let notes = str(opc::XML,"<p:notes xmlns:p=\"",markup::PPT_NS,"\" xmlns:a=\"",markup::DRAW_NS,"\">",
        notes_tree(text)[..],"<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:notes>");
    return register_part(book,key[..],"presentationml.notesSlide",notes[..]) &&
        link(book,slide,"notesSlide",key[..]) > 0 && link(book,key[..],"slide",slide) > 0 &&
        link(book,key[..],"notesMaster",master[..]) > 0;
}

fn set(book: opc::Book&, slide_idx: i64, text: const u8[:]) -> bool {
    if text.len > LIMIT || !docx_search::valid_text(text) { return false; }
    var slides = ooxml::SheetList { .. };
    if !ooxml::list_slides(book,slides) || slide_idx < 0 || slide_idx >= slides.items.len { return false; }
    let slide = ooxml::sheet_part(slides,slide_idx);
    var path: u8[>..] = [];
    var old: u8[>..] = [];
    if !read_note(book,slide,path,old) || old.len > LIMIT { return false; }
    if old[..] == text { return true; }
    // Stage the entire relationship update before publishing any part.
    var tmp = opc::Book { .. };
    opc::clone_book(book,tmp);
    if path.len == 0 {
        if !create(tmp,slide,text) { return false; }
    } else {
        var output: u8[>..] = [];
        if !update(opc::read(tmp,path[..]),text,output) || !opc::set_part(tmp,path[..],output[..]) { return false; }
    }
    var check: u8[>..] = [];
    if !read_note(tmp,slide,path,check) || check[..] != text { return false; }
    opc::clone_book(tmp,book);
    return true;
}
