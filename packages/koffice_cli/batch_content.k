// Decode versioned CLI or MCP input to the same text, annotation and media
// types used by direct edits. The transport differences stop at this edge.
namespace office_batch;
import std;
import json;
import base64;
import koffice_opc;
import koffice_docx;
import koffice_xlsx;
import koffice_pptx;

fn replace(book: opc::Book&, target: const u8[:], data: json::Node?, path: u8[>..]&, receipts: Receipts&) -> const u8[:] {
    let occurrence = office_dump::number(data,"occurrence");
    if occurrence == 0 { return "use.office.text_occurrence_invalid"; }
    var changes = office_text::Changes { occurrence:max(0,occurrence), .. };
    let pattern = office_dump::string(data,"mode") == "regex";
    var matcher,err = office_text::prepare(changes,office_dump::string(data,"find"),office_dump::string(data,"replace"),pattern);
    if err.len > 0 { return err; }
    var parts: u8[>..] = [];
    let issue = ooxml_edit::transform_text(book,target,matcher,changes,parts,true);
    if issue.len > 0 { return issue; }
    path.append(target);
    separate(receipts.replacements);
    office_receipt::text_receipt(receipts.replacements,target,pattern,changes,parts[..]);
    return "";
}

fn set_hyperlink(book: opc::Book&, kind: i64, target: const u8[:], data: json::Node?, path: u8[>..]&) -> const u8[:] {
    let dest = json::member(data,"target");
    var link = ooxml::Hyperlink { external:office_dump::string(dest,"kind") == "external", .. };
    link.target.append(office_dump::string(dest,if link.external { "uri" } else { "location" }));
    if json::member(data,"tooltip") {
        link.has_tooltip = true;
        link.tooltip.append(office_dump::string(data,"tooltip"));
    }
    if json::member(data,"display") {
        link.has_display = true;
        link.display.append(office_dump::string(data,"display"));
    }
    return office_edit::hyperlink(book,kind,target,link,false,path);
}

fn comment(book: opc::Book&, add: bool, target: const u8[:], data: json::Node?, path: u8[>..]&) -> const u8[:] {
    var edit = ooxml::CommentEdit { .. };
    edit.author.append(office_dump::string(data,"author"));
    edit.text.append(office_dump::string(data,"text"));
    edit.initials.append(office_dump::string(data,"initials"));
    if edit.author.len == 0 && json::member(data,"author") { return "use.office.comment_author_invalid"; }
    if edit.text.len == 0 && json::member(data,"text") { return "use.office.comment_text_invalid"; }
    if edit.initials.len == 0 && json::member(data,"initials") { return "use.office.comment_initials_invalid"; }
    let pos = json::member(data,"position");
    if pos {
        edit.positioned = true;
        edit.x = office_dump::number(pos,"xEmu");
        edit.y = office_dump::number(pos,"yEmu");
    }
    return ooxml::edit_comment(book,if add { "add" } else { "set" },target,edit,path);
}

fn picture(book: opc::Book&, parent: const u8[:], data: json::Node?, mcp: bool,
           path: u8[>..]&, receipts: Receipts&) -> const u8[:] {
    let encoded = office_dump::string(data,if mcp { "dataBase64" } else { "data" });
    var image = ooxml::OfficeImage { .. };
    if !base64::decode_strict(image.data,encoded) { return ooxml::IMAGE_INVALID; }
    image.name.append(trim(office_dump::string(data,"name")));
    image.alt.append(office_dump::string(data,"altText"));
    image.width = office_dump::number(data,"widthPx");
    image.height = office_dump::number(data,"heightPx");
    let pos = json::member(data,"presentationPosition");
    if pos {
        image.x = office_dump::number(pos,"xEmu");
        image.y = office_dump::number(pos,"yEmu");
    }
    let declared = office_dump::string(data,"format");
    separate(receipts.images);
    return ooxml::add_picture(book,parent,image,path,receipts.images,if declared == "jpg" { "jpeg" } else { declared });
}
