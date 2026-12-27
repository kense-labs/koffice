namespace ooxml;
import std;
import encoding.xml;
import koffice_xml;
import koffice_opc;

fn image_drawing(kind: i64, image: const OfficeImage&, strict: bool, id: i64,
                 rid: const u8[:], anchor: CellRect) -> u8[>..] {
    let word = kind == opc::KIND_WORD;
    let sheet = kind == opc::KIND_SPREADSHEET;
    let prefix = if word { "pic:" } else if sheet { "xdr:" } else { "p:" };
    let ns = if strict { "http://purl.oclc.org/ooxml/drawingml/" } else { "http://schemas.openxmlformats.org/drawingml/2006/" };
    let rel = if strict { PART_R_STRICT } else { opc::R };
    let w = image.width*9525;
    let h = image.height*9525;
    let x = if word || sheet { 0 } else if image.x < 0 { 914400 } else { image.x };
    let y = if word || sheet { 0 } else if image.y < 0 { 914400 } else { image.y };
    var identity: u8[>..] = [];
    format(identity,"id=\"",id,"\" name=\"");
    xml::escape_attr(image.name[..],identity);
    identity.append("\" descr=\"");
    xml::escape_attr(image.alt[..],identity);
    identity.push('"');
    var out: u8[>..] = [];
    if word {
        let main = if strict { PART_WORD_STRICT } else { markup::WORD_NS };
        format(out,"<w:r xmlns:w=\"",main,"\"><w:drawing><wp:inline xmlns:wp=\"",ns,
            "wordprocessingDrawing\"><wp:extent cx=\"",w,"\" cy=\"",h,"\"/><wp:docPr ",identity[..],"/>",
            "<a:graphic xmlns:a=\"",ns,"main\"><a:graphicData uri=\"",ns,"picture\"><pic:pic xmlns:pic=\"",ns,"picture\" ");
    } else if sheet {
        format(out,"<xdr:oneCellAnchor xmlns:xdr=\"",drawing_namespace(strict),"\"><xdr:from><xdr:col>",anchor.left,
            "</xdr:col><xdr:colOff>0</xdr:colOff><xdr:row>",anchor.top,"</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:from>",
            "<xdr:ext cx=\"",w,"\" cy=\"",h,"\"/><xdr:pic ");
    } else {
        let main = if strict { "http://purl.oclc.org/ooxml/presentationml/main" } else { markup::PPT_NS };
        format(out,"<p:pic xmlns:p=\"",main,"\" ");
    }
    format(out,"xmlns:a=\"",ns,"main\" xmlns:r=\"",rel,"\"><",prefix,"nvPicPr><",prefix,"cNvPr ",identity[..],"/>",
           "<",prefix,"cNvPicPr><a:picLocks noChangeAspect=\"1\"/></",prefix,"cNvPicPr>");
    if kind == opc::KIND_PRESENTATION { out.append("<p:nvPr/>"); }
    format(out,"</",prefix,"nvPicPr><",prefix,"blipFill><a:blip r:embed=\"",rid,
        "\"/><a:stretch><a:fillRect/></a:stretch></",prefix,"blipFill><",prefix,"spPr><a:xfrm>",
        "<a:off x=\"",x,"\" y=\"",y,"\"/><a:ext cx=\"",w,"\" cy=\"",h,
        "\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></",prefix,"spPr></",prefix,"pic>");
    if word { out.append("</a:graphicData></a:graphic></wp:inline></w:drawing></w:r>"); }
    if sheet { out.append("<xdr:clientData/></xdr:oneCellAnchor>"); }
    return out;
}
