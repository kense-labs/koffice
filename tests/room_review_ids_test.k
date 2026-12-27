import std;
import os;
import koffice_collab;
import koffice_docx;
import koffice_formula;
import koffice_markdown;
import koffice_opc;
import koffice_pdf;
import koffice_pptx;
import koffice_surface;
import koffice_ui;
import koffice_xlsx;

// External writers can assign consecutive IDs to a root and its reply.
// Build a real package with the body range, relationships and both parts.
fn review_ids_fixture(path: const u8[:]) {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(bytes, "A 合同 & 预算") && opc::open(bytes[..], book));
    assert(docx_review::add(book, 1, "Alice", "旧批注") == 1);
    let notes = str(opc::XML, "<w:comments xmlns:w=\"", markup::WORD_NS, "\" xmlns:w14=\"", docx_review::W14, "\">",
        "<w:comment w:id=\"1\" w:author=\"Alice\"><w:p w14:paraId=\"00000011\"><w:r><w:t>旧批注</w:t></w:r></w:p></w:comment>",
        "<w:comment w:id=\"2\" w:author=\"Bob\"><w:p w14:paraId=\"00000012\"><w:r><w:t>旧回复</w:t></w:r></w:p></w:comment>",
        "</w:comments>");
    let ext = str(opc::XML, "<w15:commentsEx xmlns:w15=\"", docx_review::W15, "\">",
        "<w15:commentEx w15:paraId=\"00000011\" w15:done=\"0\"/>",
        "<w15:commentEx w15:paraId=\"00000012\" w15:paraIdParent=\"00000011\" w15:done=\"0\"/>",
        "</w15:commentsEx>");
    assert(opc::set_part(book, "word/comments.xml", notes[..]));
    assert(opc::set_part(book, "word/commentsExtended.xml", ext[..]));
    var package_bytes: u8[>..] = [];
    assert(opc::save_book(book, package_bytes) && write_file_atomic(path, package_bytes[..]));
}

fn review_ids_check_threads(doc: const writer::WriterDocument&) {
    assert(doc.blocks.len == 1 && doc.text_pool[..] == "A 合同 & 预算");
    assert(doc.comments.len == 2 && doc.replies.len == 2);
    assert(doc.comments[0].id == 1 && doc.comments[0].text[..] == "旧批注");
    assert(doc.replies[0].comment_id == 1 && doc.replies[0].text[..] == "旧回复");
    assert(doc.comments[1].id == 3 && doc.comments[1].text[..] == "新意见 <&>");
    assert(doc.comments[1].anchor_path[..] == "/body/p[1]" && doc.comments[1].author[..] == "Cara");
    assert(doc.replies[1].comment_id == 3 && doc.replies[1].text[..] == "已回复");
    assert(doc.replies[1].author[..] == "Dan");
}

fn test_workspace_review_ids_reserve_existing_reply_on_save_and_reopen() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-review-ids-", folder));
    let path = str(folder[..], "/reviews.docx");
    review_ids_fixture(path[..]);
    var ws = koffice_workspace::DesktopWorkspace { .. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdf_doc = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    assert(koffice_workspace::open_tab_from_disk(ws, path[..], doc, sheet, calc, deck, md, pdf_doc, cm) == 0);
    assert(doc.comments.len == 1 && doc.replies.len == 1 && doc.replies[0].comment_id == 1);
    let add = """[{"action":"add_comment","paragraph":1,"text":"新意见 <&>","author":"Cara"}]""";
    assert(koffice_workspace::exec_script_json(ws, add, doc, sheet, calc, deck, md, pdf_doc, cm));
    assert(doc.comments.len == 2 && doc.comments[1].id == 3);
    let reply = """[{"action":"reply_comment","id":3,"text":"已回复","author":"Dan"},{"action":"save"}]""";
    assert(koffice_workspace::exec_script_json(ws, reply, doc, sheet, calc, deck, md, pdf_doc, cm));
    assert(!ws.tabs[0].dirty && ws.tabs[0].save_count == 1);
    review_ids_check_threads(doc);
    var disk: u8[>..] = [];
    var book = opc::Book { .. };
    assert(read_file(path[..], disk) && opc::open(disk[..], book));
    assert(find(opc::read(book, "word/comments.xml"), "w:id=\"2\" w:author=\"Bob\"") >= 0);
    assert(find(opc::read(book, "word/document.xml"), "<w:commentReference w:id=\"3\"/>") >= 0);
    var reopened = koffice_workspace::DesktopWorkspace { .. };
    var fresh = writer::WriterDocument { .. };
    assert(koffice_workspace::open_tab_from_disk(reopened, path[..], fresh, sheet, calc, deck, md, pdf_doc, cm) == 0);
    review_ids_check_threads(fresh);
    assert(os::remove_dir_all(folder[..]));
}

