import std;
import koffice_docx;
import koffice_opc;

fn test_hyperlink_target_and_metadata_contract() {
    let accepted: const u8[:][5] = ["https://example.org/path?x=1&y=2","http://example.com:8080","mailto:user@example.org",
        "https://[::1]/file","https://例子.测试/资料"];
    for target in accepted { assert(ooxml::hyperlink_uri(target)); }
    let blocked: const u8[:][12] = ["","javascript:alert(1)","file:///tmp/book","https://user:pass@example.org",
        "https://example.org\n","http://","mailto:","//example.org","https://example.org:70000","http://%40test",
        "http://[invalid]"," https://example.org"];
    for target in blocked { assert(!ooxml::hyperlink_uri(target)); }
    var link = ooxml::Hyperlink { external: false, .. };
    assert(ooxml::validate_hyperlink(link) == "use.office.hyperlink_location_invalid");
    link.target.append("'Data Set'!A1");
    link.has_display = true;
    assert(ooxml::validate_hyperlink(link) == "use.office.hyperlink_display_invalid");
    link.display.append("Item A");
    link.has_tooltip = true;
    link.tooltip.append("bad\ttext");
    assert(ooxml::validate_hyperlink(link) == "use.office.hyperlink_tooltip_invalid");
}

fn test_hyperlink_relationship_reuse_and_shared_owner_cleanup() {
    var book = opc::Book { .. };
    var bytes: u8[>..] = [];
    assert(markup::create_blank_xlsx(bytes) && opc::open(bytes[..],book));
    let owner = "xl/worksheets/sheet1.xml";
    let target = "https://example.org/?x=1&y=2";
    var id: u8[>..] = [];
    assert(ooxml::ensure_hyperlink_rel(book,owner,"","hyperlink",target,true,id) == "");
    assert(id[..] == "rId1");
    var repeat: u8[>..] = [];
    assert(ooxml::ensure_hyperlink_rel(book,owner,id[..],"hyperlink",target,true,repeat) == "");
    assert(repeat[..] == id[..]);
    let xml = str("<worksheet xmlns:x=\"",opc::R,"\"><drawing x:link=\"rId1\"/></worksheet>");
    assert(opc::set_part(book,owner,xml[..]));
    assert(ooxml::remove_hyperlink_rel(book,owner,id[..]) == "");
    var rel = ooxml::HyperlinkRel { .. };
    assert(ooxml::read_hyperlink_rel(book,owner,id[..],rel));
    assert(rel.kind[..] == "hyperlink" && rel.target[..] == target && rel.external);
    assert(opc::set_part(book,owner,"<worksheet/>"));
    assert(ooxml::remove_hyperlink_rel(book,owner,id[..]) == "");
    assert(!ooxml::read_hyperlink_rel(book,owner,id[..],rel));
    assert(ooxml::ensure_hyperlink_rel(book,"ppt/slides/slide1.xml","","slide","slide2.xml",false,id) == "");
    assert(ooxml::read_hyperlink_rel(book,"ppt/slides/slide1.xml",id[..],rel));
    assert(!rel.external && rel.kind[..] == "slide" && rel.target[..] == "slide2.xml");
}

fn test_hyperlink_namespace_reuse_and_collision() {
    var prefix: u8[>..] = [];
    var out: u8[>..] = [];
    assert(ooxml::hyperlink_namespace("<worksheet xmlns:r=\"urn:vendor\"/>","r",opc::R,prefix,out) == "");
    assert(prefix[..] == "r1" && find(out[..],"xmlns:r=\"urn:vendor\"") >= 0);
    var same: u8[>..] = [];
    assert(ooxml::hyperlink_namespace(out[..],"r",opc::R,prefix,same) == "");
    assert(prefix[..] == "r1" && same[..] == out[..]);
}
