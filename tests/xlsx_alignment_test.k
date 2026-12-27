import std;
import koffice_opc;
import koffice_docx;
import koffice_xlsx;

fn test_alignment_clones_shared_style_without_changing_cached_formula() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    assert(opc::set_part(book,"xl/styles.xml","""
        <styleSheet><cellXfs count="1"><xf numFmtId="14" applyAlignment="0"><alignment vertical="top" wrapText="1"/><protection locked="0"/></xf></cellXfs></styleSheet>
    """));
    let part = "xl/worksheets/sheet1.xml";
    assert(opc::set_part(book,part,"""
        <worksheet><sheetData><row r="1"><c r="A1" s="0"><f>1+2</f><v>3</v></c><c r="B1" s="0"><v>5</v></c></row></sheetData></worksheet>
    """));
    var a = xlsx_ops::CellFormat { .. };
    assert(xlsx_ops::cell_format_option(a,"wrap-text","FALSE") == "");
    assert(xlsx_ops::cell_format_option(a,"align","justify") == "");
    var node: u8[>..] = [];
    assert(xlsx_ops::format_cell(book,"/Sheet1/A1",a,node) == "");
    assert(find(node[..],"\"formulaCached\":\"true\"") >= 0 && find(node[..],"\"wrapText\":\"false\"") >= 0);
    assert(find(node[..],"\"verticalAlignment\":\"top\"") >= 0);
    assert(find(opc::read(book,part),"<c r=\"A1\" s=\"1\"><f>1+2</f><v>3</v></c><c r=\"B1\" s=\"0\"><v>5</v></c>") >= 0);
    let styles = str(opc::read(book,"xl/styles.xml"));
    assert(find(styles[..],"<xf numFmtId=\"14\" applyAlignment=\"1\"><alignment vertical=\"top\" horizontal=\"justify\" wrapText=\"0\"/><protection locked=\"0\"/>") >= 0);
    assert(xlsx_ops::format_cell(book,"/Sheet1/A1",a,node) == "");
    assert(opc::read(book,"xl/styles.xml") == styles[..]);
    assert(ooxml_edit::set_value(book,"/Sheet1/A1","保留",false,node));
    assert(find(node[..],"\"alignment\":\"justify\"") >= 0);
}

fn test_alignment_blank_cell_and_limits() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    var a = xlsx_ops::CellFormat { .. };
    assert(xlsx_ops::cell_format_option(a,"text-rotation","181") == "use.office.text_rotation_invalid");
    assert(xlsx_ops::cell_format_option(a,"indent","256") == "use.cli.invalid_usage");
    assert(xlsx_ops::cell_format_option(a,"text-rotation","255") == "");
    assert(xlsx_ops::cell_format_option(a,"vertical-align","distributed") == "");
    assert(xlsx_ops::cell_format_option(a,"reading-order","rtl") == "");
    var node: u8[>..] = [];
    assert(xlsx_ops::format_cell(book,"/Sheet1/B2",a,node) == "");
    assert(find(node[..],"\"valuePresent\":\"false\"") >= 0 && find(node[..],"\"readingOrder\":\"rtl\"") >= 0);
    var reset = xlsx_ops::CellFormat { .. };
    assert(xlsx_ops::cell_format_option(reset,"reading-order","context") == "");
    assert(xlsx_ops::format_cell(book,"/Sheet1/B2",reset,node) == "");
    assert(ooxml_edit::set_value(book,"/Sheet1/b2","123",true,node));
    assert(find(node[..],"\"text\":\"123\"") >= 0 && find(node[..],"/Sheet1/B2") >= 0);
    assert(find(node[..],"readingOrder") < 0 && find(node[..],"\"textRotation\":\"255\"") >= 0);
}

fn test_cell_format_reuses_records_and_preserves_alignment() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    var style = xlsx_ops::CellFormat { .. };
    assert(xlsx_ops::cell_format_option(style,"number-format","0.000 \"件 & 套\"") == "");
    assert(xlsx_ops::cell_format_option(style,"fill","#a0b1c2") == "");
    assert(xlsx_ops::cell_format_option(style,"wrap-text","true") == "");
    var node: u8[>..] = [];
    assert(xlsx_ops::format_cell(book,"/Sheet1/A1",style,node) == "");
    assert(find(node[..],"\"numberFormatId\":\"164\"") >= 0 && find(node[..],"件 & 套") >= 0);
    assert(find(node[..],"\"fill\":\"A0B1C2\"") >= 0);
    let first = str(opc::read(book,"xl/styles.xml"));
    assert(find(first[..],"FFA0B1C2") >= 0 && find(first[..],"件 &amp; 套") >= 0);
    assert(xlsx_ops::format_cell(book,"/Sheet1/B1",style,node) == "");
    assert(xlsx_ops::format_cell(book,"/Sheet1/A1",style,node) == "");
    assert(opc::read(book,"xl/styles.xml") == first[..]);
    var reset = xlsx_ops::CellFormat { .. };
    assert(xlsx_ops::cell_format_option(reset,"fill","NONE") == "");
    assert(xlsx_ops::cell_format_option(reset,"number-format","Percent") == "");
    assert(xlsx_ops::format_cell(book,"/Sheet1/A1",reset,node) == "");
    assert(find(node[..],"\"numberFormat\":\"0.00%\"") >= 0 && find(node[..],"\"fill\":") < 0);
    assert(find(node[..],"\"wrapText\":\"true\"") >= 0);
    assert(ooxml::get_node_json(book,"/Sheet1/B1",0,node));
    assert(find(node[..],"\"fill\":\"A0B1C2\"") >= 0 && find(node[..],"件 & 套") >= 0);
}

