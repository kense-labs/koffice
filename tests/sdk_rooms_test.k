import std;
import koffice_session;
import koffice_collab;
import koffice_sdk;
import koffice_surface;

fn test_sdk_room_connection_errors_do_not_create_or_replace_sessions() {
    var ws = koffice_workspace::DesktopWorkspace { .. };
    assert(office::room_connect(ws,"md","seed",0,"alice") == office::INVALID_ARGUMENT);
    assert(office::room_connect(ws,"md","seed",1,"") == office::INVALID_ARGUMENT);
    assert(office::room_connect(ws,"md","seed",1,"alice","localhost","") == office::INVALID_ARGUMENT);
    assert(office::room_connect(ws,"md","seed",1,"alice","","ca.der") == office::INVALID_ARGUMENT);
    assert(office::room_connect(ws,"docx","broken",1,"alice") == office::INVALID_FILE);
    assert(office::room_pull(ws) == office::INVALID_HANDLE);
    var bytes: u8[>..] = [];
    bytes.append("preserved");
    assert(office::room_export(ws,0,bytes) == office::INVALID_HANDLE && bytes[..] == "preserved");
    assert(ws.tabs.len == 0 && ws.sources.len == 0);
    ws.tabs.push(koffice_workspace::TabEntry { path_len: 1, .. });
    ws.paths.append("x");
    assert(office::room_connect(ws,"md","seed",1,"alice") == office::BUSY);
    assert(office::room_close(ws) == office::INVALID_HANDLE && ws.paths[..] == "x");
}

fn test_sdk_room_validates_commands_before_transport() {
    var ws = koffice_workspace::DesktopWorkspace { active_tab: 0, .. };
    ws.tabs.push(koffice_workspace::TabEntry {
        surface: koffice_workspace::detect_surface_from_path("a.md"), source_len: 4, .. });
    ws.sources.append("seed");
    assert(koffice_workspace::init_room(ws,1));
    ws.session.id.append("0123456789abcdef0123456789abcdef");
    ws.session.account.append("alice");
    assert(office::room_submit(ws,0,"","{}") == office::INVALID_ARGUMENT);
    assert(office::room_submit(ws,0,"op","[{\"action\":\"save\"}]") == office::REJECTED);
    assert(office::room_submit(ws,0,"op","{\"action\":\"type_text\",\"text\":\"new\",\"operationId\":\"x\"}") == office::REJECTED);
    assert(ws.last_error[..] == "invalid_command" && ws.session.revision == 0 && ws.sources[..] == "seed");
    assert(office::room_close(ws) == office::OK && ws.session.port == 0 && ws.tabs.len == 0);
    assert(ws.sources.len == 0 && ws.room_heads.len == 0 && office::room_close(ws) == office::INVALID_HANDLE);
}

fn test_room_drafts_fail_closed_on_ranges_unknown_history_and_review() {
    var ws = koffice_workspace::DesktopWorkspace { .. };
    var cmd = session_engine::Command { .. };
    assert(office::draft_command("xlsx","""{"action":"set_number","row":2,"col":3,"number":"42"}""",cmd));
    ws.session.revision = 1;
    assert(!office::draft_disjoint(ws,0,"",cmd));
    ws.room_timeline.push(room::Event { kind: room::PASTE, rev: 1, row: 0, col: 0, delta: 1026, .. });
    assert(office::draft_disjoint(ws,0,"",cmd));
    ws.room_timeline[0].delta = 2052;
    assert(!office::draft_disjoint(ws,0,"",cmd));
    ws.room_timeline[0].sheet = 1;
    assert(office::draft_disjoint(ws,0,"",cmd));
    ws.room_timeline[0].kind = room::RESTORE;
    assert(!office::draft_disjoint(ws,0,"",cmd));
    ws.room_timeline[0].kind = room::REVIEW_BATCH;
    assert(!office::draft_disjoint(ws,0,"",cmd));
    ws.room_timeline[0].kind = koffice_workspace::EDIT_TEXT;
    var formula = session_engine::Command { .. };
    assert(office::draft_command("xlsx","""{"action":"set_formula","row":1,"col":1,"formula":"=A1+1"}""",formula));
    assert(!office::draft_disjoint(ws,0,"",formula));
    assert(office::draft_disjoint(ws,1,"",formula));
    var out: u8[>..] = [];
    assert(office::room_prepare(ws,0,"id","{}",out) == office::INVALID_HANDLE);
    assert(office::room_resume(ws,"bad") == office::INVALID_HANDLE);
    assert(office::room_draft_copy(ws,"bad",out) == office::INVALID_HANDLE);
    assert(!office::draft_command("docx","""{"reviewDigest":"abc"}""",cmd));
}

fn test_controlled_draft_expiry_is_fail_closed() {
    var c = room::Client { controlled: true, role: room::OWNER, draft_wall: 2000000000, draft_start: 1000, .. };
    assert(office::draft_deadline(c,1000,2000000000) == office::READ_ONLY);
    c.draft_seconds = 1;
    assert(office::draft_deadline(c,1000,2000000000) == 3000);
    assert(office::draft_deadline(c,1000000999,2999999999) == 3000);
    assert(office::draft_deadline(c,1000001000,2999999999) == office::EXPIRED);
    assert(office::draft_deadline(c,1000,3000000000) == office::EXPIRED);
    assert(office::draft_deadline(c,999,2000000000) == office::EXPIRED);
    assert(office::draft_deadline(c,1000,1999999999) == office::EXPIRED);
    c.role = collab::MODE_COMMENT;
    assert(office::draft_deadline(c,1000,2000000000) == office::READ_ONLY);
    c.controlled = false;
    assert(office::draft_deadline(c,1000,2000000000) == office::REJECTED);
}

fn test_file_routes_case_insensitive_without_word_fallback() {
    assert(session_engine::format_kind("/work/Foo.DoCx") == "docx");
    assert(session_engine::format_kind("Sheet.XlsX") == "xlsx");
    assert(session_engine::format_kind("Slides.PpTx") == "pptx");
    assert(session_engine::format_kind("File.pDf") == "pdf");
    assert(session_engine::format_kind("Note.MARKDOWN") == "md");
    assert(koffice_workspace::detect_surface_from_path("Note.MARKDOWN") ==
           koffice_workspace::detect_surface_from_path("note.md"));
    assert(koffice_workspace::detect_surface_from_path("archive.docx.bak") == -1);
    assert(koffice_workspace::detect_surface_from_path("unknown") == -1);
}
