import std;
import koffice_docx;
import koffice_opc;
import koffice_xlsx;

fn test_cell_font_derives_from_shared_record_and_roundtrips() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_SPREADSHEET,book));
    let base = """<font><sz val="11"/><name val="Calibri"/><scheme val="minor"/><color theme="1"/><family val="2"/></font>""";
    let styles = str("""<styleSheet><fonts count="1">""",base,"""</fonts><cellXfs count="1"><xf numFmtId="0" fontId="0" xfId="0"><protection locked="0"/></xf></cellXfs></styleSheet>""");
    assert(opc::set_part(book,"xl/styles.xml",styles[..]));
    let sheet = "xl/worksheets/sheet1.xml";
    assert(opc::set_part(book,sheet,"""<worksheet><sheetData><row r="1"><c r="A1" s="0"><f>1+2</f><v>3</v></c><c r="B1" s="0"><v>5</v></c></row></sheetData></worksheet>"""));
    var patch = docx_format::RunPatch { bold:1, italic:0, underline:2, .. };
    assert(docx_format::set_family(patch,"宋体 & Co") && docx_format::set_color(patch,"#0b55f1"));
    assert(docx_format::set_script(patch,"superscript"));
    var format = xlsx_ops::CellFormat { .. };
    assert(xlsx_ops::set_font(format,patch,1125).len == 0);
    assert(xlsx_ops::cell_format_option(format,"align","right").len == 0);
    var node: u8[>..] = [];
    assert(xlsx_ops::format_cell(book,"/Sheet1/A1",format,node).len == 0);
    assert(find(node[..],"\"bold\":\"true\"") >= 0 && find(node[..],"\"italic\":\"false\"") >= 0);
    assert(find(node[..],"\"color\":\"0B55F1\"") >= 0 && find(node[..],"\"underline\":\"double\"") >= 0);
    assert(find(node[..],"\"font\":\"宋体 & Co\"") >= 0 && find(node[..],"\"size\":\"11.25pt\"") >= 0);
    assert(find(node[..],"\"script\":\"superscript\"") >= 0 && find(node[..],"\"alignment\":\"right\"") >= 0);
    assert(find(opc::read(book,sheet),"<f>1+2</f><v>3</v>") > 0);
    let updated = str(opc::read(book,"xl/styles.xml"));
    assert(find(updated[..],base) > 0 && find(updated[..],"<fonts count=\"2\">") > 0);
    assert(find(updated[..],"宋体 &amp; Co") > 0 && find(updated[..],"<family val=\"2\"/></font>") > 0);
    assert(xlsx_ops::format_cell(book,"/Sheet1/A1",format,node).len == 0);
    assert(opc::read(book,"xl/styles.xml") == updated[..]);
    var bytes: u8[>..] = [];
    var reopened = opc::Book { .. };
    assert(opc::save_book(book,bytes) && opc::open(bytes[..],reopened));
    assert(ooxml::get_node_json(reopened,"/Sheet1/B1",0,node));
    assert(find(node[..],"\"font\":\"Calibri\"") > 0 && find(node[..],"\"bold\"") < 0);
}

fn test_cell_font_rejects_unsupported_word_properties_and_retains_bounds() {
    var f = xlsx_ops::CellFormat { .. };
    var run = docx_format::RunPatch { .. };
    assert(docx_format::centipoints("11.25pt") == 1125);
    assert(docx_format::set_size(run,"11.25pt") == "use.office.font_size_unsupported");
    assert(xlsx_ops::set_font(f,run,40001) == "use.office.font_size_invalid");
    assert(docx_format::set_language(run,"zh-CN"));
    assert(xlsx_ops::set_font(f,run,1200) == "use.office.spreadsheet_run_format_unsupported");
    assert(!xlsx_ops::font_options(f));
}
