import std;
import koffice_opc;
import koffice_docx;
import koffice_xml;

fn test_ooxml_docx_add_query_replace_swap_remove_and_merge() {
    var raw: u8[>..] = [];
    assert(markup::create_blank_docx(raw));
    var book = opc::Book { .. };
    assert(opc::open(raw[..], book));

    var p1: u8[>..] = []; var n1: u8[>..] = [];
    var p2: u8[>..] = []; var n2: u8[>..] = [];
    assert(ooxml_edit::add_paragraph(book, "Hello {{user}} draft", p1, n1));
    assert(p1[..] == "/body/p[1]");
    assert(ooxml_edit::add_paragraph(book, "Second draft line", p2, n2));
    assert(p2[..] == "/body/p[2]");

    var q_arr: u8[>..] = []; var q_tot: i64 = 0;
    assert(ooxml::query_json(book, "paragraph", 10, q_arr, q_tot));
    assert(q_tot == 2);

    var m: i64 = 0; var cpart: u8[>..] = [];
    assert(ooxml_edit::replace_text(book, "/body", "draft", "final", 0, m, cpart));
    assert(m == 2);

    var rep: i64 = 0;
    assert(ooxml_edit::merge_template_json(book, "{\"user\":\"KOffice\"}", rep));
    assert(rep == 1);

    assert(ooxml_edit::swap_nodes(book, "/body/p[1]", "/body/p[2]"));
    var got: u8[>..] = [];
    assert(ooxml::get_node_json(book, "/body/p[1]", 1, got));
    assert(find(got[..], "Second final line") > 0);

    assert(ooxml_edit::remove_node(book, "/body/p[2]"));
    assert(ooxml::query_json(book, "paragraph", 10, q_arr, q_tot));
    assert(q_tot == 1);
}

fn test_ooxml_atomic_batch_rollback_on_failure() {
    var raw: u8[>..] = [];
    assert(markup::create_blank_docx(raw));
    var book = opc::Book { .. };
    assert(opc::open(raw[..], book));

    var applied: i64 = 0;
    // Second op targets non-existent /body/p[99] -> entire batch MUST roll back!
    let bad_batch = """[{"type":"add-paragraph","text":"Should rollback"},{"type":"remove","path":"/body/p[99]"}]""";
    assert(!ooxml_edit::apply_batch_json(book, bad_batch, applied));
    var q_arr: u8[>..] = []; var q_tot: i64 = 0;
    assert(ooxml::query_json(book, "paragraph", 10, q_arr, q_tot));
    assert(q_tot == 0);

    let good_batch = """[{"type":"add-paragraph","text":"Alpha"},{"type":"add-paragraph","text":"Beta"}]""";
    assert(ooxml_edit::apply_batch_json(book, good_batch, applied));
    assert(applied == 2);
    assert(ooxml::query_json(book, "paragraph", 10, q_arr, q_tot));
    assert(q_tot == 2);
}

fn test_ooxml_xlsx_and_pptx_mutations() {
    var xraw: u8[>..] = [];
    assert(markup::create_blank_xlsx(xraw));
    var xbook = opc::Book { .. };
    assert(opc::open(xraw[..], xbook));
    var node: u8[>..] = [];
    assert(ooxml_edit::set_value(xbook, "/Sheet1/A1", "Revenue", false, node));
    assert(find(node[..], "Revenue") > 0);
    assert(ooxml_edit::set_value(xbook, "/Sheet1/B1", "42", true, node));
    assert(find(node[..], "42") > 0);

    var praw: u8[>..] = [];
    assert(markup::create_blank_pptx(praw));
    var pbook = opc::Book { .. };
    assert(opc::open(praw[..], pbook));
    var spath: u8[>..] = [];
    assert(ooxml_edit::add_slide(pbook, spath, node));
    assert(spath[..] == "/slide[1]");
}

fn test_xlsx_set_preserves_order_for_formula_writes() {
    var raw: u8[>..] = [];
    assert(markup::create_blank_xlsx(raw));
    var book = opc::Book { .. };
    assert(opc::open(raw[..],book));
    var node: u8[>..] = [];
    assert(ooxml_edit::set_value(book,"/Sheet1/B2","4",true,node));
    assert(ooxml_edit::set_value(book,"/Sheet1/B1","3",true,node));
    assert(ooxml_edit::set_value(book,"/Sheet1/A1","label",false,node));
    assert(ooxml_edit::set_value(book,"/Sheet1/B1","5",true,node));
    let sheet = opc::read(book,"xl/worksheets/sheet1.xml");
    var rows: xml_dom::Span[>..] = [];
    assert(xml_dom::find_spans_at_depth(sheet,"row",3,rows));
    assert(rows.len == 2);
    let first = sheet[rows[0].start..rows[0].end];
    assert(find(first,"r=\"A1\"") > 0 && find(first,"r=\"B1\"") > find(first,"r=\"A1\""));
    assert(find(first,"<v>5</v>") > 0 && find(first,"<v>3</v>") < 0);
    assert(find(sheet[rows[1].start..rows[1].end],"r=\"B2\"") > 0);
}