fn review_member_request(host: room_host::Host&, kind: i64, row: i64, text: const u8[:]) -> u8[>..] {
    let col = if kind == room::REPLACE { 1 } else { 0 };
    var e = room::Event { kind: kind, row: row, col: col, rev: host.events.len, .. };
    e.actor.append("Owner");
    e.id.append(str("op-", kind)[..]);
    var body: u8[>..] = [];
    room::encode_event(e, text, body);
    // The authenticated member determines both role and actor.
    let packet = str("reviewer-test-token\n", host.document[..], "\n", host.room_id[..], "\n",
        body[..body.len-1], ",\"role\":\"owner\"}");
    var response: u8[>..] = [];
    return str(room_host::respond(host, packet[..], response));
}

fn test_room_review_role_cannot_edit_resolve_or_restore() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-review-roles-", folder));
    let path = str(folder[..], "/seed.docx");
    let log = str(folder[..], "/room.log");
    let config = str(folder[..], "/members.json");
    review_ids_fixture(path[..]);
    let members = """[{"actor":"Owner","role":"owner","token":"owner-test-token"},{"actor":"Reviewer","role":"comment","token":"reviewer-test-token"}]""";
    assert(write_file_atomic(config[..], members));
    var host = room_host::Host { .. };
    assert(room_host::init(host, path[..], log[..], config[..]));
    assert(host.members[1].role == collab::MODE_COMMENT);
    assert(review_member_request(host, koffice_workspace::EDIT_COMMENT, 1, "新批注")[..] == "");
    assert(review_member_request(host, koffice_workspace::EDIT_REPLY, 3, "新回复")[..] == "");
    assert(host.events.len == 2);
    for e in host.events { assert(e.actor[..] == "Reviewer"); }
    let before = str(host.log[..]);
    assert(review_member_request(host, room::SPLICE, 1, "正文")[..] == "permission_denied");
    assert(review_member_request(host, room::REPLACE, 1, "AB")[..] == "permission_denied");
    assert(review_member_request(host, koffice_workspace::EDIT_TEXT, 0, "追加")[..] == "permission_denied");
    assert(review_member_request(host, koffice_workspace::EDIT_RESOLVE, 3, "")[..] == "permission_denied");
    assert(review_member_request(host, room::RESTORE, 0, "")[..] == "permission_denied");
    var disk: u8[>..] = [];
    assert(read_file(log[..], disk) && disk[..] == before[..] && host.log[..] == before[..]);
    assert(host.events.len == 2 && host.members[1].role == collab::MODE_COMMENT);
    assert(!room::can_submit(collab::MODE_VIEW, koffice_workspace::EDIT_COMMENT, false));
    assert(room::can_submit(collab::MODE_EDIT, room::SPLICE, false));
    assert(room::can_submit(collab::MODE_EDIT, room::REPLACE, false));
    assert(!room::can_submit(collab::MODE_EDIT, room::RESTORE, false));
    assert(room::can_submit(room::OWNER, room::RESTORE, false));
    assert(os::remove_dir_all(folder[..]));
}
