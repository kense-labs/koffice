import std;
import koffice_crypto;
import koffice_opc;

fn test_ga_vault_empty_plaintext_roundtrip() {
    var salt: u8[16] = [1; 16];
    var nonce: u8[12] = [2; 12];
    var vault: u8[>..] = [];
    let empty: u8[0] = [];
    assert(kcrypto::vault_seal(empty[..], "pass-1234", salt[..], nonce[..], 1000, vault));
    assert(vault.len == kcrypto::VAULT_OVERHEAD);
    var out: u8[>..] = [];
    assert(kcrypto::vault_open(vault[..], "pass-1234", out));
    assert(out.len == 0);
}

fn test_ga_vault_16k_binary_opc_payload_roundtrip() {
    var docx: u8[>..] = [];
    assert(markup::create_blank_docx(docx, "Secret Enterprise GA Document"));
    var payload: u8[>..] = [];
    for _ in 10 { payload.append(docx[..]); }
    var salt: u8[16] = [0; 16];
    var nonce: u8[12] = [0; 12];
    assert(kcrypto::derive_salt_nonce("16k-test", payload[..], salt[..], nonce[..]));
    var vault: u8[>..] = [];
    assert(kcrypto::vault_seal(payload[..], "enterprise-key", salt[..], nonce[..], 1024, vault));
    var out: u8[>..] = [];
    assert(kcrypto::vault_open(vault[..], "enterprise-key", out));
    assert(out[..] == payload[..]);
}

fn test_ga_vault_rejects_bad_magic_and_version() {
    var salt: u8[16] = [3; 16];
    var nonce: u8[12] = [4; 12];
    var vault: u8[>..] = [];
    assert(kcrypto::vault_seal("data", "pw", salt[..], nonce[..], 1000, vault));
    var v1: u8[>..] = []; v1.append(vault[..]); v1[0] = 'X';
    var v2: u8[>..] = []; v2.append(vault[..]); v2[8] = 2;
    var out: u8[>..] = [];
    assert(!kcrypto::vault_open(v1[..], "pw", out));
    assert(!kcrypto::vault_open(v2[..], "pw", out));
}

fn test_ga_vault_rejects_tampered_gcm_tag_and_truncated_blob() {
    var salt: u8[16] = [5; 16];
    var nonce: u8[12] = [6; 12];
    var vault: u8[>..] = [];
    assert(kcrypto::vault_seal("sensitive", "pw", salt[..], nonce[..], 1000, vault));
    var bad_tag: u8[>..] = []; bad_tag.append(vault[..]);
    bad_tag[45] ^= 0xFF;
    var out: u8[>..] = [];
    assert(!kcrypto::vault_open(bad_tag[..], "pw", out));
    assert(!kcrypto::vault_open(vault[..40], "pw", out));
}

fn test_ga_vault_rejects_invalid_kdf_iterations_and_nonce_len() {
    var salt: u8[16] = [7; 16];
    var nonce: u8[12] = [8; 12];
    var short_nonce: u8[8] = [8; 8];
    var vault: u8[>..] = [];
    assert(!kcrypto::vault_seal("x", "pw", salt[..], nonce[..], 999, vault));
    assert(!kcrypto::vault_seal("x", "pw", salt[..], nonce[..], 1000001, vault));
    assert(!kcrypto::vault_seal("x", "pw", salt[..], short_nonce[..], 1000, vault));
    assert(!kcrypto::vault_seal("x", "", salt[..], nonce[..], 1000, vault));
}

fn test_ga_ed25519_rfc8032_vector2_empty_and_1byte() {
    // RFC 8032 §7.1 Test Vector 1 (empty message)
    let seed1 = "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60";
    var pub1: u8[>..] = [];
    var sig1: u8[>..] = [];
    let empty: u8[0] = [];
    assert(kcrypto::ed25519_sign_hex(seed1, empty[..], sig1, pub1));
    assert(sig1[..] == "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b");
    assert(kcrypto::ed25519_verify_hex(pub1[..], empty[..], sig1[..]));
}

fn test_ga_ed25519_rfc8032_vector2_public_key_and_sig() {
    // RFC 8032 §7.1 Test Vector 2 (1-byte message 0x72)
    let seed2 = "4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb";
    let msg2: u8[1] = [0x72];
    var pub2: u8[>..] = [];
    var sig2: u8[>..] = [];
    assert(kcrypto::ed25519_sign_hex(seed2, msg2[..], sig2, pub2));
    assert(pub2[..] == "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c");
    assert(sig2[..] == "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00");
    assert(kcrypto::ed25519_verify_hex(pub2[..], msg2[..], sig2[..]));
}

fn test_ga_ed25519_rejects_malformed_hex_lengths() {
    var out: u8[>..] = [];
    assert(!kcrypto::ed25519_derive_pub_hex("deadbeef", out));
    assert(!kcrypto::ed25519_verify_hex("abcd", "msg", "1234"));
}

fn test_ga_pdf_security_missing_p_fails_closed() {
    var info = kcrypto::PdfSecurityInfo { .. };
    let enc = "%PDF-1.6\n2 0 obj << /Filter /Standard /V 4 /R 4 >> endobj\ntrailer << /Encrypt 2 0 R >>\n%%EOF";
    assert(kcrypto::pdf_inspect_security(enc, info));
    assert(info.encrypted && info.perm_p == 0);
    assert(!kcrypto::pdf_allow_operation(info, kcrypto::PDF_PERM_PRINT));
    assert(!kcrypto::pdf_allow_operation(info, kcrypto::PDF_PERM_COPY));
    assert(!kcrypto::pdf_allow_operation(info, kcrypto::PDF_PERM_ANNOTATE));
}

fn test_ga_pdf_security_granular_perm_bits() {
    var info = kcrypto::PdfSecurityInfo { .. };
    // Allow PRINT(4) + COPY(16) + FILL_FORMS(256) = 276; deny MODIFY(8), ANNOTATE(32), ASSEMBLE(1024)
    let enc = "%PDF-1.7\n3 0 obj << /Filter /Standard /V 4 /R 4 /P 276 >> endobj\ntrailer << /Encrypt 3 0 R >>\n%%EOF";
    assert(kcrypto::pdf_inspect_security(enc, info));
    assert(kcrypto::pdf_allow_operation(info, kcrypto::PDF_PERM_PRINT));
    assert(kcrypto::pdf_allow_operation(info, kcrypto::PDF_PERM_COPY));
    assert(kcrypto::pdf_allow_operation(info, kcrypto::PDF_PERM_FILL_FORMS));
    assert(!kcrypto::pdf_allow_operation(info, kcrypto::PDF_PERM_MODIFY));
    assert(!kcrypto::pdf_allow_operation(info, kcrypto::PDF_PERM_ANNOTATE));
    assert(!kcrypto::pdf_allow_operation(info, kcrypto::PDF_PERM_ASSEMBLE));
}

fn test_ga_derive_salt_nonce_uniqueness() {
    var s1: u8[16] = [0; 16]; var n1: u8[12] = [0; 12];
    var s2: u8[16] = [0; 16]; var n2: u8[12] = [0; 12];
    assert(kcrypto::derive_salt_nonce("e1", "payloadA", s1[..], n1[..]));
    assert(kcrypto::derive_salt_nonce("e1", "payloadB", s2[..], n2[..]));
    assert(s1[..] != s2[..] && n1[..] != n2[..]);
}
