import std;
import koffice_docx;
import koffice_opc;
import koffice_xlsx;

const TABLE_SHEET: const u8[:] = "xl/worksheets/sheet1.xml";
const TABLE_RELS: const u8[:] = "xl/worksheets/_rels/sheet1.xml.rels";
const TABLE_ONE: const u8[:] = "xl/tables/table1.xml";

fn blank_table_book(book: opc::Book&) {
    var bytes: u8[>..] = [];
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
}

fn add_test_table(book: opc::Book&, name: const u8[:], area: const u8[:], values: bool = false) -> const u8[:] {
    var edit = xlsx_ops::TableEdit { .. };
    var table = ooxml::Table { .. };
    var filter = ooxml::AutoFilter { .. };
    let opened = xlsx_ops::open_table(book,"/sheet1",true,edit,table,filter);
    if opened.len > 0 { return opened; }
    assert(edit.sheet[..] == "Sheet1");
    table.name.append(name);
    table.refs.append(area);
    ooxml::append_table_column(table,"Item & SKU");
    ooxml::append_table_column(table,"Qty");
    if values {
        assert(ooxml::append_filter_json("{\"column\":0,\"criteria\":{\"type\":\"values\",\"values\":[\"April\",\"May\"]}}",filter) == "");
    }
    return xlsx_ops::save_table(book,edit,table,filter,false);
}

fn remove_test_table(book: opc::Book&, path: const u8[:]) -> const u8[:] {
    var edit = xlsx_ops::TableEdit { .. };
    var table = ooxml::Table { .. };
    var filter = ooxml::AutoFilter { .. };
    let opened = xlsx_ops::open_table(book,path,false,edit,table,filter);
    if opened.len > 0 { return opened; }
    return xlsx_ops::save_table(book,edit,table,filter,true);
}

fn test_table_add_reopen_and_remove() {
    var book = opc::Book { .. };
    blank_table_book(book);
    assert(add_test_table(book,"Sales","B2:C5") == "");
    let sheet = opc::read(book,TABLE_SHEET);
    assert(find(sheet,"<tableParts count=\"1\">") >= 0);
    assert(find(sheet,"<c r=\"B2\" t=\"inlineStr\"><is><t>Item &amp; SKU</t></is></c>") >= 0);
    assert(find(opc::read(book,TABLE_RELS),"Target=\"../tables/table1.xml\"") >= 0);
    assert(find(opc::read(book,"[Content_Types].xml"),"/xl/tables/table1.xml") >= 0);
    var zip: u8[>..] = [];
    var reopened = opc::Book { .. };
    assert(opc::save_book(book,zip) && opc::open(zip[..],reopened));
    var table = ooxml::Table { .. };
    var filter = ooxml::AutoFilter { .. };
    assert(ooxml::sheet_table(reopened,TABLE_SHEET,1,table,filter));
    assert(table.id == 1 && table.mutable && table.name[..] == "Sales" && table.style[..] == "TableStyleMedium2");
    assert(ooxml::table_column(table,0) == "Item & SKU" && filter.refs[..] == "B2:C5");
    assert(remove_test_table(reopened,"/Sheet1/table[1]") == "");
    assert(opc::index(reopened,TABLE_ONE) < 0 && find(opc::read(reopened,TABLE_SHEET),"tableParts") < 0);
    assert(find(opc::read(reopened,TABLE_RELS),"/table\"") < 0);
    assert(find(opc::read(reopened,"[Content_Types].xml"),"/xl/tables/") < 0);
    assert(find(opc::read(reopened,TABLE_SHEET),"Item &amp; SKU") >= 0);
}

fn test_table_relationship_ids_and_part_numbers_are_independent() {
    var book = opc::Book { .. };
    blank_table_book(book);
    let prior = opc::relation(1,"drawing","../drawings/drawing1.xml");
    assert(opc::set_part(book,TABLE_RELS,opc::relations(prior[..])[..]));
    assert(add_test_table(book,"Sales","A1:B4") == "");
    assert(add_test_table(book,"Orders","A5:B8") == "");
    assert(remove_test_table(book,"/Sheet1/table[1]") == "");
    assert(add_test_table(book,"Stock","C1:D7") == "");
    var parts = ooxml::TableParts { .. };
    assert(ooxml::read_table_parts(book,TABLE_SHEET,parts) && parts.items.len == 2);
    assert(ooxml::table_rid(parts,0) == "rId3" && ooxml::table_rid(parts,1) == "rId2");
    assert(ooxml::table_part(parts,0) == "xl/tables/table2.xml" && ooxml::table_part(parts,1) == TABLE_ONE);
    assert(find(opc::read(book,TABLE_ONE),"id=\"3\" name=\"Stock\"") >= 0);
    assert(find(opc::read(book,TABLE_RELS),prior[..]) >= 0);
}

