import std;
import koffice_sdk;
import koffice_opc;

fn test_sdk_mail_merge_presence_and_derived_event() {
    var rt = office::OfficeRuntime { .. };
    assert(office::initialize(rt) > 0);

    // 1) Non-destructive DOCX mail merge
    let doc_id = office::create_document(rt, "docx");
    assert(doc_id > 0);
    assert(office::execute(rt, doc_id, 0, "{\"action\":\"type_text\",\"text\":\"合同甲方：{{client}}\"}") == 1);
    var merged: u8[>..] = [];
    assert(office::mail_merge(rt, doc_id, "{\"client\":\"星河科技\"}", merged) == office::OK);
    var book = opc::Book { .. };
    assert(opc::open(merged[..], book));
    let dxml = opc::read(book, "word/document.xml");
    assert(find(dxml, "星河科技") >= 0 && find(dxml, "{{client}}") < 0);
    // Original session remains untouched
    var orig: u8[>..] = [];
    assert(office::export_bytes(rt, doc_id, 1, orig) == office::OK);
    var orig_book = opc::Book { .. };
    assert(opc::open(orig[..], orig_book));
    assert(find(opc::read(orig_book, "word/document.xml"), "{{client}}") >= 0);

    // Negative control: mail_merge rejected on non-docx session
    let xl_id = office::create_document(rt, "xlsx");
    assert(xl_id > 0);
    assert(office::mail_merge(rt, xl_id, "{\"client\":\"X\"}", merged) == office::INVALID_ARGUMENT);

    // 2) DerivedChanged event notification on XLSX session
    let _ = office::poll_event(rt); // drain prior events
    assert(office::notify_derived_change(rt, xl_id) == office::OK);
    var found_derived = false;
    for _ in 16 {
        let ev = office::poll_event(rt);
        if ev.len == 0 { break; }
        if find(ev[..], "DerivedChanged") >= 0 { found_derived = true; }
    }
    assert(found_derived);
    assert(office::notify_derived_change(rt, doc_id) == office::INVALID_ARGUMENT);

    // 3) Presence payload encoding & validation
    var pres: u8[>..] = [];
    assert(office::encode_presence("alice", "docx", "editing", 4, 12, pres));
    assert(office::check_presence(pres[..]));
    assert(!office::encode_presence("", "docx", "editing", 0, 0, pres));
    assert(!office::encode_presence("alice", "badfmt", "editing", 0, 0, pres));
    assert(!office::check_presence("{\"schemaVersion\":2}"));

    assert(office::close(rt, doc_id, true) == office::OK);
    assert(office::close(rt, xl_id, true) == office::OK);
    assert(office::shutdown(rt) == office::OK);
}
