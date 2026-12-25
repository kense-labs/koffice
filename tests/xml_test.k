import std;
import koffice_xml;

fn test_xml_validate_and_xxe_rejection() {
    assert(xml_dom::validate("<w:document xmlns:w=\"urn:test\"><w:body><w:p><w:r><w:t>ok</w:t></w:r></w:p></w:body></w:document>"));
    assert(!xml_dom::validate("<w:document><w:body></w:document>"));
    assert(!xml_dom::validate("<!DOCTYPE a><root/>"));
    assert(!xml_dom::validate("<!ENTITY a \"b\"><root/>"));
}

fn test_xml_spans_and_lossless_t_replace() {
    let doc = "<?xml version=\"1.0\"?><w:document xmlns:w=\"urn:w\"><w:body><w:p w:rsid=\"001\"><w:r><w:t>Hello draft</w:t></w:r></w:p><w:p><w:r><w:t>Second draft</w:t></w:r></w:p></w:body></w:document>";
    var spans: xml_dom::Span[>..] = [];
    assert(xml_dom::find_spans_at_depth(doc, "p", 3, spans));
    assert(spans.len == 2);

    var out: u8[>..] = [];
    var hits: i64 = 0;
    assert(xml_dom::scan_or_replace_t_text(doc, "draft", "final", 0, true, out, hits));
    assert(hits == 2);
    // Unedited attribute w:rsid="001" preserved byte-for-byte
    assert(find(out[..], "w:rsid=\"001\"") > 0);
    assert(find(out[..], "Hello final") > 0);
    assert(find(out[..], "Second final") > 0);
}