fn test_table_preserve_filter_values_and_exclude_totals() {
    var book = opc::Book { .. };
    blank_table_book(book);
    assert(add_test_table(book,"Sales","A1:B4",true) == "");
    var edit = xlsx_ops::TableEdit { .. };
    var table = ooxml::Table { .. };
    var filter = ooxml::AutoFilter { .. };
    assert(xlsx_ops::open_table(book,"/sheet1/table[1]",false,edit,table,filter) == "");
    assert(filter.values.len == 2 && ooxml::filter_value(filter,1) == "May");
    table.totals_row = true;
    assert(xlsx_ops::save_table(book,edit,table,filter,false) == "");
    var updated = ooxml::Table { .. };
    var saved = ooxml::AutoFilter { .. };
    assert(ooxml::sheet_table(book,TABLE_SHEET,1,updated,saved));
    assert(updated.totals_row && saved.refs[..] == "A1:B3" && saved.values.len == 2);
    assert(ooxml::filter_value(saved,0) == "April" && ooxml::filter_value(saved,1) == "May");
    updated.header_row = false;
    assert(xlsx_ops::save_table(book,edit,updated,saved,false) == "use.office.spreadsheet_table_filter_header_required");
    var cleared = ooxml::AutoFilter { .. };
    assert(xlsx_ops::save_table(book,edit,updated,cleared,false) == "");
    assert(find(opc::read(book,TABLE_ONE),"autoFilter") < 0);
}

fn test_table_collisions_and_unknown_links_are_atomic() {
    var book = opc::Book { .. };
    blank_table_book(book);
    let sheet = str("<worksheet xmlns=\"",markup::XL_NS,"\"><sheetData/><mergeCells count=\"1\"><mergeCell ref=\"G1:H1\"/></mergeCells></worksheet>");
    assert(opc::set_part(book,TABLE_SHEET,sheet[..]));
    assert(add_test_table(book,"Sales","A1:B4") == "");
    let n = book.buffer.len;
    assert(add_test_table(book,"sales","C1:D4") == xlsx_ops::TABLE_COLLISION);
    assert(add_test_table(book,"More","B4:C5") == "use.office.spreadsheet_table_overlap");
    assert(add_test_table(book,"Extra","F1:G4") == "use.office.spreadsheet_table_merge_overlap");
    assert(book.buffer.len == n);
    let links = opc::relations(opc::relation(1,"table","tables/table1.xml")[..]);
    assert(opc::set_part(book,"xl/_rels/other.xml.rels",links[..]));
    let unchanged = book.buffer.len;
    assert(remove_test_table(book,"/Sheet1/table[1]") == "use.office.spreadsheet_table_relationships_unsupported");
    assert(book.buffer.len == unchanged && opc::index(book,TABLE_ONE) >= 0);
}