fn test_number_format_custom_validation_and_limits() {
    var patch = xlsx_ops::CellFormat { .. };
    let bad = "use.office.number_format_invalid";
    assert(xlsx_ops::cell_format_option(patch,"number-format","[Blue") == bad);
    assert(xlsx_ops::cell_format_option(patch,"number-format","0]") == bad);
    assert(xlsx_ops::cell_format_option(patch,"number-format","0\"") == bad);
    assert(xlsx_ops::cell_format_option(patch,"number-format","1;2;3;4;5") == bad);
    assert(xlsx_ops::cell_format_option(patch,"number-format","　") == bad);
    assert(xlsx_ops::cell_format_option(patch,"number-format","[Blue]0;0\";\";0\\;;@") == "");
    var multi: u8[>..] = [];
    for i in 255 { multi.append("件"); }
    assert(xlsx_ops::cell_format_option(patch,"number-format",multi[..]) == "");
    multi.append("件");
    assert(xlsx_ops::cell_format_option(patch,"number-format",multi[..]) == bad);
    assert(xlsx_ops::cell_format_option(patch,"fill","FFF") == "use.cli.invalid_usage");
}

fn test_custom_number_id_skips_unresolved_template_references() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    assert(opc::set_part(book,"xl/styles.xml","""
        <styleSheet><numFmts count="0"/><fonts/><cellStyleXfs><xf numFmtId="181"/></cellStyleXfs>
        <cellXfs count="1"><xf numFmtId="0"><protection locked="0"/></xf></cellXfs></styleSheet>
    """));
    var patch = xlsx_ops::CellFormat { .. };
    assert(xlsx_ops::cell_format_option(patch,"number-format","　date　") == "");
    var node: u8[>..] = [];
    assert(xlsx_ops::format_cell(book,"/Sheet1/C3",patch,node) == "");
    assert(find(node[..],"\"numberFormatId\":\"182\"") >= 0);
    assert(find(node[..],"\"numberFormat\":\"yyyy-mm-dd\"") >= 0);
    assert(find(node[..],"\"alignment\":") < 0);
}

fn test_border_fallback_and_explicit_diagonal() {
    var patch = xlsx_ops::CellFormat { .. };
    assert(xlsx_ops::cell_format_option(patch,"border-left-color","#123abc") == "");
    assert(xlsx_ops::cell_format_option(patch,"border-bottom","none") == "");
    assert(xlsx_ops::cell_format_option(patch,"border-all","medium_dash-dot-dot") == "");
    assert(xlsx_ops::cell_format_option(patch,"border-color","123456") == "");
    assert(xlsx_ops::cell_format_option(patch,"border-diagonal","double") == "");
    assert(xlsx_ops::cell_format_option(patch,"border-diagonal-up","true") == "");
    assert(xlsx_ops::cell_format_option(patch,"border-diagonal-down","false") == "");
    assert(xlsx_ops::resolve_border(patch.border));
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    var node: u8[>..] = [];
    assert(xlsx_ops::format_cell(book,"/Sheet1/A1",patch,node) == "");
    assert(find(node[..],"\"borderLeftColor\":\"123ABC\"") >= 0);
    assert(find(node[..],"\"borderTopColor\":\"123456\"") >= 0);
    assert(find(node[..],"\"borderRight\":\"mediumDashDotDot\"") >= 0);
    assert(find(node[..],"borderBottom") < 0 && find(node[..],"borderDiagonalColor") < 0);
    assert(find(node[..],"\"borderDiagonalDown\":\"false\"") >= 0);
    assert(find(node[..],"\"borderDiagonalUp\":\"true\"") >= 0);
    let before = str(opc::read(book,"xl/styles.xml"));
    assert(xlsx_ops::format_cell(book,"/Sheet1/A1",patch,node) == "");
    assert(before[..] == opc::read(book,"xl/styles.xml"));
}

fn test_border_preserves_extensions_and_rejects_orphan_colors() {
    var patch = xlsx_ops::Border { .. };
    assert(xlsx_ops::border_option(patch,"border-left-color","ABCDEF"));
    assert(!xlsx_ops::resolve_border(patch));
    assert(xlsx_ops::border_option(patch,"border-left","hair"));
    assert(xlsx_ops::border_option(patch,"border-bottom","none"));
    assert(xlsx_ops::resolve_border(patch));
    var xml: u8[>..] = [];
    assert(xlsx_ops::border_xml("""<border outline="0"><left keep="1"><color theme="2" tint="0.5" extra="x"/></left><top style="thin"/><diagonal/><extLst/></border>""",patch,xml));
    assert(xml[..] == """<border outline="0"><left keep="1" style="hair"><color extra="x" rgb="FFABCDEF"/></left><top style="thin"/><bottom/><diagonal/><extLst/></border>""");
}
