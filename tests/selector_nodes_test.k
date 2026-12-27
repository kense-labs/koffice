import std;
import koffice_docx;
import koffice_opc;

fn test_selector_chains_use_real_parent_fields_and_preserve_order_with_union_and_limit() {
    let page = """
        {"path":"/slide[1]","type":"slide","tag":"slide","text":"A","childCount":2,"format":{"slideId":"256"},"children":[{"path":"/slide[1]/shape[1]","type":"placeholder","tag":"shape","text":"A","childCount":1,"format":{"title":"true","width":"2.54cm"},"children":[{"path":"/slide[1]/shape[1]/paragraph[1]","tag":"paragraph","type":"paragraph","text":"A","childCount":0}]},{"path":"/slide[1]/shape[2]","type":"shape","tag":"shape","text":"","childCount":0}]}
    """;
    var tree = ooxml::SelectorTree { .. };
    var plan = ooxml::SelectorPlan { .. };
    assert(ooxml::selector_index(page,tree) && tree.nodes.len == 4);
    assert(ooxml::selector_plan("shape, slide[slideId=256] > title, textbox[1] > p",plan));
    var out: u8[>..] = [];
    var total = 0;
    ooxml::selector_collect(page,tree,plan,2,out,total);
    assert(total == 3 && find(out[..],"children") < 0 && find(out[..],"shape[2]") < 0);
    assert(find(out[..],"/paragraph[1]") > find(out[..],"placeholder"));
    assert(ooxml::selector_plan("slide[1] > shape[(title and width >= 72pt) or id=5]:text",plan));
    assert(ooxml::selector_match(tree,plan,1) && !ooxml::selector_match(tree,plan,3));
    assert(ooxml::selector_plan("shape[last()]:empty",plan));
    assert(!ooxml::selector_match(tree,plan,1) && ooxml::selector_match(tree,plan,3));
    assert(ooxml::selector_plan("placeholder[last()]:has(title)",plan) && ooxml::selector_match(tree,plan,1));
}

fn test_selector_stream_resets_child_state_but_retains_worksheet_ancestors() {
    var tree = ooxml::SelectorTree { .. };
    var plan = ooxml::SelectorPlan { .. };
    assert(ooxml::selector_index("{\"path\":\"/Other\",\"tag\":\"sheet\",\"type\":\"worksheet\"}",tree));
    let first = tree.pool.len;
    assert(ooxml::selector_plan("/Other/worksheet > row[2] > cell[value~=yes]",plan));
    for n in 2 {
        ooxml::selector_reset(tree,1);
        assert(tree.pool.len == first && tree.nodes.len == 1);
        let row = str("{\"path\":\"/Other/row[",n+1,"]\",\"tag\":\"row\",\"type\":\"row\",\"children\":[",
            "{\"path\":\"/Other/A",n+1,"\",\"tag\":\"cell\",\"type\":\"cell\",\"text\":\"YES\"}]}");
        assert(ooxml::selector_index(row[..],tree,0));
        assert(ooxml::selector_match(tree,plan,2) == (n == 1));
    }
    assert(ooxml::selector_plan("Other!A, Other!row[1]",plan) && !ooxml::selector_match(tree,plan,2));
    assert(ooxml::selector_plan("Other!cell[1]",plan) && !ooxml::selector_match(tree,plan,2));
    assert(ooxml::selector_plan("Other!cell",plan) && ooxml::selector_match(tree,plan,2));
    assert(ooxml::selector_plan("Other!worksheet",plan) && !ooxml::selector_match(tree,plan,0));
}

fn test_selector_unicode_lowercase_and_final_sigma_context() {
    assert(ooxml::selector_contains("ÉTÉ ПРИВЕТ İPEK","été привет i̇pek"));
    assert(ooxml::selector_contains("ΟΣ ΣΣ Σ ΆΣ ΑΣ́Α","ος σς σ άς ασ́α"));
    assert(!ooxml::selector_contains("ΟΣ","οσ"));
    assert(!ooxml::selector_contains("Straße","STRASSE"));
}
