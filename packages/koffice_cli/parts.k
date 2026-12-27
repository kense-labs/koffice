namespace office_cli;
import .office_input;

fn cmd_add_part(file: const u8[:], parent: const u8[:], part_type: const u8[:], text: const u8[:],
                output: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var size = 0;
    var digest: u8[>..] = [];
    var raw: u8[>..] = [];
    let read_error = office_read(file,raw);
    if read_error.len > 0 { return emit_err(as_json,read_error,office_input_message(read_error)); }
    let invalid = office_open(file,raw[..],book);
    if invalid.len > 0 { return emit_err(as_json,invalid,office_input_message(invalid)); }
    let dest = if output.len > 0 { output } else { file };
    let kind = opc::detect_kind(book);
    var created = ooxml::CreatedPart { .. };
    let issue = ooxml::add_part(book,parent,part_type,text,created);
    if issue.len > 0 {
        var details: u8[>..] = [];
        details.push('{');
        if issue == ooxml::PART_MISSING {
            details.append("\"path\":");
            json::format_string(details,parent);
        }
        details.push('}');
        let message = if issue == ooxml::PART_TYPE { "Only Word supports header and footer parts" }
            else if issue == ooxml::PART_PARENT { "Expected the Word root, a worksheet or a slide" }
            else if issue == ooxml::PART_MISSING { "The requested parent does not exist" }
            else if issue == "use.cli.invalid_usage" { "Use --type chart, header or footer. Only Word headers and footers accept text" }
            else { "Cannot create the requested Office part" };
        return emit_err(as_json,issue,message,details[..]);
    }
    if output.len > 0 && kind != office_kind(dest) {
        let code = "use.office.package_kind_mismatch";
        return emit_err(as_json,code,office_input_message(code));
    }
    var base: u8[>..] = [];
    var saved: u8[>..] = [];
    if !cwd(base) { return emit_err(as_json,"use.office.package_save_failed","Cannot resolve the destination"); }
    path::join(base[..],dest,saved);
    if !persist_book(book,dest,size,digest) { return emit_err(as_json,"use.office.package_save_failed","Failed to save document"); }
    var data = str("{\"operation\":\"add-part\",\"changed\":true,\"createdPart\":");
    ooxml::created_part_json(created,data);
    format(data,",\"kind\":\"",opc::kind_name(kind),"\",\"outputPath\":");
    json::format_string(data,saved[..]);
    format(data,",\"inPlace\":",edit_in_place(file,dest),",\"revision\":{\"archiveBytes\":",size,",\"sha256\":\"",digest[..],"\"}}");
    emit_ok(as_json,str("Created ",created.path[..]," as /",created.part[..]," with relationship ",created.rid[..]),data[..]);
    return 0;
}
