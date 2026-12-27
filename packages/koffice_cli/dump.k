namespace office_cli;
import .office_input;
import .dump_batch;

fn dump_error(as_json: bool, code: const u8[:], message: const u8[:], key: const u8[:], value: const u8[:]) -> i64 {
    var details = str("{");
    office_dump::field(details,key,value);
    details.push('}');
    return emit_err(as_json,code,message,details[..]);
}

fn cmd_dump(file_path: const u8[:], out_path: const u8[:], as_json: bool, scope: const u8[:] = "/") -> i64 {
    var book = opc::Book { .. };
    var size = 0;
    var digest: u8[>..] = [];
    let package_issue = open_book(file_path,book,size,digest);
    if package_issue.len > 0 { return emit_err(as_json,package_issue,office_input_message(package_issue)); }
    if scope != "/" {
        return dump_error(as_json,"use.office.dump_scope_unsupported","Expected the full document scope /","scope",scope);
    }
    var plan = office_dump::Plan { .. };
    let issue = office_dump::collect(book,plan);
    if issue.len > 0 {
        if plan.count > office_dump::MAX_MUTATIONS {
            return emit_err(as_json,issue,"Replay exceeds the mutation limit",str("{\"mutations\":",plan.count,"}")[..]);
        }
        return dump_error(as_json,issue,"Document contains unsupported replay content","path",if plan.path.len > 0 { plan.path[..] } else { "/" });
    }
    let kind = opc::detect_kind(book);
    var candidate = opc::Book { .. };
    let made = if native_template::matches(book) { native_template::blank(kind,candidate) }
               else { office_dump::blank(kind,candidate) };
    if !made { return emit_err(as_json,"use.office.dump_failed","Cannot prepare replay template"); }
    let base = office_dump::fingerprint(candidate);
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let ops,error = json::parse(plan.mutations[..],nodes,decoded);
    if error.len > 0 { return emit_err(as_json,"use.office.dump_encode_failed","Cannot encode replay mutations"); }
    var replay = office_batch::Result { .. };
    let reason = office_batch::apply(candidate,ops,plan.mutations.len,replay,false,true);
    if reason.len > 0 {
        var details = str("{\"path\":\"/\"");
        office_dump::field(details,"causeCode",reason);
        details.push('}');
        return emit_err(as_json,office_dump::UNSUPPORTED,"Cannot reconstruct this document from a blank template",details[..]);
    }
    let source = office_dump::fingerprint(book);
    var part = office_dump::differing_part(book,candidate);
    if part.len > 0 && office_batch::restore_v1(candidate,ops,base[..],source[..]) {
        part = office_dump::differing_part(book,candidate);
    }
    if part.len > 0 {
        var details = str("{\"path\":\"/\"");
        office_dump::field(details,"part",part[..]);
        office_dump::field(details,"sourceSha256",source[..]);
        office_dump::field(details,"replaySha256",office_dump::fingerprint(candidate)[..]);
        details.push('}');
        return emit_err(as_json,office_dump::UNSUPPORTED,"Replay would change an OOXML part",details[..]);
    }
    var compact: u8[>..] = [];
    var pretty: u8[>..] = [];
    office_dump::artifact(kind,base[..],source[..],plan.mutations[..],compact);
    if !office_dump::pretty(compact[..],pretty) {
        return emit_err(as_json,"use.office.dump_output_too_large","Replay artifact exceeds 8 MiB");
    }
    var data = str("{\"operation\":\"dump\",\"bytes\":",pretty.len);
    if out_path.len > 0 && out_path != "-" {
        if stat_kind(out_path,false) != 0 {
            return dump_error(as_json,"use.office.dump_output_exists","Choose a new replay output path","output",out_path);
        }
        if !write_file_atomic(out_path,pretty[..]) {
            return dump_error(as_json,"use.office.dump_output_failed","Cannot save replay artifact","output",out_path);
        }
        office_dump::field(data,"outputFile",out_path);
        office_dump::field(data,"format",office_dump::FORMAT);
        office_dump::field(data,"documentKind",opc::kind_name(kind));
        office_dump::field(data,"scope","/");
        office_dump::field(data,"baseSha256",base[..]);
        office_dump::field(data,"resultSha256",source[..]);
        format(data,",\"artifactSchemaVersion\":1,\"mutations\":",plan.count,"}");
        emit_ok(as_json,str("Wrote replay artifact to ",out_path),data[..]);
        return 0;
    }
    if pretty.len > office_dump::INLINE_BYTES {
        return emit_err(as_json,"use.office.dump_inline_too_large","Use --output to save artifacts larger than 1 MiB",
                        str("{\"bytes\":",pretty.len,"}")[..]);
    }
    format(data,",\"artifact\":",compact[..]);
    // Keep the old inline paragraph preview for clients using data.batch.
    if as_json {
        var legacy: u8[>..] = [];
        if ooxml_rich::dump_batch_json(book,legacy) { format(data,",\"batch\":",legacy[..]); }
    }
    data.push('}');
    emit_ok(as_json,pretty[..pretty.len-1],data[..]);
    return 0;
}
