namespace office_cli;
import koffice_session.file_output;
import .office_input;
import .collab_wire;
fn collab_document_matches(args: json::Node?, rep: const collab::ReplicaStore&) -> bool {
    let artifact, _ = json::as_string(json::member(args,"artifactId"));
    let kind, _ = json::as_string(json::member(args,"kind"));
    return (json::member(args,"artifactId") == null || artifact == rep.artifact_id[..]) &&
           (json::member(args,"kind") == null || kind == rep.kind[..]);
}

// The envelope has already been parsed. Locate the requested JSON value by
// object depth, even when unrelated strings contain the argument name.
fn raw_member(raw: const u8[:], name: const u8[:]) -> const u8[:] {
    var r = json::reader(raw);
    var first = -1;
    var last = -1;
    var duplicate = false;
    json::each_member(r) { key =>
        let _ = json::peek(r);
        let start = r.pos;
        json::skip(r);
        if key == name {
            if first >= 0 { duplicate = true; }
            first = start;
            last = r.pos;
        }
    }
    if duplicate || first < 0 || !json::finish(r) { return ""; }
    return raw[first..last];
}

fn raw_argument(line: const u8[:], key: const u8[:]) -> const u8[:] {
    let params = raw_member(line, "params");
    let args = raw_member(params, "arguments");
    return raw_member(args, key);
}

fn mcp_merge(id: const u8[:], session: const SessionSlot&, source: const u8[:], args: json::Node?, data: const u8[:]) {
    let dest, _ = json::as_string(json::member(args, "output"));
    let overwrite, _ = json::as_bool(json::member(args, "overwrite"));
    if dest.len == 0 || data.len == 0 {
        mcp_reply_tool(id, true, "{\"code\":\"use.office.template_data_invalid\"}");
        return;
    }
    if file_output::same_file_path(session.path[..], dest) {
        mcp_reply_tool(id, true, "{\"code\":\"use.office.template_output_same_file\"}");
        return;
    }
    if office_kind(dest) != session.kind { mcp_error(id,"use.office.package_kind_mismatch"); return; }
    let existing = stat_kind(dest,false);
    if existing != 0 && (!overwrite || existing != 1) {
        mcp_reply_tool(id, true, "{\"code\":\"use.office.package_exists\"}");
        return;
    }
    var book = opc::Book { .. };
    var result: u8[>..] = [];
    var count: i64 = 0;
    if !opc::open(source, book) || !ooxml_edit::merge_template_result(book, data, count, result) {
        mcp_reply_tool(id, true, "{\"code\":\"use.office.template_data_invalid\"}");
        return;
    }
    var size: i64 = 0;
    var sha: u8[>..] = [];
    if !persist_book(book, dest, size, sha) {
        mcp_reply_tool(id, true, "{\"code\":\"use.office.save_failed\"}");
        return;
    }
    var reply: u8[>..] = [];
    reply.append("{\"session\":");
    json::format_string(reply, session.id[..]);
    reply.append(",\"templatePath\":");
    json::format_string(reply, session.path[..]);
    reply.append(",\"outputPath\":");
    json::format_string(reply, dest);
    format(reply, ",\"overwrite\":", overwrite, ",\"kind\":\"", opc::kind_name(session.kind),
        "\",\"revision\":{\"archiveBytes\":", size, ",\"sha256\":\"", sha[..], "\"},\"result\":", result[..], "}");
    mcp_reply_tool(id, false, reply[..]);
}

