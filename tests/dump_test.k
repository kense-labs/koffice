import std;
import json;
import koffice_docx;
import koffice_opc;

fn test_dump_blank_fingerprints_and_sizes() {
    let sizes: i64[3] = [317,324,325];
    let kinds: i64[3] = [opc::KIND_WORD,opc::KIND_SPREADSHEET,opc::KIND_PRESENTATION];
    for kind,i in kinds {
        var blank = opc::Book { .. };
        assert(office_dump::blank(kind,blank));
        let digest = office_dump::fingerprint(blank);
        assert(digest.len == 64);
        var plan = office_dump::Plan { .. };
        assert(office_dump::collect(blank,plan) == "" && plan.count == 0);
        var compact: u8[>..] = [];
        office_dump::artifact(kind,digest[..],digest[..],plan.mutations[..],compact);
        var pretty: u8[>..] = [];
        assert(office_dump::pretty(compact[..],pretty));
        assert(pretty.len == sizes[i] && pretty[pretty.len-1] == '\n');
    }
}

fn test_dump_part_hash_is_order_independent_and_includes_binary_payloads() {
    var a = opc::Book { .. };
    var b = opc::Book { .. };
    assert(opc::set_part(a,"media/a.bin","\x00\xff") && opc::set_part(a,"sheet.xml","<sheet/>"));
    assert(opc::set_part(b,"sheet.xml","<sheet/>") && opc::set_part(b,"media/a.bin","\x00\xff"));
    assert(office_dump::fingerprint(a)[..] == office_dump::fingerprint(b)[..]);
    assert(office_dump::differing_part(a,b).len == 0);
    assert(opc::set_part(b,"media/a.bin","\x00\x01"));
    assert(office_dump::fingerprint(a)[..] != office_dump::fingerprint(b)[..]);
    assert(office_dump::differing_part(a,b)[..] == "media/a.bin");
    assert(opc::set_part(b,"a.bin",""));
    assert(office_dump::differing_part(a,b)[..] == "a.bin");
}

fn test_dump_table_and_filter_decode_rejects_unknown_fields() {
    let bad: const u8[:][3] = [
        "{\"column\":0,\"unused\":1,\"criteria\":{\"type\":\"blanks\"}}",
        "{\"column\":0,\"criteria\":{\"type\":\"blanks\",\"unused\":1}}",
        "{\"column\":0,\"criteria\":{\"type\":\"values\",\"values\":[1]}}",
    ];
    for value in bad {
        var filter = ooxml::AutoFilter { .. };
        assert(ooxml::append_filter_json(value,filter) == ooxml::FILTER_USAGE && filter.columns.len == 0);
    }
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let source = "{\"name\":\"Sales\",\"range\":\"A1:A8\",\"columns\":[{\"name\":\"Colour\"}],\"filters\":[{\"column\":0,\"criteria\":{\"type\":\"values\",\"values\":[\"Green\"]}}]}";
    let root,err = json::parse(source,nodes,decoded);
    assert(err.len == 0);
    var table = ooxml::Table { .. };
    var filter = ooxml::AutoFilter { .. };
    assert(office_dump::decode_table(root,table,filter));
    assert(table.name[..] == "Sales" && table.header_row && ooxml::table_column(table,0) == "Colour");
    assert(filter.columns.len == 1 && ooxml::filter_value(filter,0) == "Green");
}

fn test_dump_conditional_colors_and_thresholds_round_trip() {
    var rule = ooxml::ConditionalRule { .. };
    rule.kind.append("dataBar");
    rule.color.append("11AAFF");
    rule.min_value.append("number:0");
    rule.max_value.append("percent:90");
    rule.refs.append("A1:A7 B1:B7");
    rule.min_length = 2;
    rule.stop = true;
    var raw = str("{\"operation\":\"add-conditional-format\"");
    assert(office_dump::conditional(raw,rule));
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let root,err = json::parse(raw[..],nodes,decoded);
    assert(err.len == 0);
    var restored = ooxml::ConditionalRule { .. };
    assert(office_dump::decode_conditional(json::member(root,"conditionalFormat"),restored));
    assert(restored.color[..] == rule.color[..] && restored.stop && restored.min_length == 2);
    assert(restored.refs[..] == rule.refs[..] && restored.max_value[..] == rule.max_value[..]);
}

fn test_dump_boolean_sheet_values() {
    let src = "<worksheet><sheetData><row r=\"1\"><c r=\"A1\" t=\"b\"><v>1</v></c><c r=\"B1\" t=\"b\"><v>0</v></c></row></sheetData></worksheet>";
    var plan = office_dump::Plan { .. };
    var cached = false;
    assert(office_dump::sheet_cells(src,"/Sheet1",plan,cached));
    assert(plan.count == 2 && !cached);
    assert(find(plan.mutations[..],"\"type\":\"boolean\",\"value\":true") > 0);
    assert(find(plan.mutations[..],"\"type\":\"boolean\",\"value\":false") > 0);
}