fn test_table_rename_rewrites_local_and_global_references_atomically() {
    var book = opc::Book { .. };
    blank_table_book(book);
    let data = str("<worksheet xmlns=\"",markup::XL_NS,"\"><sheetData><row r=\"2\">",
        "<c r=\"A2\"><f>[@Qty]*2</f><v>8</v></c><c r=\"B2\"><v>4</v></c>",
        "<c r=\"D2\"><f>SUM(Sales[Qty])</f><v>4</v></c></row></sheetData>",
        "<conditionalFormatting sqref=\"A2\"><cfRule><formula>Sales[Qty]&gt;0</formula></cfRule></conditionalFormatting>",
        "<dataValidations><dataValidation type=\"list\" sqref=\"B4\"><formula1>Sales[Qty]</formula1></dataValidation></dataValidations></worksheet>");
    assert(opc::set_part(book,TABLE_SHEET,data[..]));
    assert(add_test_table(book,"Sales","A1:B4") == "");
    assert(xlsx_ops::add_named_range(book,"Amount","Sales[Qty]"));
    let chart = "xl/charts/chart1.xml";
    assert(opc::set_part(book,chart,"<c:chart xmlns:c=\"urn:chart\"><c:f>Sales[Qty]</c:f><c:numCache/></c:chart>"));
    let before = book.buffer.len;
    assert(remove_test_table(book,"/Sheet1/table[1]") == xlsx_ops::TABLE_REFERENCED);
    assert(book.buffer.len == before);
    var edit = xlsx_ops::TableEdit { .. };
    var table = ooxml::Table { .. };
    var filter = ooxml::AutoFilter { .. };
    assert(xlsx_ops::open_table(book,"/Sheet1/table[1]",false,edit,table,filter) == "");
    table.name.clear();
    table.name.append("Orders");
    table.display_name.clear();
    table.pool.clear();
    table.columns.clear();
    ooxml::append_table_column(table,"Product");
    ooxml::append_table_column(table,"Units");
    table.totals_row = true;
    assert(xlsx_ops::save_table(book,edit,table,filter,false) == xlsx_ops::TABLE_REWRITE);
    assert(book.buffer.len == before && find(opc::read(book,chart),"Sales[Qty]") >= 0);
    table.totals_row = false;
    assert(xlsx_ops::save_table(book,edit,table,filter,false) == "");
    let sheet = opc::read(book,TABLE_SHEET);
    assert(find(sheet,"<f>[@Units]*2</f><v>8</v>") >= 0 && find(sheet,"SUM(Orders[Units])") >= 0);
    assert(find(sheet,"<formula>Orders[Units]&gt;0</formula>") >= 0);
    assert(find(sheet,"<formula1>Orders[Units]</formula1>") >= 0);
    assert(find(opc::read(book,"xl/workbook.xml"),">Orders[Units]</definedName>") >= 0);
    assert(find(opc::read(book,chart),">Orders[Units]</c:f><c:numCache/>") >= 0);
}

fn test_table_resize_drops_formula_caches_but_retains_inputs() {
    var book = opc::Book { .. };
    blank_table_book(book);
    let data = str("<worksheet xmlns=\"",markup::XL_NS,"\"><sheetData><row r=\"2\">",
        "<c r=\"B2\"><v>4</v></c><c r=\"D2\"><f>SUM(Sales[Qty])</f><v>4</v></c>",
        "<c r=\"E2\"><f>D2+1</f><v>5</v></c></row></sheetData></worksheet>");
    assert(opc::set_part(book,TABLE_SHEET,data[..]));
    assert(add_test_table(book,"Sales","A1:B4") == "");
    let chart = "xl/charts/chart1.xml";
    assert(opc::set_part(book,chart,"<chart><f>Sales[Qty]</f><numCache><pt/></numCache><strCache/><extLst/></chart>"));
    var edit = xlsx_ops::TableEdit { .. };
    var table = ooxml::Table { .. };
    var filter = ooxml::AutoFilter { .. };
    assert(xlsx_ops::open_table(book,"/Sheet1/table[1]",false,edit,table,filter) == "");
    table.refs.clear();
    table.refs.append("A1:B6");
    assert(xlsx_ops::save_table(book,edit,table,filter,false) == "");
    let sheet = opc::read(book,TABLE_SHEET);
    assert(find(sheet,"<c r=\"B2\"><v>4</v></c>") >= 0);
    assert(find(sheet,"<f>SUM(Sales[Qty])</f></c>") >= 0 && find(sheet,"<f>D2+1</f></c>") >= 0);
    assert(opc::read(book,chart) == "<chart><f>Sales[Qty]</f><extLst/></chart>");
}

fn test_table_unknown_content_is_preserved_or_rejected() {
    var book = opc::Book { .. };
    blank_table_book(book);
    assert(add_test_table(book,"Sales","B2:C4") == "");
    let style = "<s:tableStyleInfo name=\"TableStyleLight5\" x:uid=\"99\"><x:custom/></s:tableStyleInfo>";
    let prefix = str("<s:table xmlns:s=\"",markup::XL_NS,"\" xmlns:x=\"urn:vendor\" x:uid=\"7\" id=\"1\" name=\"Sales\" ref=\"B2:C4\">");
    let columns = "<s:tableColumns count=\"2\"><s:tableColumn id=\"1\" name=\"Item\"/><s:tableColumn id=\"2\" name=\"Qty\"/>";
    let ext = "<s:extLst><x:keep/></s:extLst></s:table>";
    for i in 4 {
        let raw = str(prefix[..],"<s:autoFilter ref=\"B2:C4\">",if i == 0 { "<!--keep-->" } else { "" },
            "</s:autoFilter>",columns,if i == 1 { "<!--key-->" } else { "" },"</s:tableColumns>",style,ext);
        assert(opc::set_part(book,TABLE_ONE,raw[..]));
        var edit = xlsx_ops::TableEdit { .. };
        var table = ooxml::Table { .. };
        var filter = ooxml::AutoFilter { .. };
        assert(xlsx_ops::open_table(book,"/Sheet1/table[1]",false,edit,table,filter) == "");
        table.style.clear();
        if i != 2 { table.style.append("TableStyleMedium8"); }
        let before = book.buffer.len;
        let error = xlsx_ops::save_table(book,edit,table,filter,false);
        if i < 3 {
            assert(error == (if i == 0 { ooxml::FILTER_UNKNOWN } else { xlsx_ops::TABLE_UNKNOWN }));
            assert(book.buffer.len == before && opc::read(book,TABLE_ONE) == raw[..]);
        } else {
            assert(error == "");
            let saved = opc::read(book,TABLE_ONE);
            assert(find(saved,"TableStyleMedium8") >= 0 && find(saved,"x:uid=\"7\"") >= 0);
            assert(find(saved,"x:uid=\"99\"") >= 0 && find(saved,"<x:custom/>") >= 0 && ends_with(saved,ext));
        }
    }
}

