import std;
import koffice_session;
import koffice_docx;
import koffice_opc;

fn test_pilot_contract_unique_substring_preserves_runs_and_anchors() {
    var input: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(input) && opc::open(input[..],book));
    let word = str(opc::XML,"<w:document xmlns:w=\"",markup::WORD_NS,"\"><w:body>",
        "<w:p><w:r><w:t>aaa 乙方</w:t></w:r></w:p>",
        "<w:p><w:bookmarkStart w:id=\"1\" w:name=\"term\"/>",
        "<w:r><w:rPr><w:b/></w:rPr><w:t>费用为甲</w:t></w:r>",
        "<w:r><w:rPr><w:i/></w:rPr><w:t>&amp;乙方元</w:t></w:r>",
        "<w:bookmarkEnd w:id=\"1\"/></w:p>",
        "<w:tbl><w:tr><w:tc><w:p><w:r><w:t>费用</w:t></w:r></w:p></w:tc></w:tr></w:tbl>",
        "<w:p><w:ins><w:r><w:t>修订</w:t></w:r></w:ins></w:p></w:body></w:document>");
    assert(opc::set_part(book,"word/document.xml",word[..]));
    assert(docx_review::add(book,2,"审阅","确认金额") == 1);
    var source: u8[>..] = [];
    assert(opc::save_book(book,source));
    let unchanged = str(source[..]);
    let cmd = """{"action":"replace_text","find":"甲&乙方","text":"九<十>&"}""";
    var paragraph = 0;
    var offset = 0;
    assert(session_engine::unique_location(source[..],"甲&乙方",paragraph,offset));
    assert(paragraph == 2 && offset == 9);
    let updated = session_engine::edit("docx",source[..],cmd);
    var result = opc::Book { .. };
    assert(opc::open(updated[..],result));
    let src = opc::read(result,"word/document.xml");
    assert(find(src,"<w:b/></w:rPr><w:t>费用为九</w:t>") >= 0);
    assert(find(src,"<w:i/></w:rPr><w:t>&lt;十&gt;&amp;元</w:t>") >= 0);
    assert(find(src,"<w:bookmarkStart w:id=\"1\" w:name=\"term\"/>") >= 0);
    assert(find(src,"<w:commentRangeEnd w:id=\"1\"/>") >= 0);
    for _, i in book.parts {
        let name = opc::name(book,i);
        if name != "word/document.xml" { assert(opc::read(book,name) == opc::read(result,name)); }
    }
    assert(find(session_engine::query_json("docx",updated[..],"费用为九<十>&元")[..],"\"matches\":1") >= 0);
    assert(session_engine::edit("docx",updated[..],cmd).len == 0);
    for needle in ["aa","乙方","费用","修订","缺失",""] {
        assert(!session_engine::unique_location(source[..],needle,paragraph,offset));
        assert(paragraph == 2 && offset == 9);
        let bad = str("{\"action\":\"replace_text\",\"find\":\"",needle,"\",\"text\":\"X\"}");
        assert(session_engine::edit("docx",source[..],bad[..]).len == 0);
    }
    assert(source[..] == unchanged[..]);
}

