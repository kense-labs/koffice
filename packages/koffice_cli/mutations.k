namespace office_cli;
import koffice_session.file_output;
import .office_input;
fn cmd_export_pdf(file_path: const u8[:], out_path: const u8[:], as_json: bool) -> i64 {
    if out_path.len == 0 { return emit_err(as_json, "use.office.usage", "export-pdf requires -o <output.pdf>"); }
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    let package_issue = open_book(file_path, book, raw_len, dig);
    if package_issue.len > 0 { return emit_err(as_json,package_issue,office_input_message(package_issue)); }
    if file_output::same_file_path(file_path,out_path) {
        return emit_err(as_json,"use.office.same_file","PDF and source paths must differ");
    }
    var wdoc = writer::WriterDocument { .. };
    writer::doc_init(wdoc,file_path,"KOffice");
    if !writer::pdf_document(book,wdoc) {
        return emit_err(as_json,"use.office.export_failed","Cannot read document content for PDF export");
    }
    var fonts = raster::Canvas { .. };
    for c in wdoc.text_pool {
        if c > 126 {
            if !load_preview_fonts(fonts) {
                return emit_err(as_json,"use.office.export_failed","Install the bundled Noto font files under assets/fonts");
            }
            break;
        }
    }
    var report = writer::PdfReport { .. };
    var pdf_bytes: u8[>..] = [];
    if !writer::export_pdf(wdoc,fonts,report,pdf_bytes) || !write_file_atomic(out_path, pdf_bytes[..]) {
        return emit_err(as_json, "use.office.export_failed", str("Failed to export PDF: ", out_path));
    }
    let pdf_sha = sha256_hex(pdf_bytes[..]);
    var p_json: u8[>..] = [];
    json::format_string(p_json, out_path);
    let data = str("{\"operation\":\"export-pdf\",\"outputPath\":", p_json[..], ",\"bytes\":", pdf_bytes.len, ",\"pageCount\":",report.pages,",\"missingGlyphCount\":",report.missing_glyphs,",\"contentSha256\":\"", pdf_sha[..], "\"}");
    emit_ok(as_json, str("Exported searchable PDF '", out_path, "'."), data);
    return 0;
}

fn cmd_remove(file_path: const u8[:], target_path: const u8[:], out_path: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    let package_issue = open_book(file_path, book, raw_len, dig, out_path);
    if package_issue.len > 0 { return emit_err(as_json,package_issue,office_input_message(package_issue)); }
    var removed: u8[>..] = [];
    let issue = office_edit::remove(book,opc::detect_kind(book),target_path,removed);
    if issue.len > 0 { return emit_err(as_json,issue,"Cannot remove this node"); }
    return save_node_edit(book,"remove","remove",file_path,target_path,removed[..],"",out_path,as_json);
}

fn cmd_swap(file_path: const u8[:], p1: const u8[:], p2: const u8[:], out_path: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var original: u8[>..] = [];
    let package_issue = read_package(file_path,book,original, out_path);
    if package_issue.len > 0 { return emit_err(as_json,package_issue,office_input_message(package_issue)); }
    let kind = opc::detect_kind(book);
    var first: u8[>..] = [];
    var second: u8[>..] = [];
    let error = office_edit::swap(book,kind,p1,p2,first,second);
    if error.len > 0 { return emit_err(as_json,error,"Cannot swap these two nodes"); }
    var n1: u8[>..] = [];
    var n2: u8[>..] = [];
    if !ooxml::get_node_json(book,first[..],2,n1) || !ooxml::get_node_json(book,second[..],2,n2) {
        return emit_err(as_json,"use.office.swap_failed","Cannot read resulting nodes");
    }
    let dest = if out_path.len > 0 { out_path } else { file_path };
    var out_len: i64 = 0;
    var out_sha: u8[>..] = [];
    if !persist_edit(book,file_path,dest,original[..],p1 != p2,out_len,out_sha) {
        return emit_err(as_json,"use.office.package_save_failed","Failed to save document");
    }
    var data = str("{\"operation\":\"swap\",\"changed\":",p1 != p2);
    office_dump::field(data,"path",p1);
    office_dump::field(data,"with",p2);
    data.append(",\"result\":{");
    office_dump::field(data,"first",first[..]);
    office_dump::field(data,"second",second[..]);
    format(data,"},\"nodes\":[",n1[..],",",n2[..],"],\"kind\":\"",opc::kind_name(kind),"\"");
    office_dump::field(data,"outputPath",dest);
    format(data,",\"inPlace\":",edit_in_place(file_path,dest),",\"revision\":{\"archiveBytes\":",out_len,",\"sha256\":\"",out_sha[..],"\"}}");
    emit_ok(as_json, str("Swapped ", p1, " and ", p2), data);
    return 0;
}

