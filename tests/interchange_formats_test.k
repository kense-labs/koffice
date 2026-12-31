import std;
import koffice_opc;

fn make_odf_zip(mime: const u8[:], manifest: const u8[:], content: const u8[:], out: u8[>..]&) {
    var book = opc::Book { .. };
    assert(opc::set_part(book, "mimetype", mime));
    assert(opc::set_part(book, "META-INF/manifest.xml", manifest));
    assert(opc::set_part(book, "content.xml", content));
    assert(opc::save_book(book, out));
}

fn test_odf_odt_ods_odp_and_encrypted_rejection() {
    let manifest = "<?xml version=\"1.0\"?><manifest:manifest xmlns:manifest=\"urn:oasis:names:tc:opendocument:xmlns:manifest:1.0\"/>";
    let enc_manifest = "<?xml version=\"1.0\"?><manifest:manifest><manifest:encryption-data/></manifest:manifest>";

    // ODT
    var odt_bytes: u8[>..] = [];
    make_odf_zip(odf::MIME_ODT, manifest,
        "<?xml version=\"1.0\"?><office:document-content><office:body><office:text><text:h>标题一</text:h><text:p>正文内容<text:s/>段落</text:p></office:text></office:body></office:document-content>",
        odt_bytes);
    var kind: i64 = 0;
    var text: u8[>..] = [];
    assert(odf::extract_text(odt_bytes[..], kind, text));
    assert(kind == odf::ODF_ODT);
    assert(text[..] == "标题一\n正文内容 段落");

    // Multi-sheet ODS
    var ods_bytes: u8[>..] = [];
    make_odf_zip(odf::MIME_ODS, manifest,
        "<?xml version=\"1.0\"?><office:document-content><office:body><office:spreadsheet><table:table table:name=\"收入\"><table:table-row><table:table-cell><text:p>120</text:p></table:table-cell></table:table-row></table:table><table:table table:name=\"成本\"><table:table-row><table:table-cell><text:p>80</text:p></table:table-cell></table:table-row></table:table></office:spreadsheet></office:body></office:document-content>",
        ods_bytes);
    assert(odf::extract_text(ods_bytes[..], kind, text));
    assert(kind == odf::ODF_ODS);
    assert(text[..] == "[收入]\n120\n[成本]\n80");

    // ODP
    var odp_bytes: u8[>..] = [];
    make_odf_zip(odf::MIME_ODP, manifest,
        "<?xml version=\"1.0\"?><office:document-content><office:body><office:presentation><draw:page><draw:frame><text:p>演示封面</text:p></draw:frame></draw:page></office:presentation></office:body></office:document-content>",
        odp_bytes);
    assert(odf::extract_text(odp_bytes[..], kind, text));
    assert(kind == odf::ODF_ODP);
    assert(text[..] == "演示封面");

    // Encrypted ODF rejected fail-closed
    var enc_odt: u8[>..] = [];
    make_odf_zip(odf::MIME_ODT, enc_manifest, "<office:document-content/>", enc_odt);
    assert(odf::detect_kind(enc_odt[..]) == odf::ODF_UNKNOWN);
    assert(!odf::extract_text(enc_odt[..], kind, text));
}

fn test_rtf_unicode_and_malformed_rejection() {
    let sample = "{\\rtf1\\ansi{\\fonttbl{\\f0 Arial;}}\\uc1\\b Hello \\u20013?\\u25991?\\par Line 2\\tab OK}";
    var out: u8[>..] = [];
    assert(rtf::is_rtf(sample));
    assert(rtf::extract_text(sample, out));
    assert(out[..] == "Hello 中文\nLine 2\tOK");

    // Unbalanced braces rejected fail-closed
    assert(!rtf::extract_text("{\\rtf1 unclosed", out));
    assert(!rtf::extract_text("plain text", out));
}

fn test_legacy_cfbf_and_biff8_sst_rk() {
    // Build synthetic CFBF for .doc with VBA macro flag
    var b = cfbf::StreamBuilder { .. };
    assert(cfbf::builder_add(b, "WordDocument", "DOCDATA"));
    assert(cfbf::builder_add(b, "Macros", "VBASTUB"));
    var doc_raw: u8[>..] = [];
    assert(cfbf::build(b, doc_raw));
    var info = legacy::LegacyInfo { .. };
    assert(legacy::inspect_cfbf(doc_raw[..], info));
    assert(info.kind == legacy::KIND_DOC && info.has_macros && !info.encrypted);

    // Build synthetic encrypted CFBF
    var be = cfbf::StreamBuilder { .. };
    assert(cfbf::builder_add(be, "EncryptionInfo", "ENC"));
    assert(cfbf::builder_add(be, "EncryptedPackage", "PKG"));
    var enc_raw: u8[>..] = [];
    assert(cfbf::build(be, enc_raw));
    assert(legacy::inspect_cfbf(enc_raw[..], info));
    assert(info.kind == legacy::KIND_ENCRYPTED && info.encrypted);

    // BIFF8 RK decoding: integer 42 -> (42 << 2) | 2 = 170; 42 / 100 -> 171
    assert(legacy::decode_biff8_rk(170) == 42.0);
    assert(legacy::decode_biff8_rk(171) == 0.42);

    // BIFF8 SST decoding: 2 strings ("AB" compressed + "中" UTF-16LE 0x4E2D)
    var sst: u8[>..] = [
        2, 0, 0, 0,       // total = 2
        2, 0, 0, 0,       // unique = 2
        2, 0, 0, 65, 66,  // len=2, flags=0 (Latin-1), "AB"
        1, 0, 1, 0x2D, 0x4E, // len=1, flags=1 (UTF-16LE), U+4E2D '中'
    ];
    var cnt: i64 = 0;
    var lines: u8[>..] = [];
    assert(legacy::decode_biff8_sst_record(sst[..], cnt, lines));
    assert(cnt == 2 && lines[..] == "AB\n中");
}
