import std;
import koffice_opc;
import koffice_docx;
import koffice_xlsx;

fn test_validation_clock_precision_and_formula_sources() {
    var first = str("00:00");
    assert(xlsx_ops::normalize_formula("time",first,false) == "" && first[..] == "0.0");
    var midnight = str("23:59:59");
    assert(xlsx_ops::normalize_formula("time",midnight,false) == "" && midnight[..] == "0.999988425925926");
    var early = str("1900-03-01");
    assert(xlsx_ops::normalize_formula("date",early,false) == "" && early[..] == "61");
    var external = str("=INDIRECT(\"A1:A3\")");
    assert(xlsx_ops::normalize_formula("list",external,false) == "" && external[..] == "INDIRECT(\"A1:A3\")");
    var spill = str("=$A$1#");
    assert(xlsx_ops::normalize_formula("list",spill,false) == "" && spill[..] == "$A$1#");
    var literal = str("甲,乙,丙");
    assert(xlsx_ops::normalize_formula("list",literal,false) == "" && literal[..] == "\"甲,乙,丙\"");
    var invalid = str("\"a\"b\"");
    assert(xlsx_ops::normalize_formula("list",invalid,false) == xlsx_ops::VALIDATION_LIST);
}

fn test_validation_prefixed_sheet_and_collection() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    let part = "xl/worksheets/sheet1.xml";
    assert(opc::set_part(book,part,"""
        <x:worksheet xmlns:x="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><x:sheetData/><x:dataValidations count="0"/><x:pageMargins left="1"/></x:worksheet>
    """));
    var edit = xlsx_ops::ValidationEdit { .. };
    var rule = ooxml::ValidationRule { .. };
    assert(xlsx_ops::open_validation(book,"/Sheet1",true,edit,rule) == "");
    rule.kind.append("custom");
    rule.first.append("=A1<7");
    rule.refs.append("A2:A1");
    assert(xlsx_ops::save_validation(book,edit,rule,false) == "");
    let saved = opc::read(book,part);
    assert(find(saved,"<x:dataValidations count=\"1\"><x:dataValidation ") >= 0);
    assert(find(saved,"<x:formula1>A1&lt;7</x:formula1></x:dataValidation></x:dataValidations><x:pageMargins") >= 0);
    var node: u8[>..] = [];
    assert(ooxml::get_node_json(book,"/Sheet1/dataValidation[1]",0,node));
    assert(find(node[..],"\"ref\":\"A1:A2\"") >= 0);
}

fn test_validation_rejects_bad_existing_attributes() {
    var unknown = ooxml::ValidationRule { .. };
    assert(!ooxml::read_validation("<dataValidation sqref=\"A1\" type=\"bad\"/>",unknown));
    var bad = ooxml::ValidationRule { .. };
    assert(!ooxml::read_validation("<dataValidation sqref=\"A1\" type=\"list\" allowBlank=\"perhaps\"/>",bad));
    var duplicate = ooxml::ValidationRule { .. };
    assert(!ooxml::read_validation("<dataValidation sqref=\"A1\" type=\"list\"><formula1>A1</formula1><formula1>B1</formula1></dataValidation>",duplicate));
}

fn test_validation_foreign_names_do_not_take_worksheet_indices() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    let part = "xl/worksheets/sheet1.xml";
    let vendor = "<v:dataValidation sqref=\"A1\" type=\"list\"><v:formula1>Keep</v:formula1></v:dataValidation>";
    let shadow = "<dataValidation xmlns=\"urn:vendor\" sqref=\"B1\" type=\"list\"><formula1>Keep</formula1></dataValidation>";
    let sheet = str("<?xml version=\"1.0\"?><worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" xmlns:v=\"urn:vendor\">",
                    "<sheetData/><dataValidations count=\"1\" xmlns:r=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\">",
                    vendor,shadow,"<r:dataValidation sqref=\"C1\" type=\"list\"><r:formula1>Source</r:formula1></r:dataValidation>",
                    "</dataValidations></worksheet>");
    assert(opc::set_part(book,part,sheet[..]));
    var edit = xlsx_ops::ValidationEdit { .. };
    var rule = ooxml::ValidationRule { .. };
    let path = "/Sheet1/dataValidation[1]";
    assert(xlsx_ops::open_validation(book,path,false,edit,rule) == "");
    assert(edit.rules.len == 1 && rule.refs[..] == "C1");
    rule.prompt.append("Select");
    assert(xlsx_ops::save_validation(book,edit,rule,false) == "");
    let saved = opc::read(book,part);
    assert(find(saved,vendor) >= 0 && find(saved,shadow) >= 0);
    var node: u8[>..] = [];
    assert(ooxml::get_node_json(book,path,0,node));
    assert(find(node[..],"\"ref\":\"C1\"") >= 0 && find(node[..],"\"prompt\":\"Select\"") >= 0);
    var remove = xlsx_ops::ValidationEdit { .. };
    var old = ooxml::ValidationRule { .. };
    assert(xlsx_ops::open_validation(book,path,false,remove,old) == "");
    assert(xlsx_ops::save_validation(book,remove,old,true) == xlsx_ops::VALIDATION_UNKNOWN);
    assert(opc::read(book,part) == saved);
}

fn test_validation_foreign_collection_cannot_be_edited() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    let part = "xl/worksheets/sheet1.xml";
    let sheet = """
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData/><dataValidations xmlns="urn:vendor" count="1">
            <dataValidation type="list" sqref="A1"><formula1>Keep</formula1></dataValidation>
          </dataValidations>
        </worksheet>
    """;
    assert(opc::set_part(book,part,sheet));
    var edit = xlsx_ops::ValidationEdit { .. };
    var rule = ooxml::ValidationRule { .. };
    assert(xlsx_ops::open_validation(book,"/Sheet1/dataValidation[1]",false,edit,rule) == "use.office.node_not_found");
    assert(xlsx_ops::open_validation(book,"/Sheet1",true,edit,rule) == xlsx_ops::VALIDATION_INVALID);
    assert(opc::read(book,part) == sheet);
}
