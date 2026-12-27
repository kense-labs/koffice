// The batch schema supplies complete replacements. The CLI's individual
// edit commands instead patch existing worksheet rules.
namespace office_batch;
import std;
import json;
import koffice_docx;
import koffice_opc;
import koffice_formula;
import koffice_xlsx;

fn worksheet(book: opc::Book&, op: json::Node&, cmd: const u8[:], path: u8[>..]&, receipts: Receipts&,
             portable_xml: bool) -> const u8[:] {
    let target = office_dump::string(op,"path");
    let sheet = office_dump::string(op,"sheet");
    if cmd == "set-cell-value" || cmd == "set-text" || cmd == "merge-cells" || cmd == "unmerge-cells" {
        path.append(target);
        return apply_cell(book,op,cmd,target);
    }
    if cmd == "recalculate-spreadsheet-formulas" {
        path.append("/");
        var report: u8[>..] = [];
        let issue = xlsx_ops::calculate_report(book,report);
        if issue.len > 0 { return issue; }
        separate(receipts.calculations);
        receipts.calculations.append(report[..]);
        return "";
    }
    if cmd == "add-worksheet" || cmd == "copy-worksheet" || cmd == "move-worksheet" || cmd == "rename-worksheet" {
        let name = office_dump::string(op,"name");
        let position = office_dump::number(op,"position");
        if cmd == "add-worksheet" {
            format(path,"/",name);
            return xlsx_ops::add_sheet(book,name);
        }
        if target.len <= 1 || target[0] != '/' || find(target[1..],"/") >= 0 { return "use.office.mutation_path_unsupported"; }
        if position == 0 { return "use.office.spreadsheet_sheet_position_invalid"; }
        if cmd == "copy-worksheet" {
            format(path,"/",name);
            return xlsx_ops::copy_sheet_error(book,target,name,max(0,position));
        }
        if cmd == "move-worksheet" { return office_edit::move_sheet(book,target,position,path); }
        format(path,"/",name);
        return xlsx_ops::rename_sheet_error(book,target,name);
    }
    if cmd == "insert-rows" || cmd == "delete-rows" || cmd == "insert-columns" || cmd == "delete-columns" {
        let count = office_dump::number(op,"count");
        if ends_with(cmd,"rows") {
            return xlsx_ops::shift_structure(book,sheet,true,office_dump::number(op,"start"),count,cmd == "insert-rows",path);
        }
        return office_edit::shift(book,cmd,sheet,office_dump::string(op,"start"),count,path);
    }
    if cmd == "set-spreadsheet-frozen-pane" {
        let pane = json::member(op,"pane");
        return xlsx_ops::freeze(book,sheet,office_dump::number(pane,"frozenRows"),office_dump::number(pane,"frozenColumns"),
                                office_dump::string(pane,"topLeftCell"),false,path);
    }
    if cmd == "import-spreadsheet-delimited" {
        let data = json::member(op,"import");
        let content = office_dump::string(data,"content");
        let header = office_dump::flag(data,"header");
        let tsv = office_dump::string(data,"format") == "tsv";
        let start,stated = json::as_string(json::member(data,"startCell"));
        let r,c,ok = formula::parse_a1(if stated { start } else { "A1" });
        if !ok { return "use.office.spreadsheet_import_start_invalid"; }
        if sheet.len <= 1 || sheet[0] != '/' || find(sheet[1..],"/") >= 0 { return "use.office.mutation_path_unsupported"; }
        var table = xlsx_ops::ImportTable { .. };
        var area: u8[>..] = [];
        let error = xlsx_ops::import_table(book,sheet,content,tsv,r,c,header,table,area);
        if error.len > 0 { return error; }
        format(path,sheet,if table.ends.len > 0 { "/" } else { "" },area[..]);
        separate(receipts.imports);
        office_receipt::import_receipt(sheet,r,c,tsv,header,table.ends.len,table.width,area[..],receipts.imports);
        return "";
    }
    if cmd == "sort-spreadsheet-range" { return sort_cells(book,target,json::member(op,"sort"),path); }
    if cmd == "add-named-range" || cmd == "set-named-range" {
        return named_rule(book,if cmd == "add-named-range" { "/" } else { target },json::member(op,"namedRange"),
                          if cmd == "add-named-range" { xlsx_ops::NAME_ADD } else { xlsx_ops::NAME_SET },path);
    }
    let add = starts_with(cmd,"add-");
    let parent = if add { sheet } else { target };
    if cmd == "add-spreadsheet-auto-filter" || cmd == "set-spreadsheet-auto-filter" {
        return filter_rule(book,parent,json::member(op,"filter"),add,false,path);
    }
    if cmd == "add-spreadsheet-table" || cmd == "set-spreadsheet-table" {
        return table_rule(book,parent,json::member(op,"table"),add,false,path);
    }
    if cmd == "add-conditional-format" || cmd == "set-conditional-format" {
        return conditional_rule(book,parent,json::member(op,"conditionalFormat"),add,false,path,portable_xml);
    }
    if cmd == "add-data-validation" || cmd == "set-data-validation" {
        return validation_rule(book,parent,json::member(op,"validation"),add,false,path);
    }
    return "use.office.mutation_type_unsupported";
}

