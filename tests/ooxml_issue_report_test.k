import std;
import koffice_docx;
import koffice_opc;
import koffice_xlsx;

fn test_native_issue_formula_precedence_limits_and_filters() {
    var data: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(data) && opc::open(data[..],book));
    assert(opc::set_part(book,"xl/worksheets/sheet1.xml","""
      <worksheet><sheetData><row r="1">
        <c r="A1"><f>SUM(B1:B2)</f></c>
        <c r="B1" t="e"><f>'Missing Sheet'!A1+#REF!</f><v>#DIV/0!</v></c>
        <c r="C1"><f>1+#REF!</f></c>
        <c r="D1"><f>"Ghost!A1 + #REF!"</f><v>1</v></c>
        <c r="E1"><f>[external]Ghost!A1+'[external]missing'!B2</f><v>3</v></c>
        <c r="F1"><f>'Sheet1'!C2</f><v>1</v></c>
        <c r="G1" t="e"><v>#VALUE!</v></c>
      </row></sheetData></worksheet>
    """));
    var out: u8[>..] = [];
    var human: u8[>..] = [];
    assert(ooxml_issues::issue_report(book,"",2,out,human).len == 0);
    assert(starts_with(human[..],"Found 3 issue(s); returned 2 (truncated).\n[WARN] formula_not_evaluated /Sheet1/A1"));
    assert(find(out[..],"\"count\":3,\"returned\":2,\"truncated\":true") >= 0);
    assert(find(out[..],"formula_ref_missing_sheet:/Sheet1/B1") >= 0 && find(out[..],"formula_eval_error") < 0);
    assert(ooxml_issues::issue_report(book,"Formula-Eval-Error",1000,out,human).len == 0);
    assert(find(out[..],"\"filter\":\"formula_eval_error\",\"count\":1") >= 0 && find(out[..],"/Sheet1/C1") >= 0);
    assert(ooxml_issues::issue_report(book,"s",5,out,human).len == 0 && human[..] == "Found 0 issue(s); returned 0.");
    assert(ooxml_issues::issue_report(book,"f",0,out,human) == "use.office.issue_limit_invalid");
    assert(ooxml_issues::issue_report(book,"",1001,out,human) == "use.office.issue_limit_invalid");
    assert(ooxml_issues::issue_report(book,"unknown",1,out,human) == "use.office.issue_filter_invalid");
}

fn test_native_issue_picture_and_relationship() {
    var data: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(data) && opc::open(data[..],book));
    assert(opc::set_part(book,"word/document.xml","""
      <w:document><w:body><w:p>
        <w:r><w:drawing><wp:inline><wp:docPr name="Chart"/><a:blip r:embed="missing"/></wp:inline></w:drawing></w:r>
        <w:hyperlink r:id="missing2"><w:r><w:t>Link</w:t></w:r></w:hyperlink>
        <w:r><w:rPr><w:color w:val="EEEEEE"/></w:rPr><w:t>No explicit shape background</w:t></w:r>
      </w:p></w:body></w:document>
    """));
    var out: u8[>..] = [];
    var human: u8[>..] = [];
    assert(ooxml_issues::issue_report(book,"",10,out,human).len == 0);
    assert(find(out[..],"\"count\":3") >= 0 && find(out[..],"\"context\":\"Chart\"") >= 0);
    assert(find(out[..],"missing_alt_text:/body/p[1]/r[1]") >= 0);
    assert(find(out[..],"broken_part_ref:/body/p[1]/hyperlink[1]:relationshipId") >= 0);
    assert(ooxml_issues::issue_report(book,"structure",10,out,human).len == 0 && find(out[..],"\"count\":2") >= 0);
    assert(ooxml_issues::issue_report(book,"low-contrast",10,out,human).len == 0 && find(out[..],"\"count\":0") >= 0);
}
