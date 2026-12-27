import std;
import os;
import koffice_collab;
import koffice_docx;
import koffice_session;
import koffice_surface;

const BATCH_EDIT: const u8[:] = """[{"action":"replace_text","find":"甲方","text":"委托方"},{"action":"replace_text","find":"委托方","text":"签约方"}]""";
const BATCH_MISSING: const u8[:] = """[{"action":"replace_text","find":"甲方","text":"委托方"},{"action":"replace_text","find":"甲方","text":"签约方"}]""";
const BATCH_ACTOR: const u8[:] = "owner-batch-credential";
const BATCH_ID: const u8[:] = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";

fn post_review_batch(host: room_host::Host&, rev: i64, commands: const u8[:], digest: const u8[:],
        expires: i64, guard_request: bool = true, token: const u8[:] = BATCH_ACTOR) -> u8[>..] {
    var e = room::Event { kind: room::REVIEW_BATCH, rev: rev, time: expires, .. };
    e.actor.append("Owner");
    e.id.append(BATCH_ID);
    var raw = str(token,"\n",host.document[..],"\n",host.room_id[..],"\n");
    if guard_request { format(raw,"REVIEW1\n",digest,"\n"); }
    room::encode_event(e,str(digest,"\n",commands)[..],raw);
    var response: u8[>..] = [];
    return str(room_host::respond(host,raw[..],response));
}

fn test_batch_approval_commits_once_after_full_server_validation() {
    var dir: u8[>..] = [];
    assert(os::create_temp_dir("koffice-atomic-batch-",dir));
    let source = str(dir[..],"/seed.docx");
    let log = str(dir[..],"/journal");
    let acl = str(dir[..],"/members");
    let members = """[{"actor":"Owner","token":"owner-batch-credential","role":"owner"},{"actor":"Viewer","token":"view-batch-credential","role":"view"}]""";
    var seed: u8[>..] = [];
    assert(markup::create_blank_docx(seed,"甲方合同") && write_file_atomic(source[..],seed[..]));
    assert(write_file_atomic(acl[..],members));
    var host = room_host::Host { .. };
    assert(room_host::init(host,source[..],log[..],acl[..]));
    let baseline = str(host.log[..]);
    let approved = session_engine::edit_batch("docx",seed[..],BATCH_EDIT);
    assert(approved.len > 0);
    let digest = collab::sha256_hex_bytes(approved[..]);
    let expires = time_ns()/1000000+60000;
    assert(post_review_batch(host,0,BATCH_MISSING,digest[..],expires)[..] == "invalid_document_operation");
    assert(post_review_batch(host,0,BATCH_EDIT,BATCH_ID,expires)[..] == "invalid_document_operation");
    assert(post_review_batch(host,0,BATCH_EDIT,digest[..],expires,false)[..] == "invalid_document_operation");
    assert(post_review_batch(host,0,BATCH_EDIT,digest[..],expires,true,"view-batch-credential")[..] == "permission_denied");
    assert(post_review_batch(host,0,BATCH_EDIT,digest[..],1)[..] == "approval_expired");
    var disk: u8[>..] = [];
    assert(read_file(log[..],disk) && disk[..] == baseline[..]);
    assert(host.events.len == 0 && host.log[..] == baseline[..]);
    assert(post_review_batch(host,0,BATCH_EDIT,digest[..],expires)[..] == "");
    assert(host.events.len == 1 && host.events[0].kind == room::REVIEW_BATCH && host.events[0].rev == 1);
    var reopened = room_host::Host { .. };
    assert(room_host::init(reopened,source[..],log[..],acl[..]));
    assert(post_review_batch(reopened,0,BATCH_EDIT,digest[..],expires)[..] == "");
    assert(post_review_batch(reopened,0,BATCH_MISSING,digest[..],expires)[..] == "operation_id_conflict");
    assert(post_review_batch(reopened,1,BATCH_EDIT,digest[..],expires)[..] == "operation_id_conflict");
    assert(room_host::conflicts(reopened,room::Event { kind: room::SPLICE, rev: 0, row: 1, .. }));
    disk.clear();
    assert(read_file(log[..],disk) && disk[..] == host.log[..] && reopened.events.len == 1);
    assert(os::remove_dir_all(dir[..]));
}

fn test_review_batch_enforces_shape_size_and_permissions() {
    var e = room::Event { kind: room::REVIEW_BATCH, .. };
    e.id.append(BATCH_ID);
    e.actor.append("Owner");
    var data: u8[>..] = [];
    var payload: u8[>..] = [];
    var parsed = room::Event { .. };
    room::encode_event(e,BATCH_EDIT,data);
    assert(!room::decode_event(data[..],parsed,payload));
    let value = str(BATCH_ID,"\n",BATCH_EDIT);
    data.clear();
    room::encode_event(e,value[..],data);
    assert(room::decode_event(data[..],parsed,payload) && payload[..] == value[..]);
    data.clear();
    e.sheet = 1;
    room::encode_event(e,value[..],data);
    assert(!room::decode_event(data[..],parsed,payload));
    assert(!room::can_submit(collab::MODE_COMMENT,room::REVIEW_BATCH,false));
    assert(room::can_submit(collab::MODE_EDIT,room::REVIEW_BATCH,false));
    let op = """{"action":"type_text","text":"批准"}""";
    var batch = str("[",op,"]");
    var seed: u8[>..] = [];
    assert(markup::create_blank_docx(seed,"合同"));
    assert(session_engine::edit_batch("docx",seed[..],batch[..],2).len == 0);
    batch.clear();
    batch.push('[');
    for i in 33 {
        if i > 0 { batch.push(','); }
        batch.append(op);
    }
    batch.push(']');
    assert(session_engine::edit_batch("docx",seed[..],batch[..]).len == 0);
    batch.resize(room::MAX_BATCH + 1,' ');
    assert(session_engine::edit_batch("docx",seed[..],batch[..]).len == 0);
}