fn apply_cell(book: opc::Book&, op: json::Node&, cmd: const u8[:], path: const u8[:]) -> const u8[:] {
    var result = xlsx_ops::CellEditResult { .. };
    var attrs = xlsx_ops::CellFormat { .. };
    var node: u8[>..] = [];
    if cmd == "merge-cells" || cmd == "unmerge-cells" {
        let action = if cmd == "merge-cells" { 1 } else { 0 };
        return xlsx_ops::set_cells(book,path,attrs,xlsx_ops::KEEP_VALUE,"",action,result,node);
    }
    if cmd == "set-text" {
        return xlsx_ops::set_cells(book,path,attrs,xlsx_ops::TEXT_VALUE,office_dump::string(op,"text"),-1,result,node);
    }
    let value = json::member(op,"value");
    let kind = office_dump::string(value,"type");
    if kind == "boolean" {
        let flag = office_dump::flag(value,"value");
        return xlsx_ops::set_cells(book,path,attrs,xlsx_ops::BOOL_VALUE,str(flag)[..],-1,result,node);
    }
    let text = office_dump::string(value,if kind == "formula" { "expression" } else { "value" });
    let tag = if kind == "formula" { xlsx_ops::FORMULA_VALUE } else if kind == "number" { xlsx_ops::NUMBER_VALUE } else { xlsx_ops::TEXT_VALUE };
    return xlsx_ops::set_cells(book,path,attrs,tag,text,-1,result,node);
}

fn sort_cells(book: opc::Book&, target: const u8[:], spec: json::Node?, path: u8[>..]&) -> const u8[:] {
    let keys = json::member(spec,"keys");
    guard keys else { return office_dump::INVALID; }
    if office_dump::array_size(keys) < 1 || office_dump::array_size(keys) > 64 { return xlsx_ops::SORT_INVALID; }
    var plan = xlsx_ops::SortPlan { header:office_dump::flag(spec,"header"), sensitive:office_dump::flag(spec,"caseSensitive"), .. };
    json::each(keys) { item =>
        let column = office_dump::string(item,"column");
        let col = office_edit::column_number(column);
        if col == 0 { return "use.office.spreadsheet_sort_column_invalid"; }
        let asc = office_dump::string(item,"direction") != "descending";
        plan.keys.push(xlsx_ops::SortKey { col:col-1, asc:asc });
    }
    if !starts_with(target,"/") || target.len < 2 { return "use.office.mutation_path_unsupported"; }
    let slash = find(target[1..],"/")+1;
    let sheet = if slash > 0 { target[..slash] } else { target };
    if slash > 0 && !xlsx_ops::parse_sort_range(target[slash+1..],plan) { return xlsx_ops::SORT_INVALID; }
    format(path,sheet,"/sort");
    return xlsx_ops::sort_range(book,sheet,plan);
}