fn test_pilot_report_decimal_formula_and_dependent_cache_reopen() {
    var blank: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(blank) && opc::open(blank[..],book));
    let path = "xl/worksheets/sheet1.xml";
    let xml = str("<worksheet xmlns=\"",markup::XL_NS,"\"><sheetData><row r=\"1\">",
        "<c r=\"A1\" s=\"0\"><v>5</v></c><c r=\"B1\"><v>2</v></c>",
        "<c r=\"C1\"><f>SUM(A1:B1)</f><v>7</v></c></row></sheetData></worksheet>");
    assert(opc::set_part(book,path,xml[..]));
    var source: u8[>..] = [];
    assert(opc::save_book(book,source));
    let unchanged = str(source[..]);
    let amount = """{"action":"set_number","sheet":0,"row":0,"col":0,"number":"123.45"}""";
    let expr = """{"action":"set_formula","sheet":0,"row":0,"col":1,"formula":"=A1+1"}""";
    let first = session_engine::edit("xlsx",source[..],amount);
    assert(session_engine::validate("xlsx",first[..]));
    let final = session_engine::edit("xlsx",first[..],expr);
    var result = opc::Book { .. };
    assert(opc::open(final[..],result));
    let sheet = opc::read(result,path);
    assert(find(sheet,"r=\"A1\" s=\"0\" t=\"n\"><v>123.45") >= 0);
    assert(find(sheet,"<f>A1+1</f><v>124.45") >= 0);
    assert(find(sheet,"<f>SUM(A1:B1)</f><v>247.9") >= 0);
    assert(opc::read(book,"xl/styles.xml") == opc::read(result,"xl/styles.xml"));
    assert(session_engine::edit("xlsx",final[..],amount).len == 0);
    assert(session_engine::edit("xlsx",final[..],expr).len == 0);
    let change = """{"action":"set_number","row":0,"col":0,"number":"-12"}""";
    let again = session_engine::edit("xlsx",final[..],change);
    var reloaded = opc::Book { .. };
    assert(opc::open(again[..],reloaded));
    assert(find(opc::read(reloaded,path),"<f>SUM(A1:B1)</f><v>-23</v>") >= 0);
    for formula in ["=B1","=C1+1","=1/0","=NOPE(A1)","=1x","=A1+","=SUM(A1:Z99)","=SUM(A1,)", "=SUM(A1","=1 2","=","A1+1"] {
        let bad = str("{\"action\":\"set_formula\",\"row\":0,\"col\":1,\"formula\":\"",formula,"\"}");
        assert(session_engine::edit("xlsx",source[..],bad[..]).len == 0);
    }
    assert(source[..] == unchanged[..]);
}

fn test_pilot_reject_ambiguous_commands_and_invalid_inputs() {
    for raw in [
        """{"action":"replace_text","find":"A","text":"A"}""",
        """{"action":"replace_text","find":"A","text":"B","find":"C"}""",
        """{"action":"replace_text","find":"A","text":"B","all":true}""",
        """{"action":"replace_text","find":false,"text":"B"}"""
    ] { assert(!session_engine::valid_command("docx",raw)); }
    for raw in [
        """{"action":"set_formula","row":0,"col":1,"formula":"=SUM(1oops,2)"}""",
        """{"action":"set_formula","row":0,"col":1,"formula":"=IF(TRUE,1,WEBSERVICE(A1))"}""",
        """{"action":"set_formula","row":0,"col":1,"formula":"=1","text":"another"}""",
        """{"action":"set_number","row":0,"col":1,"number":1}""",
        """{"action":"set_number","sheet":-1,"row":0,"col":1,"number":"5"}""",
        """{"action":"set_number","row":0,"col":1,"number":"NaN"}""",
        """{"action":"set_number","row":0,"col":1,"number":"1e-999"}""",
        """{"action":"set_number","row":0,"col":1,"number":"1e999"}""",
        """{"action":"set_number","row":0,"col":1,"number":" 12"}"""
    ] { assert(!session_engine::valid_command("xlsx",raw)); }
    assert(session_engine::valid_command("xlsx",
        """{"action":"set_formula","row":1,"col":0,"formula":"=IF(A1>0,ROUND(SUM($A$1:B1)*0.1,2),0)"}"""));
}

fn test_markdown_checked_selection_and_atomic_batch() {
    let edit = """{"action":"format_markdown","start":2,"end":3,"expected":"甲","command":"bold"}""";
    let source = "😀甲乙";
    let result = session_engine::edit("md",source,edit);
    assert(result[..] == "😀**甲**乙");
    assert(session_engine::edit("md","😀乙甲",edit).len == 0);
    assert(session_engine::edit("md",source,"""{"action":"format_markdown","start":1,"end":2,"expected":"甲","command":"italic"}""").len == 0);
    let batch = str("[",edit,",",edit,"]");
    assert(session_engine::edit_batch("md",source,batch[..]).len == 0);
}
