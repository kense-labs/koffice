namespace office_cli;
import .replay_compat;

fn replay_hash(value: const u8[:]) -> bool {
    if value.len != 64 { return false; }
    for ch in value {
        if !ascii::is_digit(ch) && (ch < 'a' || ch > 'f') { return false; }
    }
    return true;
}

fn replay_mismatch(as_json: bool, code: const u8[:], expected: const u8[:], observed: const u8[:]) -> i64 {
    let details = str("{\"expectedSha256\":\"",expected,"\",\"observedSha256\":\"",observed,"\"}");
    return emit_err(as_json,code,"The replay fingerprint does not match. No changes saved",details[..]);
}

fn replay_artifact(book: opc::Book&, file_path: const u8[:], out_path: const u8[:], root: json::Node&, as_json: bool) -> i64 {
    let kind = opc::kind_name(opc::detect_kind(book));
    let base = office_dump::string(root,"baseSha256");
    let result = office_dump::string(root,"resultSha256");
    let ops = json::member(root,"mutations");
    let count = office_dump::array_size(ops);
    if !office_dump::object(root,"format documentKind scope base baseSha256 resultSha256","","schemaVersion","mutations") ||
       office_dump::string(root,"base") != "blank" || count < 0 {
        return emit_err(as_json,office_dump::INVALID,"Invalid replay artifact");
    }
    if office_dump::string(root,"format") != office_dump::FORMAT {
        return emit_err(as_json,"use.office.replay_format_unsupported","Unsupported replay format");
    }
    if office_dump::number(root,"schemaVersion") != 1 {
        return emit_err(as_json,"use.office.replay_schema_unsupported","Expected replay schema version 1");
    }
    if office_dump::string(root,"scope") != "/" {
        return dump_error(as_json,"use.office.replay_scope_unsupported","Expected scope /","scope",office_dump::string(root,"scope"));
    }
    if !replay_hash(base) || !replay_hash(result) {
        return emit_err(as_json,"use.office.replay_fingerprint_invalid","Expected lowercase SHA-256 fingerprints");
    }
    if count > office_dump::MAX_MUTATIONS { return emit_err(as_json,"use.office.replay_mutation_limit","Too many replay operations"); }
    if office_dump::string(root,"documentKind") != kind {
        return emit_err(as_json,"use.office.replay_kind_mismatch","Wrong replay document kind");
    }
    let observed = office_dump::fingerprint(book);
    if base != observed[..] { return replay_mismatch(as_json,"use.office.replay_base_mismatch",base,observed[..]); }
    var receipt = office_batch::Result { .. };
    let issue = office_batch::apply(book,ops,0,receipt,false,true);
    if issue.len > 0 { return emit_err(as_json,issue,"Replay failed. No changes saved",receipt.details[..]); }
    let actual = office_dump::fingerprint(book);
    if result != actual[..] && !office_batch::restore_v1(book,ops,base,result) {
        return replay_mismatch(as_json,"use.office.replay_result_mismatch",result,actual[..]);
    }
    return save_verified_batch(book,file_path,out_path,count,receipt.json[..],true,as_json);
}

fn save_verified_batch(book: const opc::Book&, file_path: const u8[:], out_path: const u8[:], count: i64,
                       result: const u8[:], replay: bool, as_json: bool) -> i64 {
    let kind = opc::kind_name(opc::detect_kind(book));
    let dest = if out_path.len > 0 { out_path } else { file_path };
    var size = 0;
    var digest: u8[>..] = [];
    if !persist_book(book,dest,size,digest) { return emit_err(as_json,"use.office.package_save_failed","Cannot save replay result"); }
    var data = str("{\"operation\":\"batch\",\"changed\":",count > 0,",\"atomic\":true,\"replay\":",replay,",\"inputMutations\":",count,
                   ",\"applied\":",count,",\"result\":",result,",\"kind\":\"",kind,"\"");
    office_dump::field(data,"outputPath",dest);
    format(data,",\"inPlace\":",edit_in_place(file_path,dest),",\"revision\":{\"archiveBytes\":",size,",\"sha256\":\"",digest[..],"\"}}");
    emit_ok(as_json,str("Applied ",count," batch operations"),data[..]);
    return 0;
}