fn serve_mcp() -> i64 {
    var tools: McpTool[>..] = [];
    declare_mcp_tools(tools);
    var slots: SessionSlot[64] = [SessionSlot { .. }; 64];
    var blob_pool: u8[>..] = [];
    var line: u8[>..] = [];
    loop {
        line.clear();
        if !read_line(line) { break; }
        let trimmed = trim(line);
        if trimmed.len == 0 { continue; }
        var nodes: json::Node[>..] = [];
        var buf: u8[>..] = [];
        let req, err = json::parse(trimmed, nodes, buf);
        if err.len > 0 {
            print("{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32700,\"message\":\"Parse error\"}}");
            continue;
        }
        let method, _ = json::as_string(json::member(req, "method"));
        let id_node = json::member(req, "id");
        guard id_node else { continue; }
        var id_str: u8[>..] = [];
        match id_node.val {
            Int v => { format(id_str, v.v); },
            Str v => { json::format_string(id_str, v.s); },
            _ => {
                print("{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32600,\"message\":\"Invalid request ID\"}}");
                continue;
            },
        }

        if method == "initialize" {
            print("{\"jsonrpc\":\"2.0\",\"id\":", id_str[..],
                ",\"result\":{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"koffice-native\",\"title\":\"KOffice\",\"version\":\"",
                VERSION, "\"}}}");
        } else if method == "tools/list" {
            var inventory: u8[>..] = [];
            mcp_tools_list_json(tools[..],inventory);
            print("{\"jsonrpc\":\"2.0\",\"id\":", id_str[..], ",\"result\":{\"tools\":", inventory[..], "}}");
        } else if method == "tools/call" {
            if office_dump::string(req,"jsonrpc") != "2.0" || raw_member(trimmed,"id").len == 0 ||
               raw_member(trimmed,"jsonrpc").len == 0 || raw_member(trimmed,"method").len == 0 {
                print("{\"jsonrpc\":\"2.0\",\"id\":",id_str[..],",\"error\":{\"code\":-32600,\"message\":\"Invalid request\"}}");
                continue;
            }
            let params = json::member(req, "params");
            let tname, _ = json::as_string(json::member(params, "name"));
            let args_n = json::member(params, "arguments");
            var selected = -1;
            for tool,i in tools { if tool.name == tname { selected = i; break; } }
            if selected < 0 {
                print("{\"jsonrpc\":\"2.0\",\"id\":",id_str[..],",\"error\":{\"code\":-32601,\"message\":\"Unknown tool\"}}");
                continue;
            }
            let envelope = raw_member(trimmed,"params");
            if raw_member(envelope,"name").len == 0 || (args_n != null && raw_member(envelope,"arguments").len == 0) {
                mcp_parameters(id_str[..],tname);
                continue;
            }
            if !mcp_omit_nulls(tools[selected],args_n) {
                mcp_parameters(id_str[..],tname);
                continue;
            }
            if starts_with(tname,"office_collaboration_") && json::member(args_n,"mode") != null {
                let mode, valid = json::as_string(json::member(args_n,"mode"));
                if !valid || collab::parse_mode(mode) < 0 {
                    mcp_reply_tool(id_str[..], true, "{\"code\":\"office.collaboration.invalid_mode\"}");
                    continue;
                }
            }
            // Preserve existing domain codes on these collaboration inputs.
            if tname == "office_collaboration_find" && json::member(args_n,"limit") && office_dump::number(args_n,"limit") < 1 {
                mcp_error(id_str[..],"office.collaboration.find_limit_invalid");
                continue;
            }
            if tname == "office_collaboration_diff" && json::member(args_n,"stateVectorBase64") {
                let _,ok = json::as_string(json::member(args_n,"stateVectorBase64"));
                if !ok { mcp_error(id_str[..],"office.collaboration.usage"); continue; }
            }
            if !mcp_valid_args(tools[selected],args_n) {
                mcp_parameters(id_str[..],tname);
                continue;
            }
            if json::member(args_n,"session") && !mcp_session_id(office_dump::string(args_n,"session")) {
                session_failure(id_str[..],"use.session.invalid_id","Use 1 to 128 ASCII letters, digits, hyphens or underscores for session IDs");
                continue;
            }
            if tname == "office_validate" {
                mcp_validate(id_str[..],office_dump::string(args_n,"file"));
            } else if tname == "office_create" || tname == "office_open" {
                let sid, _ = json::as_string(json::member(args_n, "session"));
                let file = file_output::resolved_output_path(office_dump::string(args_n,"file"));
                let fp = file[..];
                let ro, has_ro = json::as_bool(json::member(args_n, "readOnly"));
                let read_only = if tname == "office_open" && has_ro { ro } else { false };
                let existing = find_session(slots[..], sid);
                if existing >= 0 {
                    if tname == "office_open" && file_output::same_file_path(slots[existing].path[..],fp) && policy::session_open_allowed(false, true, slots[existing].read_only == read_only) {
                        mcp_reply_tool(id_str[..], false, session_json(slots[existing])[..]);
                    } else {
                        var details: u8[>..] = [];
                        if tname == "office_open" { get_detail(details,"path",slots[existing].path[..]); }
                        else { details.append("{}"); }
                        session_failure(id_str[..],"use.office.session_exists","That session ID is already open",details[..]);
                    }
                    continue;
                }
                var free_idx = -1;
                for i in slots.len { if !slots[i].active { free_idx = i; break; } }
                if free_idx < 0 {
                    session_failure(id_str[..],"use.office.session_limit","At most 64 document sessions may be open","{}","","Save and close a session before opening another.");
                    continue;
                }
                if fp.len > 1024 { mcp_parameters(id_str[..],tname); continue; }
                var bytes: u8[>..] = [];
                var kind = opc::KIND_UNKNOWN;
                var bk = opc::Book { .. };
                if tname == "office_create" {
                    kind = office_kind(fp);
                    if kind == opc::KIND_UNKNOWN {
                        session_failure(id_str[..],"use.office.package_extension_unsupported","Choose a .docx, .xlsx or .pptx destination");
                        continue;
                    }
                    if stat_kind(fp,false) != 0 {
                        session_failure(id_str[..],"use.office.package_exists","Destination already exists");
                        continue;
                    }
                    var ok = false;
                    if kind == opc::KIND_WORD { ok = markup::create_blank_docx(bytes); }
                    else if kind == opc::KIND_SPREADSHEET { ok = markup::create_blank_xlsx(bytes); }
                    else if kind == opc::KIND_PRESENTATION { ok = markup::create_blank_pptx(bytes); }
                    if !ok || !opc::open(bytes[..],bk) || !write_file_atomic(fp, bytes[..]) {
                        session_failure(id_str[..],"use.office.package_save_failed","Cannot create the Office document");
                        continue;
                    }
                } else {
                    let issue = read_package(fp,bk,bytes);
                    if issue.len > 0 {
                        session_failure(id_str[..],issue,office_input_message(issue));
                        continue;
                    }
                    kind = opc::detect_kind(bk);
                }
                slots[free_idx].archive_bytes = bytes.len;
                slots[free_idx].archive_sha.clear();
                slots[free_idx].archive_sha.append(sha256_hex(bytes[..])[..]);
                slots[free_idx].content_sha.clear();
                slots[free_idx].content_sha.append(office_dump::fingerprint(bk)[..]);
                slots[free_idx].active = true;
                slots[free_idx].id.clear(); slots[free_idx].id.append(sid);
                slots[free_idx].path.clear(); slots[free_idx].path.append(fp);
                slots[free_idx].read_only = read_only;
                slots[free_idx].dirty = false;
                slots[free_idx].legacy_text = false;
                slots[free_idx].kind = kind;
                slots[free_idx].bytes_off = blob_pool.len;
                slots[free_idx].bytes_len = bytes.len;
                blob_pool.append(bytes[..]);
                mcp_reply_tool(id_str[..], false, session_json(slots[free_idx])[..]);
            } else if tname == "office_list" {
                var arr: u8[>..] = [];
                var cnt = 0;
                for i in slots.len {
                    if slots[i].active {
                        if cnt > 0 { arr.push(','); }
                        arr.append(session_json(slots[i])[..]);
                        cnt++;
                    }
                }
                mcp_reply_tool(id_str[..], false, str("{\"count\":", cnt, ",\"sessions\":[", arr[..], "]}"));
            } else if tname == "office_get" || tname == "office_query" || tname == "office_find" || tname == "office_view" || tname == "office_raw_xml" {
                if tname == "office_view" {
                    let message = mcp_view_options(args_n);
                    if message.len > 0 { session_failure(id_str[..],"use.office.view_options_invalid",message); continue; }
                }
                let sid, _ = json::as_string(json::member(args_n, "session"));
                let idx = document_session(id_str[..],slots[..],sid);
                if idx < 0 { continue; }
                var bk = opc::Book { .. };
                let sbytes = blob_pool[slots[idx].bytes_off..slots[idx].bytes_off + slots[idx].bytes_len];
                if !opc::open(sbytes, bk) { mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.package_invalid\"}"); continue; }
                var sj: u8[>..] = []; json::format_string(sj, sid);
                if tname == "office_get" {
                    let p, has_p = json::as_string(json::member(args_n, "path"));
                    let d = json_opt_i64(json::member(args_n, "depth"), 1);
                    if d > 64 { mcp_error(id_str[..],"use.office.depth_invalid"); continue; }
                    var nj: u8[>..] = [];
                    var details: u8[>..] = [];
                    let issue = read_node(bk,if has_p { p } else { "/" },d,nj,details);
                    if issue.len == 0 {
                        mcp_reply_tool(id_str[..], false, str("{\"session\":", sj[..], ",\"node\":", nj[..], "}"));
                    } else {
                        mcp_reply_tool(id_str[..],true,str("{\"code\":\"",issue,"\",\"details\":",details[..],"}"));
                    }
                } else if tname == "office_query" {
                    let sel, _ = json::as_string(json::member(args_n, "selector"));
                    let lim = json_opt_i64(json::member(args_n, "limit"), 200);
                    if lim < 1 || lim > 1000 { mcp_error(id_str[..],"use.office.query_limit_invalid"); continue; }
                    if !ooxml::valid_sheet_selector(sel) {
                        mcp_error(id_str[..],"use.office.selector_invalid");
                        continue;
                    }
                    var arr: u8[>..] = []; var tot: i64 = 0;
                    if ooxml::query_json(bk, sel, lim, arr, tot) {
                        mcp_reply_tool(id_str[..], false, str("{\"session\":", sj[..], ",\"matches\":", tot, ",\"returned\":",min(tot,lim),",\"truncated\":",tot > lim,",\"results\":[", arr[..], "]}"));
                    } else { mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.query_failed\"}"); }
                } else if tname == "office_find" {
                    let fnd, _ = json::as_string(json::member(args_n, "find"));
                    let p, has_p = json::as_string(json::member(args_n, "path"));
                    let lim = json_opt_i64(json::member(args_n, "limit"), 50);
                    var rj: u8[>..] = []; var tot: i64 = 0;
                    let mode = office_dump::string(args_n,"mode");
                    if lim < 1 || lim > 200 { mcp_error(id_str[..],"use.office.text_find_limit_invalid"); continue; }
                    let error = ooxml_edit::search_document(bk,if has_p && p.len > 0 { p } else { "/" },fnd,lim,mode == "regex",rj,tot);
                    if error.len > 0 { mcp_error(id_str[..],error); continue; }
                    mcp_reply_tool(id_str[..],false,str("{\"session\":",sj[..],",\"result\":",rj[..],"}"));
                } else if tname == "office_view" {
                    let v, _ = json::as_string(json::member(args_n, "view"));
                    var rj: u8[>..] = [];
                    let error = mcp_view(bk,args_n,v,rj,slots[idx].legacy_text);
                    if error.len > 0 { mcp_view_error(id_str[..],error,args_n); continue; }
                    mcp_reply_tool(id_str[..],false,str("{\"session\":",sj[..],",\"view\":\"",v,"\",\"result\":",rj[..],"}"));
                } else {
                    let part, _ = json::as_string(json::member(args_n, "part"));
                    var rj: u8[>..] = [];
                    var decoded: u8[>..] = [];
                    let issue = ooxml::inspect_xml_part(bk,part,true,decoded,rj,true);
                    if issue.len == 0 {
                        mcp_reply_tool(id_str[..], false, str("{\"session\":", sj[..], ",\"result\":", rj[..], "}"));
                    } else { mcp_error(id_str[..],issue); }
                }
            } else if tname == "office_apply_batch" {
                let sid, _ = json::as_string(json::member(args_n, "session"));
                let idx = document_session(id_str[..],slots[..],sid,true);
                if idx < 0 { continue; }
                var bk = opc::Book { .. };
                let sbytes = blob_pool[slots[idx].bytes_off..slots[idx].bytes_off + slots[idx].bytes_len];
                if !opc::open(sbytes, bk) { mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.package_invalid\"}"); continue; }
                var batch = office_batch::Result { .. };
                let error = apply_compatible_batch(bk,json::member(args_n,"mutations"),raw_argument(trimmed,"mutations"),batch,true);
                if error.len > 0 {
                    let details = if batch.details.len > 0 { batch.details[..] } else { "{}" };
                    if error == office_dump::INVALID {
                        print("{\"jsonrpc\":\"2.0\",\"id\":",id_str[..],",\"error\":{\"code\":-32602,",
                              "\"message\":\"Invalid mutation arguments\",\"data\":{\"code\":\"",error,"\",\"details\":",details,"}}}");
                    } else {
                        // Existing clients distinguish a rolled-back multi-step edit
                        // from a missing node on a single operation.
                        let rollback = error == "use.office.node_not_found" && office_dump::array_size(json::member(args_n,"mutations")) > 1;
                        let code = if rollback { "use.office.batch_failed" } else { error };
                        mcp_reply_tool(id_str[..],true,str("{\"code\":\"",code,"\",\"details\":",details,"}"));
                    }
                    continue;
                }
                var updated_bytes: u8[>..] = [];
                if !opc::save_book(bk, updated_bytes) { mcp_reply_tool(id_str[..], true, "{\"code\":\"use.office.save_failed\"}"); continue; }
                release_session_bytes(slots,idx,blob_pool);
                slots[idx].bytes_off = blob_pool.len;
                slots[idx].bytes_len = updated_bytes.len;
                blob_pool.append(updated_bytes[..]);
                slots[idx].dirty = true;
                slots[idx].legacy_text = batch.legacy;
                slots[idx].content_sha.clear();
                slots[idx].content_sha.append(office_dump::fingerprint(bk)[..]);
                var sj: u8[>..] = []; json::format_string(sj,slots[idx].id[..]);
                mcp_reply_tool(id_str[..], false, str("{\"session\":", sj[..], ",\"atomic\":true,\"persisted\":false,\"applied\":", batch.applied, ",\"result\":",batch.json[..],",\"document\":", session_json(slots[idx])[..], "}"));
            } else if tname == "office_merge_template" {
                let sid, _ = json::as_string(json::member(args_n, "session"));
                let idx = document_session(id_str[..],slots[..],sid);
                if idx < 0 { continue; }
                let slot = slots[idx];
                mcp_merge(id_str[..], slot, blob_pool[slot.bytes_off..slot.bytes_off + slot.bytes_len],
                          args_n, raw_argument(trimmed, "data"));
            } else if tname == "office_save" {
                let sid, _ = json::as_string(json::member(args_n, "session"));
                let idx = document_session(id_str[..],slots[..],sid,true);
                if idx < 0 { continue; }
                let start = slots[idx].bytes_off;
                let end = start+slots[idx].bytes_len;
                mcp_save(id_str[..],args_n,slots[idx],blob_pool[start..end]);
            } else if tname == "office_close" {
                let sid, _ = json::as_string(json::member(args_n, "session"));
                let disc, has_disc = json::as_bool(json::member(args_n, "discard"));
                let discard = if has_disc { disc } else { false };
                let idx = document_session(id_str[..],slots[..],sid);
                if idx < 0 { continue; }
                if !policy::session_close_allowed(slots[idx].dirty, discard) {
                    session_failure(id_str[..],"use.office.unsaved_changes","The session contains unsaved edits","{}","","Save first or explicitly close with discard=true.");
                    continue;
                }
                var pj: u8[>..] = []; json::format_string(pj, slots[idx].path[..]);
                var sj: u8[>..] = []; json::format_string(sj, sid);
                release_session_bytes(slots,idx,blob_pool);
                slots[idx].active = false;
                slots[idx].dirty = false;
                mcp_reply_tool(id_str[..], false, str("{\"session\":", sj[..], ",\"closed\":true,\"discarded\":", discard, ",\"path\":", pj[..], "}"));
            } else if tname == "office_install_compat" {
                var provider: u8[>..] = [];
                let reason = compat::resolve(true,VERSION,provider);
                if reason.len > 0 {
                    mcp_reply_tool(id_str[..],true,str("{\"code\":\"",reason,"\",\"message\":\"Compatibility provider is unavailable.\"}"));
                } else {
                    mcp_reply_tool(id_str[..],false,provider[..]);
                }
            } else if tname == "office_collaboration_create" {
                let stp, _ = json::as_string(json::member(args_n, "store"));
                let art, _ = json::as_string(json::member(args_n, "artifactId"));
                let knd, _ = json::as_string(json::member(args_n, "kind"));
                let act, _ = json::as_string(json::member(args_n, "actorId"));
                let op, _ = json::as_string(json::member(args_n, "operationId"));
                let md_s, ok_m = json::as_string(json::member(args_n, "mode"));
                let init_u, _ = json::as_string(json::member(args_n, "initialUpdateBase64"));
                let cid = json_opt_i64(json::member(args_n, "clientId"), 0);
                if json::member(args_n,"clientId") && (cid < 1 || cid > yjs::MAX_CLIENT_ID) { mcp_parameters(id_str[..],tname); continue; }
                var rep = collab::ReplicaStore { .. };
                let identity_err = collab::read_replica_identity(rep, args_n);
                if identity_err.len > 0 { mcp_reply_tool(id_str[..], true, str("{\"code\":\"", identity_err, "\"}")); continue; }
                let joined = json::member(args_n,"initialUpdateBase64") != null;
                var raw: u8[>..] = [];
                if joined {
                    let issue = collab::decode_bounded_base64(init_u,collab::MAX_MESSAGE,raw,"office.collaboration.invalid_base64");
                    if issue.len > 0 { mcp_error(id_str[..],issue); continue; }
                }
                let created = collab::open_replica_store(rep,stp,art,knd,act,op,if ok_m { md_s } else { "edit" },cid,raw[..],joined);
                if created.len > 0 { mcp_error(id_str[..],created); continue; }
                var insp: u8[>..] = []; collab::inspect_json(rep, stp, insp);
                mcp_reply_tool(id_str[..], false, str("{\"action\":\"",if init_u.len > 0 { "joined" } else { "created" },"\",\"replica\":", insp[..], "}"));
            } else if tname == "office_collaboration_inspect" {
                let stp, _ = json::as_string(json::member(args_n, "store"));
                var rep = collab::ReplicaStore { .. };
                if !collab::load_store(stp, rep) { mcp_reply_tool(id_str[..], true, "{\"code\":\"office.collaboration.store_not_found\"}"); continue; }
                var insp: u8[>..] = []; collab::inspect_json(rep, stp, insp);
                mcp_reply_tool(id_str[..], false, inspection_reply(insp[..]));
            } else if tname == "office_collaboration_read" {
                let stp, _ = json::as_string(json::member(args_n, "store"));
                var rep = collab::ReplicaStore { .. };
                if !collab::load_store(stp, rep) { mcp_reply_tool(id_str[..], true, "{\"code\":\"office.collaboration.store_not_found\"}"); continue; }
                let projection,_ = json::as_bool(json::member(args_n,"projection"));
                var response: u8[>..] = [];
                let issue = replica_read_json(rep,"read",projection,true,response);
                if issue.len > 0 { mcp_error(id_str[..],issue); continue; }
                mcp_reply_tool(id_str[..],false,response[..]);
            } else if tname == "office_collaboration_find" {
                let stp, _ = json::as_string(json::member(args_n, "store"));
                let needle, _ = json::as_string(json::member(args_n, "find"));
                var rep = collab::ReplicaStore { .. };
                if !collab::load_store(stp, rep) { mcp_reply_tool(id_str[..], true, "{\"code\":\"office.collaboration.store_not_found\"}"); continue; }
                let value = json::member(args_n,"limit");
                let limit = if value == null { collab::FIND_DEFAULT } else { collab::j_i64(value,0) };
                var out: u8[>..] = []; var human: u8[>..] = [];
                let err = replica_find_result(rep,needle,limit,value != null,true,out,human);
                if err.len > 0 { mcp_reply_tool(id_str[..],true,str("{\"code\":\"",err,"\"}")); continue; }
                mcp_reply_tool(id_str[..],false,out[..]);
            } else if tname == "office_collaboration_diff" {
                let stp, _ = json::as_string(json::member(args_n, "store"));
                var rep = collab::ReplicaStore { .. };
                if !collab::load_store(stp, rep) { mcp_reply_tool(id_str[..], true, "{\"code\":\"office.collaboration.store_not_found\"}"); continue; }
                var remote = yjs::StateVector { .. };
                let value = json::member(args_n, "stateVectorBase64");
                if value != null {
                    let encoded, valid = json::as_string(value);
                    if !valid { mcp_reply_tool(id_str[..], true, "{\"code\":\"office.collaboration.usage\"}"); continue; }
                    var raw: u8[>..] = [];
                    let err = collab::decode_vector_base64(encoded, raw);
                    if err.len > 0 { mcp_reply_tool(id_str[..], true, str("{\"code\":\"", err, "\"}")); continue; }
                    let invalid = collab::decode_vector(raw[..], remote);
                    if invalid.len > 0 { mcp_reply_tool(id_str[..], true, str("{\"code\":\"", invalid, "\"}")); continue; }
                }
                var update: u8[>..] = [];
                let diff_err = collab::diff_update(rep, remote, update);
                if diff_err.len > 0 { mcp_reply_tool(id_str[..], true, str("{\"code\":\"", diff_err, "\"}")); continue; }
                var dj: u8[>..] = []; collab::diff_json(rep, update[..], dj);
                mcp_reply_tool(id_str[..], false, dj[..]);
            } else if tname == "office_collaboration_apply" {
                let stp, _ = json::as_string(json::member(args_n, "store"));
                let ub64, _ = json::as_string(json::member(args_n, "updateBase64"));
                let act, _ = json::as_string(json::member(args_n, "actorId"));
                let op, _ = json::as_string(json::member(args_n, "operationId"));
                let md, _ = json::as_string(json::member(args_n, "mode"));
                var rep = collab::ReplicaStore { .. };
                if !collab::load_store(stp, rep) { mcp_reply_tool(id_str[..], true, "{\"code\":\"office.collaboration.store_not_found\"}"); continue; }
                var scope = collab::SyncScope { artifact: office_dump::string(args_n,"artifactId"),
                                                kind: office_dump::string(args_n,"kind"), .. };
                var if_sv: u8[>..] = [];
                let vector_error = mcp_vector(rep,args_n,if_sv);
                if vector_error.len > 0 { mcp_error(id_str[..],vector_error); continue; }
                let oka, replay, errc = collab::apply_binary_update(rep, ub64, act, op, md, if_sv,true,scope);
                if !oka { mcp_reply_tool(id_str[..], true, str("{\"code\":\"", errc, "\"}")); continue; }
                if !replay && !collab::save_store(rep,stp) {
                    mcp_reply_tool(id_str[..],true,"{\"code\":\"office.collaboration.save_failed\"}"); continue;
                }
                var receipt: u8[>..] = [];
                binary_receipt(rep,op,replay,receipt);
                mcp_reply_tool(id_str[..],false,receipt[..]);
            } else if tname == "office_collaboration_mutate" {
                let stp, _ = json::as_string(json::member(args_n, "store"));
                let act, _ = json::as_string(json::member(args_n, "actorId"));
                let op, _ = json::as_string(json::member(args_n, "operationId"));
                let md, _ = json::as_string(json::member(args_n, "mode"));
                var rep = collab::ReplicaStore { .. };
                if !collab::load_store(stp, rep) { mcp_reply_tool(id_str[..], true, "{\"code\":\"office.collaboration.store_not_found\"}"); continue; }
                if !collab_document_matches(args_n,rep) { mcp_error(id_str[..],"office.collaboration.document_mismatch"); continue; }
                var if_sv: u8[>..] = [];
                let vector_error = mcp_vector(rep,args_n,if_sv);
                if vector_error.len > 0 { mcp_error(id_str[..],vector_error); continue; }
                let msub = raw_argument(trimmed, "mutation");
                if msub.len == 0 { mcp_reply_tool(id_str[..], true, "{\"code\":\"office.collaboration.missing_mutation\"}"); continue; }
                var report = collab::MutationReport { .. };
                let okm,replay,errc = collab::mutate_replica(rep,msub,act,op,md,if_sv,false,report);
                if !okm {
                    if report.invalid_parameters { mcp_parameters(id_str[..],tname,errc); }
                    else { mcp_reply_tool(id_str[..],true,str("{\"code\":\"",errc,"\",\"details\":",replica_conflict(report)[..],"}")); }
                    continue;
                }
                if !replay && !collab::save_store(rep,stp) {
                    mcp_reply_tool(id_str[..],true,"{\"code\":\"office.collaboration.save_failed\"}"); continue;
                }
                if report.structured {
                    let response = typed_receipt(rep,op,msub,report,replay,true);
                    mcp_reply_tool(id_str[..],false,response[..]);
                } else { mcp_replica_receipt(id_str[..],rep,"mutated",op,replay,report.caret); }
            } else if tname == "office_collaboration_events" {
                let stp, _ = json::as_string(json::member(args_n, "store"));
                var rep = collab::ReplicaStore { .. };
                if !collab::load_store(stp, rep) { mcp_reply_tool(id_str[..], true, "{\"code\":\"office.collaboration.store_not_found\"}"); continue; }
                mcp_events(id_str[..],args_n,rep);
            } else if tname == "office_collaboration_checkpoint" {
                let stp, _ = json::as_string(json::member(args_n, "store"));
                let act, _ = json::as_string(json::member(args_n, "actorId"));
                let op, _ = json::as_string(json::member(args_n, "operationId"));
                let lv, _ = json::as_bool(json::member(args_n, "leave"));
                var rep = collab::ReplicaStore { .. };
                if !collab::load_store(stp, rep) { mcp_reply_tool(id_str[..], true, "{\"code\":\"office.collaboration.store_not_found\"}"); continue; }
                var scope = collab::SyncScope { artifact: office_dump::string(args_n,"artifactId"),
                                                kind: office_dump::string(args_n,"kind"), .. };
                var if_sv: u8[>..] = [];
                let vector_error = mcp_vector(rep,args_n,if_sv);
                if vector_error.len > 0 { mcp_error(id_str[..],vector_error); continue; }
                let md, _ = json::as_string(json::member(args_n,"mode"));
                let ok, replay, errc = collab::checkpoint(rep,act,op,md,lv,if_sv,scope);
                if !ok { mcp_reply_tool(id_str[..],true,str("{\"code\":\"",errc,"\"}")); continue; }
                if !replay && !collab::save_store(rep,stp) {
                    mcp_reply_tool(id_str[..],true,"{\"code\":\"office.collaboration.save_failed\"}"); continue;
                }
                var receipt: u8[>..] = [];
                checkpoint_receipt(rep,lv,op,replay,receipt);
                mcp_reply_tool(id_str[..],false,receipt[..]);
            } else {
                print("{\"jsonrpc\":\"2.0\",\"id\":", id_str[..], ",\"error\":{\"code\":-32601,\"message\":\"Unknown tool\"}}");
            }
        } else {
            print("{\"jsonrpc\":\"2.0\",\"id\":", id_str[..], ",\"error\":{\"code\":-32601,\"message\":\"Method not found\"}}");
        }
    }
    return 0;
}
