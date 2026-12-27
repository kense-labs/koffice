import std;
import koffice_docx;
import koffice_opc;
import koffice_pptx;
import koffice_xml;

fn test_preview_document_order_and_escaping() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(bytes,"A <script> & B"));
    assert(opc::open(bytes[..],book));
    assert(ooxml_rich::add_docx_table(book,1,2));
    assert(ooxml_rich::add_docx_hyperlink(book,"https://example.org","查看清单"));
    var view: u8[>..] = [];
    var result: u8[>..] = [];
    for mode in split("html svg",' ') {
        assert(ooxml::render_document(book,mode,"",view,result) == "");
        assert(find(view[..],"&lt;script&gt; &amp; B") > 0);
        assert(find(view[..],"<script") < 0 && find(view[..],"https://example.org") < 0);
        let before = find(view[..],"/body/p[1]");
        let table = find(view[..],"/body/tbl[1]/tr[1]");
        let after = find(view[..],"查看清单");
        assert(before > 0 && before < table && table < after);
        if mode == "svg" { assert(xml_dom::validate(view[..])); }
        assert(find(result[..],"\"unitCount\":1") > 0 && find(result[..],"\"content\":") > 0);
        assert(find(result[..],ooxml::sha256_hex(view[..])[..]) > 0);
    }
}

fn test_preview_sparse_sheet_and_uncached_formula() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    let data = """<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData><row r="1048576"><c r="XFD1048576"><f>IF(A1&lt;10,1,0)</f></c></row></sheetData></worksheet>""";
    assert(opc::set_part(book,"xl/worksheets/sheet1.xml",data));
    var view: u8[>..] = [];
    var result: u8[>..] = [];
    assert(ooxml::render_document(book,"html","报表 空格.html",view,result) == "");
    assert(find(view[..],"/Sheet1/XFD1048576") > 0 && find(view[..],"=IF(A1&lt;10,1,0)") > 0);
    assert(find(result[..],"\"outputPath\":\"报表 空格.html\"") > 0);
    assert(find(result[..],"\"content\":") < 0);
}

fn test_preview_multiple_slides_and_unicode_line_breaks() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_pptx(bytes) && opc::open(bytes[..],book));
    var title: u8[>..] = [];
    for i in 39 { title.append("字"); }
    title.append("👩‍💻 计划");
    assert(slide_save::apply(book,true,0,title[..]));
    assert(slide_save::apply(book,true,0,"预算 & 清单"));
    var view: u8[>..] = [];
    var result: u8[>..] = [];
    assert(ooxml::render_document(book,"svg","",view,result) == "");
    assert(xml_dom::validate(view[..]));
    assert(find(result[..],"\"unitCount\":2") > 0);
    let first = find(view[..],"👩‍💻 计划");
    assert(first > 0 && find(view[..],"预算 &amp; 清单") > first);
}
