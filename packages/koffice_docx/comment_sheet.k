// Classic SpreadsheetML comments have two representations. The comment list
// carries text and authors. Its VML note carries the cell's visible indicator.
namespace ooxml;
import std;
import encoding.xml;
import koffice_opc;
import koffice_xml;
import koffice_formula;

const VML_CONFLICT: const u8[:] = "use.office.spreadsheet_vml_conflict";
const VML_NAMES: const u8[:] = """xmlns:v="urn:schemas-microsoft-com:vml" xmlns:o="urn:schemas-microsoft-com:office:office" xmlns:x="urn:schemas-microsoft-com:office:excel" """;

fn write_sheet_comment(book: opc::Book&, owner: const u8[:], key: const u8[:], address: const u8[:],
                       index: i64, add: bool, edit: const CommentEdit&) -> const u8[:] {
    var author = -1;
    if edit.author.len > 0 {
        let src = opc::read(book,key);
        var authors: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(src,"author",3,authors) { return ANNOTATION_INVALID; }
        for span,i in authors {
            if view_leaf(src[span.start..span.end])[..] == edit.author[..] { author = i; break; }
        }
        if author < 0 {
            author = authors.len;
            let p = xml_dom::tag_prefix(view_first(src,"authors"));
            var entry: u8[>..] = [];
            format(entry,"<",p,"author>");
            xml::escape_text(edit.author[..],entry);
            format(entry,"</",p,"author>");
            if !annotation_append(book,key,"authors",2,entry[..]) { return ANNOTATION_INVALID; }
        }
    }
    let src = opc::read(book,key);
    if !add {
        var items: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(src,"comment",3,items) || index >= items.len { return ANNOTATION_INVALID; }
        var attrs = ViewProperties { .. };
        if author >= 0 { view_property(attrs,"authorId",str(author)[..]); }
        return update_note_text(book,key,items[index],attrs,edit.text[..]);
    }
    let p = xml_dom::tag_prefix(view_first(src,"commentList"));
    var entry: u8[>..] = [];
    format(entry,"<",p,"comment ref=\"",address,"\" authorId=\"",author,"\"><",p,"text><",p,"t>");
    xml::escape_text(edit.text[..],entry);
    format(entry,"</",p,"t></",p,"text></",p,"comment>");
    if !annotation_append(book,key,"commentList",2,entry[..]) { return ANNOTATION_INVALID; }
    return sheet_comment_note(book,owner,address,false);
}

fn note_reference(book: opc::Book&, sheet: const u8[:], rid: const u8[:], remove: bool) -> bool {
    let src = opc::read(book,sheet);
    var refs: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"legacyDrawing",2,refs) || refs.len > 1 { return false; }
    if refs.len == 1 {
        let item = refs[0];
        if view_attr(src[item.start..item.end],"id")[..] != rid { return false; }
        return !remove || annotation_replace(book,sheet,item,"");
    }
    if remove { return true; }
    let later: const u8[:][7] = ["legacyDrawingHF","picture","oleObjects","controls","webPublishItems","tableParts","extLst"];
    var at = -1;
    for tag in later {
        if !xml_dom::find_spans_at_depth(src,tag,2,refs) { return false; }
        if refs.len > 0 && (at < 0 || at > refs[0].start) { at = refs[0].start; }
    }
    var edited: u8[>..] = [];
    var fragment: u8[>..] = [];
    format(fragment,"legacyDrawing xmlns:r=\"",hyperlink_rel_ns(book),"\" r:id=\"");
    xml::escape_attr(rid,fragment);
    fragment.append("\"/>");
    return part_insert(src,"worksheet",fragment[..],at,edited) && opc::set_part(book,sheet,edited[..]);
}

fn sheet_comment_note(book: opc::Book&, owner: const u8[:], address: const u8[:], remove: bool) -> const u8[:] {
    let row,col,ok = formula::parse_a1(address);
    if !ok { return ANNOTATION_PARENT; }
    var part: u8[>..] = [];
    var rid: u8[>..] = [];
    if !annotation_part(book,owner,"vmlDrawing",part,rid) { return VML_CONFLICT; }
    if part.len == 0 {
        if remove { return ""; }
        let body = str("<xml ",VML_NAMES,"><o:shapelayout v:ext=\"edit\"><o:idmap v:ext=\"edit\" data=\"1\"/></o:shapelayout>",
            "<v:shapetype id=\"_x0000_t202\" coordsize=\"21600,21600\" o:spt=\"202\" path=\"m,l,21600r21600,l21600,xe\">",
            "<v:stroke joinstyle=\"miter\"/><v:path gradientshapeok=\"t\" o:connecttype=\"rect\"/></v:shapetype></xml>");
        let error = create_annotation_part(book,owner,"vmlDrawing","xl/drawings/vmlDrawing",".vml",
                     "application/vnd.openxmlformats-officedocument.vmlDrawing",body[..],part,rid);
        if error.len > 0 { return error; }
    }
    if !remove && !note_reference(book,owner,rid[..],false) { return VML_CONFLICT; }
    let src = opc::read(book,part[..]);
    var shapes: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"shape",2,shapes) { return VML_CONFLICT; }
    var id = 1024;
    for span in shapes {
        let shape = src[span.start..span.end];
        let name = view_attr(shape,"id");
        if starts_with(name[..],"_x0000_s") {
            let n,valid = parse_int(name[8..]);
            if valid { id = max(n,id); }
        }
        let data = view_first(shape,"ClientData");
        if view_attr(data,"ObjectType")[..] != "Note" || view_leaf(view_first(data,"Row"))[..] != str(row)[..] ||
           view_leaf(view_first(data,"Column"))[..] != str(col)[..] { continue; }
        if !remove { return VML_CONFLICT; }
        if shapes.len == 1 && view_first(src,"group",0).len == 0 {
            if !note_reference(book,owner,rid[..],true) || !annotation_unlink(book,owner,rid[..],part[..]) { return VML_CONFLICT; }
        } else if !annotation_replace(book,part[..],span,"") { return VML_CONFLICT; }
        return "";
    }
    if remove { return ""; }
    if id >= 4294967295 { return "use.office.spreadsheet_vml_id_exhausted"; }
    let note = str("<v:shape ",VML_NAMES,"id=\"_x0000_s",id+1,"\" type=\"#_x0000_t202\" ",
        "style=\"position:absolute;margin-left:59.25pt;margin-top:1.5pt;width:108pt;height:59.25pt;z-index:1;visibility:hidden\" ",
        "fillcolor=\"#ffffe1\" o:insetmode=\"auto\"><v:shadow color=\"black\" opacity=\"0.5\"/><v:textbox style=\"mso-direction-alt:auto\"/>",
        "<x:ClientData ObjectType=\"Note\"><x:MoveWithCells/><x:SizeWithCells/><x:Anchor>",col,", 15, ",row,", 2, ",
        min(col+3,16383),", 15, ",min(row+4,1048575),", 2</x:Anchor><x:AutoFill>False</x:AutoFill><x:Row>",row,
        "</x:Row><x:Column>",col,"</x:Column></x:ClientData></v:shape>");
    return if annotation_append(book,part[..],"xml",1,note[..]) { "" } else { VML_CONFLICT };
}
