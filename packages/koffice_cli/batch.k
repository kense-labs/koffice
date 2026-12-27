// CLI and MCP share this application transaction. Format editors only see
// their in-memory package. The caller alone controls persistence.
namespace office_batch;
import std;
import json;
import koffice_policy;
import koffice_opc;
import koffice_docx;
import koffice_xlsx;
import koffice_pptx;
import .mutation_schema;
import .document_edits;
import .edit_receipts;
import .batch_document;
import .batch_content;
import .batch_format;
import .batch_sheet;
import .batch_rules;

root struct Result {
    applied: i64 = 0,
    legacy: bool = false,
    json: u8[>..] = [],
    details: u8[>..] = [],
}

root struct Receipts {
    paths: u8[>..] = [],
    swaps: u8[>..] = [],
    parts: u8[>..] = [],
    images: u8[>..] = [],
    replacements: u8[>..] = [],
    imports: u8[>..] = [],
    calculations: u8[>..] = [],
}

fn apply(book: opc::Book&, ops: json::Node?, input_bytes: i64, result: Result&, mcp: bool = false,
         replay: bool = false, portable_xml: bool = true) -> const u8[:] {
    result.applied = 0;
    result.json.clear();
    result.details.clear();
    guard ops else { return office_dump::INVALID; }
    let count = office_dump::array_size(ops);
    if count < 0 { return office_dump::INVALID; }
    if input_bytes > office_dump::MAX_BYTES { return "use.office.batch_input_too_large"; }
    if replay {
        if count > office_dump::MAX_MUTATIONS { return "use.office.replay_mutation_limit"; }
    } else if !policy::batch_request_ok(input_bytes,count) {
        return if count > 4096 { "use.office.batch_mutation_limit" } else { office_dump::INVALID };
    }
    // Validate the entire request before touching the first target. Build
    // the descriptor once so discovery and execution use the same schema.
    var spec: u8[>..] = [];
    mutation_schema::describe(mcp,spec);
    var schemas: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let schema,parse_error = json::parse(spec[..],schemas,decoded);
    if parse_error.len > 0 { return "use.office.batch_schema_invalid"; }
    guard schema else { return "use.office.batch_schema_invalid"; }
    var index = 0;
    json::each(ops) { item =>
        if !mutation_schema::valid(item,mcp,schema) {
            return failure(result,index,office_dump::string(item,"operation"),office_dump::INVALID);
        }
        index++;
    }
    var staged = opc::Book { .. };
    opc::clone_book(book,staged);
    let kind = opc::detect_kind(staged);
    var receipts = Receipts { .. };
    var path: u8[>..] = [];
    var applied = 0;
    json::each(ops) { op =>
        path.clear();
        let cmd = office_dump::string(op,"operation");
        let issue = step(staged,kind,op,cmd,mcp,path,receipts,portable_xml);
        if issue.len > 0 { return failure(result,applied,cmd,issue); }
        if path.len == 0 { return failure(result,applied,cmd,"use.office.batch_failed"); }
        opc::compact(staged);
        separate(receipts.paths);
        json::format_string(receipts.paths,path[..]);
        applied++;
        if receipts.paths.len + receipts.swaps.len + receipts.parts.len + receipts.images.len +
           receipts.replacements.len + receipts.imports.len + receipts.calculations.len > office_dump::MAX_BYTES {
            return failure(result,applied-1,cmd,"use.office.batch_result_too_large");
        }
    }
    if !(replay && count == 0) && !policy::atomic_batch_commit(count,applied) { return "use.office.batch_failed"; }
    format(result.json,"{\"applied\":",applied,",\"paths\":[",receipts.paths[..],"]");
    optional_array(result.json,"swaps",receipts.swaps[..]);
    optional_array(result.json,"createdParts",receipts.parts[..]);
    optional_array(result.json,"createdImages",receipts.images[..]);
    optional_array(result.json,"textReplacements",receipts.replacements[..]);
    optional_array(result.json,"spreadsheetImports",receipts.imports[..]);
    optional_array(result.json,"spreadsheetCalculations",receipts.calculations[..]);
    result.json.push('}');
    result.applied = applied;
    opc::clone_book(staged,book);
    return "";
}

