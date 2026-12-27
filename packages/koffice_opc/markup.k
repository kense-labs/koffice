// Blank OOXML package creators aligned 1:1 with aster-office baseline.
namespace markup;
import std;
import encoding.xml;
import archive.zip;
import .container;

const WORD_NS: const u8[:] = "http://schemas.openxmlformats.org/wordprocessingml/2006/main";
const XL_NS: const u8[:] = "http://schemas.openxmlformats.org/spreadsheetml/2006/main";
const PPT_NS: const u8[:] = "http://schemas.openxmlformats.org/presentationml/2006/main";
const DRAW_NS: const u8[:] = "http://schemas.openxmlformats.org/drawingml/2006/main";

fn escaped(value: const u8[:], attr: bool = false) -> u8[>..] {
    var out: u8[>..] = [];
    if attr { xml::escape_attr(value, out); } else { xml::escape_text(value, out); }
    return out;
}

// Blank DOCX starts with 0 paragraphs in <w:body> (matching aster-office).
fn create_blank_docx(output: u8[>..]&, initial_text: const u8[:] = "") -> bool {
    var body = str(opc::XML, "<w:document xmlns:w=\"", WORD_NS, "\"><w:body>");
    if initial_text.len > 0 {
        body.append("<w:p><w:r><w:t xml:space=\"preserve\">");
        xml::escape_text(initial_text, body);
        body.append("</w:t></w:r></w:p>");
    }
    body.append("<w:sectPr><w:pgSz w:w=\"11906\" w:h=\"16838\"/><w:pgMar w:top=\"1440\" w:right=\"1440\" w:bottom=\"1440\" w:left=\"1440\" w:header=\"720\" w:footer=\"720\" w:gutter=\"0\"/></w:sectPr></w:body></w:document>");
    var pack = zip::Writer { .. };
    return opc::add(pack, "word/document.xml", body) &&
        opc::finalize(pack, "word/document.xml", opc::override("word/document.xml", "wordprocessingml.document.main"), output);
}

fn default_xlsx_styles(native: bool = false) -> u8[>..] {
    let font = if native { "<name val=\"Aptos\"/><family val=\"2\"/><color theme=\"1\"/><sz val=\"11\"/><scheme val=\"minor\"/>" }
               else { "<sz val=\"11\"/><name val=\"Calibri\"/>" };
    return str(opc::XML, "<styleSheet xmlns=\"", XL_NS, "\"><fonts count=\"1\"><font>",font,"</font></fonts><fills count=\"2\"><fill><patternFill patternType=\"none\"/></fill><fill><patternFill patternType=\"gray125\"/></fill></fills><borders count=\"1\"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\"/></cellStyleXfs><cellXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\"/></cellXfs><cellStyles count=\"1\"><cellStyle name=\"Normal\" xfId=\"0\" builtinId=\"0\"/></cellStyles></styleSheet>");
}

fn create_blank_xlsx(output: u8[>..]&) -> bool {
    let wb = str(opc::XML, "<workbook xmlns=\"", XL_NS, "\" xmlns:r=\"", opc::R, "\"><sheets><sheet name=\"Sheet1\" sheetId=\"1\" r:id=\"rId1\"/></sheets><calcPr calcId=\"191029\" fullCalcOnLoad=\"1\"/></workbook>");
    let sheet = str(opc::XML, "<worksheet xmlns=\"", XL_NS, "\"><sheetData/></worksheet>");
    let styles = default_xlsx_styles();
    let rels = str(opc::relation(1, "worksheet", "worksheets/sheet1.xml")[..], opc::relation(2, "styles", "styles.xml")[..]);
    var types = opc::override("xl/workbook.xml", "spreadsheetml.sheet.main");
    types.append(opc::override("xl/worksheets/sheet1.xml", "spreadsheetml.worksheet")[..]);
    types.append(opc::override("xl/styles.xml", "spreadsheetml.styles")[..]);
    var pack = zip::Writer { .. };
    return opc::add(pack, "xl/worksheets/sheet1.xml", sheet) &&
        opc::add(pack, "xl/workbook.xml", wb) &&
        opc::add(pack, "xl/styles.xml", styles) &&
        opc::add(pack, "xl/_rels/workbook.xml.rels", opc::relations(rels)) &&
        opc::finalize(pack, "xl/workbook.xml", types, output);
}

// Blank PPTX starts with 0 slides in <p:sldIdLst/> (matching aster-office).
fn create_blank_pptx(output: u8[>..]&) -> bool {
    let ns = str(" xmlns:p=\"", PPT_NS, "\" xmlns:r=\"", opc::R, "\" xmlns:a=\"", DRAW_NS, "\" ");
    let pres = str(opc::XML, "<p:presentation", ns[..], "><p:sldMasterIdLst><p:sldMasterId id=\"2147483648\" r:id=\"rId1\"/></p:sldMasterIdLst><p:sldIdLst/><p:sldSz cx=\"12192000\" cy=\"6858000\" type=\"screen16x9\"/><p:notesSz cx=\"6858000\" cy=\"9144000\"/></p:presentation>");
    let tree = "<p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/></p:spTree></p:cSld>";
    let cmap = "<p:clrMap bg1=\"lt1\" tx1=\"dk1\" bg2=\"lt2\" tx2=\"dk2\" accent1=\"accent1\" accent2=\"accent2\" accent3=\"accent3\" accent4=\"accent4\" accent5=\"accent5\" accent6=\"accent6\" hlink=\"hlink\" folHlink=\"folHlink\"/>";
    let master = str(opc::XML, "<p:sldMaster", ns[..], ">", tree, cmap, "<p:sldLayoutIdLst><p:sldLayoutId id=\"2147483649\" r:id=\"rId1\"/></p:sldLayoutIdLst><p:txStyles><p:titleStyle/><p:bodyStyle/><p:otherStyle/></p:txStyles></p:sldMaster>");
    let layout = str(opc::XML, "<p:sldLayout", ns[..], "type=\"blank\" preserve=\"1\">", tree, "<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>");
    let pres_rels = opc::relation(1, "slideMaster", "slideMasters/slideMaster1.xml");
    var types = opc::override("ppt/presentation.xml", "presentationml.presentation.main");
    types.append(opc::override("ppt/slideMasters/slideMaster1.xml", "presentationml.slideMaster")[..]);
    types.append(opc::override("ppt/slideLayouts/slideLayout1.xml", "presentationml.slideLayout")[..]);
    var pack = zip::Writer { .. };
    return opc::add(pack, "ppt/presentation.xml", pres) &&
        opc::add(pack, "ppt/_rels/presentation.xml.rels", opc::relations(pres_rels)) &&
        opc::add(pack, "ppt/slideMasters/slideMaster1.xml", master) &&
        opc::add(pack, "ppt/slideMasters/_rels/slideMaster1.xml.rels", opc::relations(opc::relation(1, "slideLayout", "../slideLayouts/slideLayout1.xml"))) &&
        opc::add(pack, "ppt/slideLayouts/slideLayout1.xml", layout) &&
        opc::add(pack, "ppt/slideLayouts/_rels/slideLayout1.xml.rels", opc::relations(opc::relation(1, "slideMaster", "../slideMasters/slideMaster1.xml"))) &&
        opc::finalize(pack, "ppt/presentation.xml", types, output);
}
