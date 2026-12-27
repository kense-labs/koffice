import std;
import koffice_docx;
import koffice_opc;
import koffice_pptx;

fn test_view_word_text_counts_table_once_and_uses_unicode_scalar_counts() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_WORD,book));
    let document = str("<d:document xmlns:d=\"",markup::WORD_NS,"\"><d:body><d:p/>",
        "<d:p><d:r><d:t>é 人</d:t></d:r></d:p>",
        "<d:tbl><d:tr><d:tc><d:p><d:r><d:t>表</d:t></d:r></d:p></d:tc></d:tr></d:tbl></d:body></d:document>");
    assert(opc::set_part(book,"word/document.xml",document[..]));
    var out: u8[>..] = [];
    var human: u8[>..] = [];
    assert(ooxml::semantic_view(book,"text",out,human));
    assert(human[..]=="é 人\n表" && find(out[..],"/body/tbl[1]")>0 && find(out[..],"/body/p[1]")<0);
    assert(ooxml::semantic_view(book,"stats",out,human));
    assert(human[..]=="10 nodes, 3 words, 6 characters");
    assert(find(out[..],"\"TableCell\":1")>0 && find(out[..],"\"paragraphCount\":3")>0);
    assert(ooxml::semantic_view(book,"outline",out,human));
    assert(find(human[..],"        /body/tbl[1]/tr[1]/tc[1]/p[1] (Paragraph) 表")>0);
}

fn test_view_sheet_preserves_sparse_addresses_empty_formula_and_outline_rows() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_SPREADSHEET,book));
    assert(opc::set_part(book,"xl/worksheets/sheet1.xml","""
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData><row r="2"><c r="B2"><v>10</v></c><c><f>B2+5</f></c></row>
          <row><c t="inlineStr"><is><t>另 一行</t></is></c></row></sheetData>
        </worksheet>
    """));
    var out: u8[>..] = [];
    var human: u8[>..] = [];
    assert(ooxml::semantic_view(book,"text",out,human));
    assert(human[..]=="/Sheet1/B2=10\n/Sheet1/C2=\n/Sheet1/A3=另 一行");
    assert(ooxml::view_stats_json(book,out));
    assert(find(out[..],"\"nodeCount\":7")>0 && find(out[..],"\"formulaCount\":1")>0 && find(out[..],"\"wordCount\":4")>0);
    assert(ooxml::semantic_view(book,"outline",out,human));
    assert(human[..]=="/Sheet1 (Worksheet) 10\t\\n另 一行\n  /Sheet1/row[2] (Row) 10\t\n  /Sheet1/row[3] (Row) 另 一行");
}

fn test_view_slide_counts_shape_descendants_and_table_cells() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_PRESENTATION,book));
    assert(slide_save::apply(book,true,0,"Title",true));
    var path: u8[>..] = [];
    assert(slide_tables::insert(book,"/slide[1]",1,2,path)=="");
    var out: u8[>..] = [];
    assert(ooxml::view_outline_json(book,out));
    assert(find(out[..],"/slide[1]/shape[1]")>0 && find(out[..],"/slide[1]/table[1]")>0);
    assert(find(out[..],"/tr[1]")<0 && find(out[..],"/paragraph[1]")<0);
    assert(ooxml::view_stats_json(book,out));
    assert(find(out[..],"\"shapeCount\":1")>0 && find(out[..],"\"cellCount\":2")>0);
    assert(find(out[..],"\"Placeholder\":1")>0 && find(out[..],"\"TableCell\":2")>0);
    var human: u8[>..] = [];
    assert(ooxml::annotated_report(book,1,out,human)=="");
    assert(find(out[..],"Title\\n\\t")>0);
}