fn cmd_merge(tmpl_path: const u8[:], dest_path: const u8[:], data_arg: const u8[:], force: bool, as_json: bool) -> i64 {
    if file_output::same_file_path(tmpl_path, dest_path) { return emit_err(as_json, "use.office.same_file", "Template and output path must differ"); }
    if !force && file_exists(dest_path) { return emit_err(as_json, "use.office.output_exists", "Output already exists; pass --force"); }
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    let package_issue = open_book(tmpl_path, book, raw_len, dig, dest_path);
    if package_issue.len > 0 { return emit_err(as_json,package_issue,office_input_message(package_issue)); }
    var payload: u8[>..] = [];
    if starts_with(data_arg, "@") {
        let read = read_input(data_arg[1..],office_dump::MAX_BYTES,payload);
        if read == INPUT_TOO_LARGE { return emit_err(as_json,office_text::DATA_LIMIT,"Template data exceeds 8 MiB"); }
        if read.len > 0 { return emit_err(as_json,read,"Failed to read data file"); }
    } else {
        payload.append(data_arg);
    }
    var replaced: i64 = 0;
    var result: u8[>..] = [];
    let issue = ooxml_edit::merge_template(book,payload[..],replaced,result);
    if issue.len > 0 { return emit_err(as_json,issue,"Template merge failed"); }
    var out_len: i64 = 0;
    var out_sha: u8[>..] = [];
    if !persist_book(book, dest_path, out_len, out_sha) { return emit_err(as_json, "use.office.package_save_failed", "Failed to write merged document"); }
    var tj: u8[>..] = []; json::format_string(tj, tmpl_path);
    var dj: u8[>..] = []; json::format_string(dj, dest_path);
    let data = str("{\"operation\":\"merge\",\"changed\":", replaced > 0, ",\"atomic\":true,\"templatePath\":", tj[..],
        ",\"outputPath\":", dj[..], ",\"force\":", force, ",\"kind\":\"", opc::kind_name(opc::detect_kind(book)),
        "\",\"dataSource\":\"", if starts_with(data_arg,"@") { "file" } else { "inline" },
        "\",\"result\":{\"replacements\":",replaced,",",result[1..],",\"revision\":{\"archiveBytes\":",out_len,",\"sha256\":\"",out_sha[..],"\"}}");
    emit_ok(as_json, str("Merged template with ", replaced, " replacement(s)."), data);
    return 0;
}

fn cmd_batch(file_path: const u8[:], input_json_path: const u8[:], out_path: const u8[:], as_json: bool) -> i64 {
    var book = opc::Book { .. };
    var raw_len: i64 = 0;
    var dig: u8[>..] = [];
    let package_issue = open_book(file_path, book, raw_len, dig, out_path);
    if package_issue.len > 0 { return emit_err(as_json,package_issue,office_input_message(package_issue)); }
    var batch_bytes: u8[>..] = [];
    let read = read_input(input_json_path,office_dump::MAX_BYTES,batch_bytes);
    if read == INPUT_TOO_LARGE { return emit_err(as_json,"use.office.batch_input_too_large","Batch exceeds 8 MiB"); }
    if read.len > 0 { return emit_err(as_json,read,"Failed to read batch JSON"); }
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let root,issue = json::parse(batch_bytes[..],nodes,decoded);
    if issue.len > 0 { return emit_err(as_json,office_dump::INVALID,"Invalid batch JSON"); }
    guard root else { return emit_err(as_json,office_dump::INVALID,"Expected a batch object"); }
    if json::member(root,"format") { return replay_artifact(book,file_path,out_path,root,as_json); }
    if json::member(root,"baseSha256") || json::member(root,"resultSha256") {
        return emit_err(as_json,office_dump::INVALID,"Replay fingerprints require a format");
    }
    if json::member(root,"schemaVersion") {
        if !office_dump::object(root,"","","schemaVersion","mutations") || !json::member(root,"mutations") {
            return emit_err(as_json,office_dump::INVALID,"Expected schemaVersion and mutations");
        }
        if office_dump::number(root,"schemaVersion") != 1 {
            return emit_err(as_json,"use.office.batch_schema_unsupported","Expected batch schema version 1");
        }
        var receipt = office_batch::Result { .. };
        let error = office_batch::apply(book,json::member(root,"mutations"),batch_bytes.len,receipt);
        if error.len > 0 { return emit_err(as_json,error,"Batch failed. No changes saved",receipt.details[..]); }
        return save_verified_batch(book,file_path,out_path,receipt.applied,receipt.json[..],false,as_json);
    }
    // Preserve the unversioned K input forms, including bare arrays and
    // camelCase discriminators. A versioned document never takes this path.
    var ops: json::Node? = root;
    var raw: const u8[:] = batch_bytes[..];
    match root.val {
        Obj => {
            if !office_dump::object(root,"","","","mutations") {
                return emit_err(as_json,office_dump::INVALID,"Unexpected batch fields");
            }
            ops .= json::member(root,"mutations");
            raw = raw_member(batch_bytes[..],"mutations");
        },
        Arr => {},
        _ => { return emit_err(as_json,office_dump::INVALID,"Expected an array of mutations"); },
    }
    var receipt = office_batch::Result { .. };
    let error = apply_compatible_batch(book,ops,raw,receipt,false);
    if error.len > 0 { return emit_err(as_json,"use.office.batch_failed","Batch failed. No changes saved",receipt.details[..]); }
    return save_verified_batch(book,file_path,out_path,receipt.applied,receipt.json[..],false,as_json);
}
