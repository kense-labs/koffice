import std;
import koffice_docx;

fn test_sheet_selector_grammar() {
    let valid: const u8[:][12] = ["sheet > table[1]", "Sheet1!table", "/Sheet1/table[name=Items][styleFamily=medium]",
        "dataValidation[type=list]", "table:contains('a, b')", "cell[value>4 and not(empty)]",
        "namedrange[path=/namedrange[@name=A][@scope=workbook]]", "table,cell", "sheet:has(table)",
        "filterColumn[2] > filterValue", "conditionalFormatting[type=cellIs]", "unknown-node"];
    let invalid: const u8[:][14] = ["table column","Sheet1/table","table[name!=Other]","table[0]","table[]",
        "table[=value]","table[name=]","table[name='abc]","table:has()","table > > cell","table,,cell",
        "table[item and ]","[a]",""];
    for selector in valid { assert(ooxml::valid_sheet_selector(selector)); }
    for selector in invalid { assert(!ooxml::valid_sheet_selector(selector)); }
}