fn failure(result: Result&, index: i64, cmd: const u8[:], code: const u8[:]) -> const u8[:] {
    format(result.details,"{\"index\":",index);
    if cmd.len > 0 && cmd.len <= 64 { office_dump::field(result.details,"operation",cmd); }
    office_dump::field(result.details,"causeCode",code);
    result.details.push('}');
    return code;
}

fn separate(items: u8[>..]&) {
    if items.len > 0 { items.push(','); }
}

fn optional_array(out: u8[>..]&, key: const u8[:], items: const u8[:]) {
    if items.len > 0 { format(out,",\"",key,"\":[",items,"]"); }
}

fn step(book: opc::Book&, kind: i64, op: json::Node&, cmd: const u8[:], mcp: bool,
        path: u8[>..]&, receipts: Receipts&, portable_xml: bool) -> const u8[:] {
    let parent = office_dump::string(op,"parent");
    if cmd == "add-part" {
        var created = ooxml::CreatedPart { .. };
        let issue = ooxml::add_part(book,parent,office_dump::string(op,"type"),"",created);
        if issue.len > 0 { return issue; }
        path.append(created.path[..]);
        separate(receipts.parts);
        ooxml::created_part_json(created,receipts.parts);
        return "";
    }
    let target = office_dump::string(op,"path");
    if cmd == "replace-xml-part" {
        return ooxml_edit::replace_xml_part(book,office_dump::string(op,"part"),office_dump::string(op,"xml"),path);
    }
    if cmd == "replace-placeholder" {
        let field = if json::member(op,"replace") { "replace" } else if json::member(op,"with") { "with" } else { "value" };
        let status = ooxml_edit::replace_placeholder(book,office_dump::string(op,"key"),office_dump::string(op,field),
                                                  office_dump::number(op,"expectedMatches"),path);
        if status.len == 0 && path.len == 0 { path.append(if target.len > 0 { target } else { "/" }); }
        return status;
    }
    if cmd == "set-text-format" || cmd == "set-cell-format" {
        path.append(target);
        return set_format(book,kind,target,json::member(op,"format"),cmd == "set-cell-format");
    }
    if cmd == "replace-text" { return replace(book,target,json::member(op,"replacement"),path,receipts); }
    if cmd == "set-hyperlink" { return set_hyperlink(book,kind,target,json::member(op,"hyperlink"),path); }
    if cmd == "add-comment" { return comment(book,true,parent,json::member(op,"comment"),path); }
    if cmd == "set-comment" { return comment(book,false,target,json::member(op,"update"),path); }
    if cmd == "add-image" { return picture(book,parent,json::member(op,"image"),mcp,path,receipts); }
    if cmd == "copy" || cmd == "move" {
        let pos = json::member(op,"position");
        let tag = office_dump::string(pos,"kind");
        let name = office_dump::string(op,"name");
        if kind != opc::KIND_SPREADSHEET && json::member(op,"name") { return "use.office.mutation_option_unsupported"; }
        let position = ooxml_rich::BlockPosition { index:office_dump::number(pos,"index"), anchor:office_dump::string(pos,"path"), after:tag == "after" };
        if (tag == "before" || tag == "after") && position.anchor.len == 0 { return "use.office.path_invalid"; }
        var changed = true;
        return office_edit::arrange(book,kind,target,office_dump::string(op,"to"),name,position,cmd == "copy",path,changed);
    }
    if cmd == "remove" { return remove(book,kind,target,op,path); }
    if cmd == "swap" {
        let other = office_dump::string(op,"with");
        var second: u8[>..] = [];
        let issue = office_edit::swap(book,kind,target,other,path,second);
        if issue.len > 0 { return issue; }
        separate(receipts.swaps);
        receipts.swaps.push('{');
        office_dump::field(receipts.swaps,"first",path[..]);
        office_dump::field(receipts.swaps,"second",second[..]);
        receipts.swaps.push('}');
        return "";
    }
    if kind == opc::KIND_SPREADSHEET { return worksheet(book,op,cmd,path,receipts,portable_xml); }
    return document(book,kind,op,cmd,target,parent,path,portable_xml);
}
