import std;
import koffice_docx;
import koffice_opc;
import koffice_xml;

const WORD: const u8[:] = "word/document.xml";
const SHEET: const u8[:] = "xl/worksheets/sheet1.xml";
const STRINGS: const u8[:] = "xl/sharedStrings.xml";

fn test_merge_word_nested_data_single_pass_and_ownership() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_WORD,book));
    let src = str("<d:document xmlns:d=\"",markup::WORD_NS,"\" xmlns:x=\"urn:meta\"><d:body><d:p>",
        "<d:r><d:rPr><d:b/></d:rPr><d:t>Hi {{user.</d:t></d:r><d:r><d:t>name}} / {{literal}}!</d:t></d:r>",
        "<d:r><d:t>{{items[0].first name}} {{items[1][1]}} {{missing}} {{bad/key}} {{ 批号 }}</d:t></d:r>",
        "<d:del><d:r><d:t>{{literal}}</d:t></d:r></d:del><x:t>{{literal}}</x:t></d:p>",
        "<d:p><d:r><d:t>{{us</d:t></d:r></d:p><d:p><d:r><d:t>er.name}}</d:t></d:r></d:p></d:body></d:document>");
    assert(opc::set_part(book,WORD,src[..]));
    let data = """
        {"user":{"name":"nested"},"user.name":"R&D <Team>","literal":"{{user.name}}",
         "items":[{"first name":"陈"},[0,2]],"批号":null}
    """;
    var count = 0;
    var result: u8[>..] = [];
    assert(ooxml_edit::merge_template(book,data,count,result) == "");
    assert(count == 5);
    assert(result[..] == "{\"replacedCount\":5,\"usedKeys\":[\"items[0].first name\",\"items[1][1]\",\"literal\",\"user.name\",\"批号\"],\"unresolvedPlaceholders\":[\"missing\",\"user.name\"],\"changedParts\":[\"/word/document.xml\"]}");
    let after = opc::read(book,WORD);
    assert(find(after,"<d:rPr><d:b/></d:rPr><d:t>Hi R&amp;D &lt;Team&gt;</d:t>") > 0);
    assert(find(after,"<d:t xml:space=\"preserve\"> / {{user.name}}!</d:t>") > 0);
    assert(find(after,"陈 2 {{missing}} {{bad/key}} ") > 0);
    assert(find(after,"<d:del><d:r><d:t>{{literal}}</d:t></d:r></d:del><x:t>{{literal}}</x:t>") > 0);
    assert(find(after,"{{us</d:t>") > 0 && find(after,"er.name}}</d:t>") > 0);
}

fn test_merge_word_values_and_failure_rollback() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(bytes,"{{name}}|{{name}}|{{obj}}|{{arr}}|{{标识}}") && opc::open(bytes[..],book));
    var count = 0;
    var details: u8[>..] = [];
    let before = str(opc::read(book,WORD));
    assert(ooxml_edit::merge_template(book,"[]",count,details) == "use.office.template_data_invalid");
    assert(ooxml_edit::merge_template(book,"{\"name\":\"yes\",\"标识\":\"\\u0001\"}",count,details) == "use.office.template_value_invalid");
    assert(count == 0 && details.len == 0 && opc::read(book,WORD) == before[..]);
    assert(ooxml_edit::replace_placeholder(book,"-bad","new",-1,details) == "use.office.template_placeholder_invalid");
    assert(ooxml_edit::replace_placeholder(book,"missing","new",-1,details) == "use.office.template_placeholder_missing");
    assert(ooxml_edit::replace_placeholder(book,"name","new",3,details) == "use.office.template_placeholder_count");
    assert(opc::read(book,WORD) == before[..] && details.len == 0);
    assert(ooxml_edit::replace_placeholder(book," name ","new",1,details) == "");
    assert(details[..] == "/word/document.xml");
    assert(ooxml_edit::merge_template_result(book,"{\"obj\":{\"z\":2,\"a\":true},\"arr\":[null,\"X\"],\"标识\":0.25}",count,details));
    assert(count == 3);
    var node: u8[>..] = [];
    assert(ooxml::get_node_json(book,"/body/p[1]",0,node));
    assert(find(node[..],"new|new|{\\\"z\\\":2,\\\"a\\\":true}|[null,\\\"X\\\"]|0.25") > 0);
}