fn test_table_worksheet_filter_and_named_range_collisions() {
    var book = opc::Book { .. };
    blank_table_book(book);
    let sheet = str("<worksheet xmlns=\"",markup::XL_NS,"\"><sheetData/><autoFilter ref=\"B3:D9\"/></worksheet>");
    assert(opc::set_part(book,TABLE_SHEET,sheet[..]));
    assert(xlsx_ops::add_named_range(book,"Inventory","Sheet1!A1"));
    assert(add_test_table(book,"inventory","E2:F3") == xlsx_ops::TABLE_COLLISION);
    assert(add_test_table(book,"Sales","A2:B3") == "use.office.spreadsheet_table_filter_overlap");
    assert(opc::index(book,TABLE_ONE) < 0 && opc::read(book,TABLE_SHEET) == sheet[..]);
}

fn test_sort_filtered_table_moves_only_data_and_preserves_criteria_and_side_columns() {
    var book = opc::Book { .. };
    blank_table_book(book);
    let xml = str("<worksheet xmlns=\"",markup::XL_NS,"\"><sheetData>",
        "<row r=\"3\" hidden=\"1\"><c r=\"A3\"><v>31</v></c><c r=\"B3\" t=\"inlineStr\"><is><t>April</t></is></c><c r=\"C3\"><v>9</v></c></row>",
        "<row r=\"4\"><c r=\"A4\"><v>42</v></c><c r=\"B4\" t=\"inlineStr\"><is><t>May</t></is></c><c r=\"C4\"><v>3</v></c></row>",
        "</sheetData></worksheet>");
    assert(opc::set_part(book,TABLE_SHEET,xml[..]));
    assert(add_test_table(book,"Sales","B2:C4",true) == "");
    let before = str(opc::read(book,TABLE_SHEET));
    let detail = str(opc::read(book,TABLE_ONE));
    var plan = xlsx_ops::SortPlan { .. };
    plan.keys.push(xlsx_ops::SortKey { col:2,asc:true });
    assert(xlsx_ops::parse_sort_range("B2:C4",plan));
    assert(xlsx_ops::sort_range(book,"/Sheet1",plan) == "use.office.spreadsheet_sort_table_partial");
    assert(opc::read(book,TABLE_SHEET) == before[..]);
    plan.header = true;
    assert(xlsx_ops::sort_range(book,"/Sheet1",plan) == "");
    var zip: u8[>..] = [];
    var reopened = opc::Book { .. };
    assert(opc::save_book(book,zip) && opc::open(zip[..],reopened));
    assert(opc::read(reopened,TABLE_ONE) == detail[..]);
    let saved = opc::read(reopened,TABLE_SHEET);
    assert(find(saved,"<row r=\"3\" hidden=\"1\"><c r=\"A3\"><v>31</v></c><c r=\"B3\" t=\"inlineStr\"><is><t>May</t>") >= 0);
    assert(find(saved,"<c r=\"A4\"><v>42</v></c><c r=\"B4\" t=\"inlineStr\"><is><t>April</t>") >= 0);
    var filter = ooxml::AutoFilter { .. };
    var table = ooxml::Table { .. };
    assert(ooxml::sheet_table(reopened,TABLE_SHEET,1,table,filter));
    assert(filter.columns.len == 1 && ooxml::filter_value(filter,0) == "April" && ooxml::filter_value(filter,1) == "May");
}
