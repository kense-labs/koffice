import std;
import koffice_crypto;

fn test_aes256_cbc_roundtrip_and_tamper_fail_closed() {
    var key: u8[32] = [0; 32];
    for i in 32 { key[i] = (i * 7 + 3) as! u8; }
    var iv: u8[16] = [0; 16];
    for i in 16 { iv[i] = (i * 11 + 5) as! u8; }

    let msg = "KOffice Enterprise Pure-K AES-256-CBC Payload 合同加密测试!";
    var ct: u8[>..] = [];
    assert(kcrypto::aes256_cbc_encrypt(key[..], iv[..], msg, true, ct));
    assert(ct.len % 16 == 0 && ct.len > msg.len);

    var pt: u8[>..] = [];
    assert(kcrypto::aes256_cbc_decrypt(key[..], iv[..], ct[..], true, pt));
    assert(pt[..] == msg);

    // Corrupting the final block must fail PKCS#7 check and emit empty plaintext
    ct[ct.len - 1] ^= 0x01;
    var bad: u8[>..] = [];
    assert(!kcrypto::aes256_cbc_decrypt(key[..], iv[..], ct[..], true, bad));
    assert(bad.len == 0);
}

fn test_ooxml_agile_multi_segment_and_pdf_stream() {
    var salt: u8[16] = [0; 16];
    for i in 16 { salt[i] = (0xA0 + i) as! u8; }
    var pw_hash: u8[32] = [0; 32];
    assert(kcrypto::ooxml_agile_hash_password("Secret#2026!", salt[..], 1000, pw_hash[..]));
    assert(!kcrypto::ooxml_agile_hash_password("Secret#2026!", salt[..], 10, pw_hash[..])); // weak spin rejected

    let block_key: u8[8] = [0x14, 0x6E, 0x0B, 0xE7, 0xAB, 0xAC, 0xD0, 0xD6];
    var enc_key: u8[32] = [0; 32];
    assert(kcrypto::ooxml_agile_derive_key(pw_hash[..], block_key[..], enc_key[..]));

    // Payload spanning 2.5 segments (> 4096 * 2 bytes) to exercise per-segment IV derivation
    var payload: u8[>..] = [];
    for i in 9123 { payload.push(((i * 31 + 17) & 255) as! u8); }

    var pkg: u8[>..] = [];
    assert(kcrypto::ooxml_agile_encrypt_package(enc_key[..], salt[..], payload[..], pkg));
    var dec: u8[>..] = [];
    assert(kcrypto::ooxml_agile_decrypt_package(enc_key[..], salt[..], pkg[..], dec));
    assert(dec.len == payload.len && dec[..] == payload[..]);

    // PDF AES-256 stream encrypt/decrypt roundtrip
    var iv: u8[16] = [0; 16];
    for i in 16 { iv[i] = (0x30 + i) as! u8; }
    let stream = "BT /F1 12 Tf 72 720 Td (Confidential PDF) Tj ET";
    var pdf_ct: u8[>..] = [];
    assert(kcrypto::pdf_aes256_encrypt_stream(enc_key[..], iv[..], stream, pdf_ct));
    var pdf_pt: u8[>..] = [];
    assert(kcrypto::pdf_aes256_decrypt_stream(enc_key[..], pdf_ct[..], pdf_pt));
    assert(pdf_pt[..] == stream);
}
