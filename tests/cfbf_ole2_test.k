import std;
import koffice_opc;

fn test_cfbf_multi_fat_roundtrip_and_encrypted_ooxml_streams() {
    // Build a multi-FAT CFBF file (> 64 KiB, requiring multiple FAT sectors!) with 3 streams
    var b = cfbf::StreamBuilder { .. };
    var big_stream: u8[>..] = [];
    for i in 90000 { big_stream.push(((i * 13 + 7) & 255) as! u8); }
    let info_xml = "<encryption xmlns=\"http://schemas.microsoft.com/office/2006/encryption\"/>";
    let empty_stream = "";

    assert(cfbf::builder_add(b, "EncryptionInfo", info_xml));
    assert(cfbf::builder_add(b, "EncryptedPackage", big_stream[..]));
    assert(cfbf::builder_add(b, "EmptyStream", empty_stream));

    var raw: u8[>..] = [];
    assert(cfbf::build(b, raw));
    // Must exceed single-FAT 128-sector limit (65,536 bytes)
    assert(raw.len > 90000);

    var doc = cfbf::CompoundFile { .. };
    assert(cfbf::open(raw[..], doc));
    assert(doc.major_version == 3 && doc.sector_size == 512);
    assert(doc.fat.len >= 256); // multi-FAT verified!

    var out_info: u8[>..] = [];
    assert(cfbf::read_stream(doc, "EncryptionInfo", out_info));
    assert(out_info[..] == info_xml);

    var out_big: u8[>..] = [];
    assert(cfbf::read_stream(doc, "EncryptedPackage", out_big));
    assert(out_big.len == big_stream.len && out_big[..] == big_stream[..]);

    var out_empty: u8[>..] = [];
    assert(cfbf::read_stream(doc, "EmptyStream", out_empty));
    assert(out_empty.len == 0);

    // Non-existent stream fails closed
    var missing: u8[>..] = [];
    assert(!cfbf::read_stream(doc, "NoSuchStream", missing));
}
