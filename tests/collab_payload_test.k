import std;
import json;
import koffice_collab;

fn verify_watch_payload(kind: const u8[:], operation: const u8[:], vector: const u8[:],
                        src: const u8[:], expected: const u8[:], artifact: const u8[:] = "watch",
                        mode: i64 = collab::MODE_EDIT, actor: const u8[:] = "writer") {
    var rep = collab::ReplicaStore { .. };
    rep.kind.clear();
    rep.kind.append(kind);
    rep.actor_id.append(actor);
    rep.artifact_id.append(artifact);
    rep.mode = mode;
    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let mutation,err = json::parse(src,nodes,buf);
    assert(err.len == 0);
    let hash = collab::watch_payload_hash(rep,operation,vector,mutation,"");
    assert(hash[..] == expected);
}

fn test_payload_matches_aster_watch_with_and_without_vector() {
    var rep = collab::ReplicaStore { .. };
    rep.actor_id.append("writer");
    rep.artifact_id.append("watch");
    let update = "db2e996a151fe13d60bee2fff46e4ce8931dcd7cbb4a38b4d3fd0ef7be7bcaaf";
    let sync = collab::watch_payload_hash(rep,"remote","AQkK",null,update);
    assert(sync[..] == "7577174bcb333bc837d3fde34ef35278a683fe1c76785a95ed862102105d1522");
    let edit = """{"markdown":"revised","type":"markdown-replace","expectedMarkdown":"中文 🌟"}""";
    let digest = "ddbd4aeda755f9c0e0408985d880f6dee4869931ff4099bc320f512e28ff19ca";
    verify_watch_payload("markdown","write","AgcFCQo=",edit,digest);
    verify_watch_payload("markdown","write","AgkKBwU=",edit,digest);
    verify_watch_payload("markdown","later","",
        """{"type":"markdown-replace","expectedMarkdown":"revised","markdown":"finished"}""",
        "7e4472560e17f3a480c504b2f099e3834a6751a3064f042e38cf4e3d4ad5c7fb");
}

// These watch records were produced by the reference CLI on local stores.
fn test_payload_typed_options_and_untyped_order() {
    verify_watch_payload("document","remove","",
        """{"commentId":"c1","type":"document-comment-delete"}""",
        "9c76d17b76579763f175143b5ebce6a5957b03502fbb06485d18b11541dc8624",
        "fixture-document",collab::MODE_COMMENT,"editor");
    verify_watch_payload("document","detach","",
        """{"type":"document-replace-text","search":"Hello 😀","expectedMatches":1,"indexUtf16":null,"replacement":"你好"}""",
        "fe1d3e3011f8fd7543407e9140980201720caaa769acacd04da5a201336dda55",
        "fixture-document",collab::MODE_EDIT,"editor");
    verify_watch_payload("spreadsheet","money","",
        """{"nextCell":{"v":0.125,"m":"报价","ct":{"t":"n"},"custom":[1e16,1e-6,-0.0,1.0,2]},"column":3,"row":2,"sheetId":"sheet-data","type":"spreadsheet-set-cell"}""",
        "338d95d55b8e54f6241013a9f16a76ec637a7ae90bb12b9792a29b7538a2e7aa","fixture-spreadsheet");
    verify_watch_payload("spreadsheet","batch","",
        """{"type":"spreadsheet-batch-cells","sheetId":"sheet-data","changes":[{"nextCell":{"v":"货"},"column":4,"row":3}]}""",
        "cdd39cb0955d439327b13cbf63628187a00eaae9787a70c4b2e75c30c5638f96","fixture-spreadsheet");
    verify_watch_payload("pdf","mark","",
        """{"type":"pdf-propose-redaction","proposalId":"A","pageIndex":2,"proposedAt":"2026-08-17T10:00:00.000Z","rects":[{"top":2.5,"bottom":30,"left":-1.5,"right":10.25}]}""",
        "435144f9efcdc9dae04e4274a1f16b28c402f985f5ed58ff3cc138f4719079aa","fixture-pdf");
}
