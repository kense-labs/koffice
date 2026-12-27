// External K host acceptance. The reviewer choice is a test fixture supplied by
// the host. The model only supplies the proposed batch.
import std;
import json;
import koffice_sdk;

fn read_review_digest(preview: const u8[:], tenant: const u8[:]) -> u8[>..] {
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let obj, error = json::parse(preview,nodes,decoded);
    assert(error.len == 0);
    guard obj else { return []; }
    let owner, has_owner = json::as_string(json::member(obj,"tenant"));
    let document, has_document = json::as_string(json::member(obj,"document"));
    let reviewer, has_reviewer = json::as_string(json::member(obj,"reviewer"));
    let revision, has_revision = json::as_i64(json::member(obj,"baseRevision"));
    let digest, has_digest = json::as_string(json::member(obj,"reviewDigest"));
    assert(has_owner && owner == tenant && has_document && document == "terms");
    assert(has_reviewer && reviewer == "reviewer" && has_revision && revision == 0);
    assert(has_digest && digest.len == 64);
    var result: u8[>..] = [];
    result.append(digest);
    return result;
}

fn test_assigned_review_across_tenants() {
    var rt = office::OfficeRuntime { .. };
    assert(office::initialize(rt) > 0);
    let original = "# 条款\n";
    let a = office::open_bytes(rt,"md",original);
    let b = office::open_bytes(rt,"md",original);
    assert(a > 0 && b > 0 && a != b);
    assert(office::bind_review(rt,a,"north","terms","reviewer") == office::OK);
    assert(office::bind_review(rt,b,"south","terms","reviewer") == office::OK);
    let batch = """[{"action":"type_text","text":"付款期限为三十日。"}]""";
    let pa = office::propose(rt,a,0,"assistant",batch,60000);
    let pb = office::propose(rt,b,0,"assistant",batch,60000);
    assert(pa > 0 && pb > 0);
    let first = office::preview(rt,a,pa);
    let second = office::preview(rt,b,pb);
    let da = read_review_digest(first[..],"north");
    let db = read_review_digest(second[..],"south");
    assert(da.len == 64 && db.len == 64 && da[..] != db[..]);
    assert(office::review_decide(rt,b,pb,"reviewer",da[..],true) == office::REJECTED);
    assert(office::review_decide(rt,a,pa,"reviewer",db[..],true) == office::REJECTED);
    assert(office::review_decide(rt,a,pa,"assistant",da[..],true) == office::REJECTED);
    assert(office::decide(rt,b,pb,true) == office::REJECTED);
    assert(office::apply_proposal(rt,a,pa) == office::NEED_APPROVAL);
    assert(office::apply_proposal(rt,b,pb) == office::NEED_APPROVAL);
    assert(office::review_decide(rt,a,pa,"reviewer",da[..],true) == office::OK);
    assert(office::apply_proposal(rt,a,pa) == 1);
    assert(office::apply_proposal(rt,a,pa) == office::STALE);
    assert(office::apply_proposal(rt,b,pb) == office::NEED_APPROVAL);
    assert(office::review_decide(rt,b,pb,"reviewer",db[..],false) == office::OK);
    assert(office::apply_proposal(rt,b,pb) == office::STALE);
    var edited: u8[>..] = [];
    var untouched: u8[>..] = [];
    assert(office::export_bytes(rt,a,1,edited) == office::OK);
    assert(office::export_bytes(rt,b,0,untouched) == office::OK);
    assert(edited[..] == "# 条款\n付款期限为三十日。\n" && untouched[..] == original);
    assert(office::close(rt,b) == office::OK);
    assert(office::close(rt,a,true) == office::OK);
    assert(office::shutdown(rt) == office::OK);
}
