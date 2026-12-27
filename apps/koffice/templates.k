// Desktop template IDs follow the Aster Work artifact catalog.
namespace desktop_templates;
import std;
import os;
import koffice_session;
import koffice_opc;
import koffice_docx;
import koffice_xlsx;
import koffice_pptx;

fn create(id: const u8[:], path: const u8[:]) -> bool {
    let fmt = session_engine::format_kind(path);
    if stat_kind(path,false) != 0 { return false; }
    let source = bundled(id,fmt);
    if source.len > 0 { return write_file_atomic(path,source); }
    var data: u8[>..] = [];
    if id == "blank-markdown" && fmt == "md" { return write_file_atomic(path,data[..]); }
    var book = opc::Book { .. };
    var base: u8[>..] = [];
    if id == "blank-document" && fmt == "docx" {
        var location: u8[>..] = [];
        var node: u8[>..] = [];
        if !markup::create_blank_docx(base) || !opc::open(base[..],book) ||
            !ooxml_edit::add_paragraph(book,"",location,node) { return false; }
    } else if id == "blank-spreadsheet" && fmt == "xlsx" {
        if !markup::create_blank_xlsx(base) || !opc::open(base[..],book) ||
            !xlsx_ops::rename_sheet(book,"Sheet1","工作表1") { return false; }
        let sheet = str(opc::XML,"<worksheet xmlns=\"",markup::XL_NS,
            "\"><dimension ref=\"A1:Z60\"/><sheetData/></worksheet>");
        if !opc::set_part(book,"xl/worksheets/sheet1.xml",sheet[..]) { return false; }
    } else if id == "blank-presentation" && fmt == "pptx" {
        if !markup::create_blank_pptx(base) || !opc::open(base[..],book) ||
            !slide_save::apply(book,true,0,"") || !title_slide(book) { return false; }
    } else { return false; }
    var check = opc::Book { .. };
    return opc::save_book(book,data) && opc::open(data[..],check) && write_file_atomic(path,data[..]);
}

fn title_slide(book: opc::Book&) -> bool {
    var slide = str(opc::XML,"<p:sld xmlns:p=\"",markup::PPT_NS,"\" xmlns:a=\"",markup::DRAW_NS,
        "\"><p:cSld name=\"标题幻灯片\"><p:bg><p:bgPr><a:solidFill><a:srgbClr val=\"FFFFFF\"/></a:solidFill>",
        "<a:effectLst/></p:bgPr></p:bg><p:spTree><p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/>",
        "<p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>");
    placeholder(slide,2,"title","单击添加标题",12,25,76,18,3400,"172033",1);
    placeholder(slide,3,"subTitle","添加副标题",18,49,64,10,1700,"727B8F",0);
    slide.append("</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>");
    return opc::set_part(book,"ppt/slides/slide1.xml",slide[..]);
}

fn placeholder(out: u8[>..]&, id: i64, kind: const u8[:], prompt: const u8[:],
    x: i64, y: i64, w: i64, h: i64, size: i64, color: const u8[:], bold: i64) {
    // The blank presentation is 12192000 by 6858000 EMUs. Work stores percentages.
    format(out,"<p:sp><p:nvSpPr><p:cNvPr id=\"",id,"\" name=\"",prompt,"\"/><p:cNvSpPr/>",
        "<p:nvPr><p:ph type=\"",kind,"\" idx=\"",id-2,"\"/></p:nvPr></p:nvSpPr><p:spPr>",
        "<a:xfrm><a:off x=\"",x*121920,"\" y=\"",y*68580,"\"/><a:ext cx=\"",w*121920,
        "\" cy=\"",h*68580,"\"/></a:xfrm><a:noFill/></p:spPr><p:txBody><a:bodyPr/><a:lstStyle/>",
        "<a:p><a:pPr algn=\"ctr\"><a:defRPr sz=\"",size,"\" b=\"",bold,"\"><a:solidFill>",
        "<a:srgbClr val=\"",color,"\"/></a:solidFill></a:defRPr></a:pPr></a:p></p:txBody></p:sp>");
}

fn bundled(id: const u8[:], fmt: const u8[:]) -> const u8[:] {
    if fmt == "docx" {
        if id == "project-brief" { return embed_file("../../assets/templates/project-brief.docx"); }
        if id == "document-comparison" { return embed_file("../../assets/templates/document-comparison.docx"); }
        if id == "table-of-contents" { return embed_file("../../assets/templates/table-of-contents.docx"); }
        if id == "document-index" { return embed_file("../../assets/templates/document-index.docx"); }
        if id == "text-effects" { return embed_file("../../assets/templates/text-effects.docx"); }
        if id == "run-borders" { return embed_file("../../assets/templates/run-borders.docx"); }
        if id == "run-shading" { return embed_file("../../assets/templates/run-shading.docx"); }
        if id == "proofing-languages" { return embed_file("../../assets/templates/proofing-languages.docx"); }
    }
    if fmt == "xlsx" {
        if id == "quarterly-plan" { return embed_file("../../assets/templates/quarterly-plan.xlsx"); }
        if id == "data-validation" { return embed_file("../../assets/templates/data-validation.xlsx"); }
        if id == "conditional-format" { return embed_file("../../assets/templates/conditional-format.xlsx"); }
        if id == "structured-references" { return embed_file("../../assets/templates/structured-references.xlsx"); }
    }
    if fmt == "pptx" {
        if id == "strategy-deck" { return embed_file("../../assets/templates/strategy-deck.pptx"); }
        if id == "animated-deck" { return embed_file("../../assets/templates/animated-deck.pptx"); }
    }
    return "";
}