fn test_merge_spreadsheet_shared_use_counts_and_type_errors() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_SPREADSHEET,book));
    let strings = str("<sst xmlns=\"",markup::XL_NS,"\"><si><r><t>{{co</t></r><r><t>de}}</t></r>",
        "<rPh><t>{{hidden}}</t></rPh></si><si><t>{{unused}}</t></si></sst>");
    let xml = str("<worksheet xmlns=\"",markup::XL_NS,"\"><sheetData><row r=\"1\">",
        "<c r=\"A1\" t=\"s\"><v>0</v></c><c r=\"B1\" t=\"s\"><v>0</v></c>",
        "<c r=\"C1\" t=\"inlineStr\"><is><r><t>{{co</t></r><r><t>de}}</t></r></is></c>",
        "<c r=\"D1\" t=\"str\"><f>&quot;{{code}}&quot;</f><v>{{code}}</v></c>",
        "<c r=\"E1\"><v>{{number}}</v></c></row></sheetData></worksheet>");
    assert(opc::set_part(book,STRINGS,strings[..]) && opc::set_part(book,SHEET,xml[..]));
    var count = 0;
    var result: u8[>..] = [];
    assert(ooxml_edit::merge_template(book,"{\"code\":\"N\",\"number\":42}",count,result) == "use.office.template_cell_type_unsupported");
    assert(count == 0 && opc::read(book,STRINGS) == strings[..] && opc::read(book,SHEET) == xml[..]);
    assert(ooxml_edit::merge_template(book,"{\"code\":\"N\",\"hidden\":\"wrong\",\"unused\":0}",count,result) == "");
    assert(count == 4 && find(result[..],"\"unresolvedPlaceholders\":[\"number\"]") > 0);
    assert(find(result[..],"\"changedParts\":[\"/xl/sharedStrings.xml\",\"/xl/worksheets/sheet1.xml\"]") > 0);
    assert(find(opc::read(book,STRINGS),"<t>N</t></r><r><t></t>") > 0);
    assert(find(opc::read(book,STRINGS),"{{hidden}}") > 0 && find(opc::read(book,STRINGS),"{{unused}}") > 0);
    assert(find(opc::read(book,SHEET),"<f>&quot;{{code}}&quot;</f><v>N</v>") > 0);
}

fn test_merge_slides_and_notes_with_sorted_parts() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_PRESENTATION,book));
    let part = "ppt/slides/slide1.xml";
    let notes = "ppt/notesSlides/notesSlide1.xml";
    let text = str("<p:sld xmlns:p=\"",markup::PPT_NS,"\" xmlns:a=\"",markup::DRAW_NS,"\"><a:p>",
        "<a:r><a:t>{{名</a:t></a:r><a:r><a:rPr b=\"1\"/><a:t>字}}.</a:t></a:r></a:p></p:sld>");
    assert(opc::set_part(book,part,text[..]) && opc::set_part(book,notes,text[..]));
    var first: u8[>..] = [];
    assert(ooxml_edit::replace_placeholder(book,"名字","刘 & Co",2,first) == "");
    assert(first[..] == "/ppt/notesSlides/notesSlide1.xml");
    assert(find(opc::read(book,part),"<a:t>刘 &amp; Co</a:t></a:r><a:r><a:rPr b=\"1\"/><a:t>.</a:t>") > 0);
    assert(opc::read(book,part) == opc::read(book,notes));
}

fn test_merge_duplicate_keys_follow_native_json_last_value_and_first_key_order() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(bytes,"{{obj}}|{{obj.a}}|{{obj.hidden}}|{{name}}") && opc::open(bytes[..],book));
    let data = """
        {"obj":{"hidden":1},"name":"first","name":"last","obj":{"a":0,"z":2,"a":1}}
    """;
    var count = 0;
    var result: u8[>..] = [];
    assert(ooxml_edit::merge_template(book,data,count,result) == "");
    assert(count == 3 && find(result[..],"\"unresolvedPlaceholders\":[\"obj.hidden\"]") > 0);
    var node: u8[>..] = [];
    assert(ooxml::get_node_json(book,"/body/p[1]",0,node));
    assert(find(node[..],"{\\\"a\\\":1,\\\"z\\\":2}|1|{{obj.hidden}}|last") > 0);
}

fn test_merge_all_stories_and_limits() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(bytes,"{{body}} {{body}} {{missing}}") && opc::open(bytes[..],book));
    let parts: const u8[:][5] = ["word/header1.xml","word/footer1.xml","word/comments.xml","word/footnotes.xml","word/endnotes.xml"];
    let tags: const u8[:][5] = ["hdr","ftr","comments","footnotes","endnotes"];
    for part,i in parts {
        let src = str("<w:",tags[i]," xmlns:w=\"",markup::WORD_NS,"\"><w:p><w:r><w:t>{{story}}</w:t></w:r></w:p></w:",tags[i],">");
        assert(opc::set_part(book,part,src[..]));
    }
    let before = office_dump::fingerprint(book);
    var count = 0;
    var result: u8[>..] = [];
    var huge = str("{\"");
    for _ in 1025 { huge.push('x'); }
    huge.append("\":0}");
    assert(ooxml_edit::merge_template(book,huge[..],count,result) == "use.office.template_data_limit");
    var deep = str("{\"a\":");
    for _ in 65 { deep.push('['); }
    for _ in 65 { deep.push(']'); }
    deep.push('}');
    assert(ooxml_edit::merge_template(book,deep[..],count,result) == "use.office.template_data_limit");
    assert(ooxml_edit::merge_template(book,"{\"body\":\"\\u0000\",\"story\":\"changed\"}",count,result) == "use.office.template_value_invalid");
    assert(office_dump::fingerprint(book)[..] == before[..]);
    assert(ooxml_edit::merge_template(book,"{\"body\":\"text\",\"story\":\"shared\"}",count,result) == "");
    assert(count == 7);
    assert(find(result[..],"\"changedParts\":[\"/word/comments.xml\",\"/word/document.xml\",\"/word/endnotes.xml\",\"/word/footer1.xml\",\"/word/footnotes.xml\",\"/word/header1.xml\"]") > 0);
    for part in parts { assert(find(opc::read(book,part),"shared") > 0); }
}
