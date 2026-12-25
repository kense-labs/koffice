import std;
import koffice_crypto;

fn test_aes256_gcm_vault_roundtrip_tamper_and_wrong_password() {
    let pt = "KOffice Enterprise GA Confidential Financial Workbook Payload 2026!";
    let pw = "Correct-Horse-Battery-Staple-2026!";
    var salt: u8[16] = [0; 16];
    var nonce: u8[12] = [0; 12];
    assert(kcrypto::derive_salt_nonce("unit-test-entropy", pt, salt[..], nonce[..]));

    // 1. Seal with FIPS 197 AES-256-GCM + iterated HMAC-SHA256/HKDF
    var vault: u8[>..] = [];
    assert(kcrypto::vault_seal(pt, pw, salt[..], nonce[..], 2048, vault));
    assert(vault.len == pt.len + kcrypto::VAULT_OVERHEAD);
    assert(vault[0..8] == "KOFVLT01");

    // 2. Open with correct password succeeds cleanly
    var out: u8[>..] = [];
    assert(kcrypto::vault_open(vault[..], pw, out));
    assert(out[..] == pt);

    // 3. Wrong password MUST fail closed and emit zero plaintext bytes!
    assert(!kcrypto::vault_open(vault[..], "Wrong-Password", out));
    assert(out.len == 0);

    // 4. Single-bit tamper in ciphertext MUST fail closed!
    var bad_ct: u8[>..] = [];
    bad_ct.append(vault[..]);
    bad_ct[bad_ct.len - 1] ^= 0x01;
    assert(!kcrypto::vault_open(bad_ct[..], pw, out));
    assert(out.len == 0);

    // 5. Single-bit tamper in header AAD (salt/iterations) MUST fail closed!
    var bad_aad: u8[>..] = [];
    bad_aad.append(vault[..]);
    bad_aad[15] ^= 0x80;
    assert(!kcrypto::vault_open(bad_aad[..], pw, out));
    assert(out.len == 0);

    // 6. Sub-floor KDF iterations (< 1000) MUST be rejected by Z3 policy guard!
    assert(!kcrypto::vault_seal(pt, pw, salt[..], nonce[..], 100, vault));
}

fn test_ed25519_signing_verification_and_audit_receipt() {
    // RFC 8032 Section 7.1 Test Vector 1 seed (32 bytes = 64 hex chars)
    let seed_hex = "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60";
    let msg = "KOffice Enterprise GA Checkpoint Manifest v1";

    var pub_hex: u8[>..] = [];
    var sig_hex: u8[>..] = [];
    assert(kcrypto::ed25519_sign_hex(seed_hex, msg, sig_hex, pub_hex));
    // Verify canonical RFC 8032 public key derivation!
    assert(pub_hex[..] == "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a");
    assert(sig_hex.len == 128);

    // Valid signature verifies
    assert(kcrypto::ed25519_verify_hex(pub_hex[..], msg, sig_hex[..]));
    // Tampered message MUST fail verification
    assert(!kcrypto::ed25519_verify_hex(pub_hex[..], "KOffice Enterprise GA Checkpoint Manifest v2", sig_hex[..]));
    // Tampered signature MUST fail verification
    var bad_sig: u8[>..] = [];
    bad_sig.append(sig_hex[..]);
    bad_sig[0] = if bad_sig[0] == '0' { '1' } else { '0' };
    assert(!kcrypto::ed25519_verify_hex(pub_hex[..], msg, bad_sig[..]));

    // Signed JSON audit receipt embeds algorithm, sha256, publicKeyHex, and signatureHex
    var receipt: u8[>..] = [];
    assert(kcrypto::sign_audit_receipt_json(seed_hex, "release-manifest.json", msg, receipt));
    assert(find(receipt[..], "\"algorithm\":\"ed25519\"") >= 0);
    assert(find(receipt[..], pub_hex[..]) >= 0);
    assert(find(receipt[..], sig_hex[..]) >= 0);
}

fn test_pdf_encrypt_dictionary_permission_enforcement() {
    // 1. Unencrypted PDF allows all operations
    var info = kcrypto::PdfSecurityInfo { .. };
    assert(kcrypto::pdf_inspect_security("%PDF-1.4\n1 0 obj << /Type /Catalog >> endobj\n%%EOF", info));
    assert(!info.encrypted);
    assert(kcrypto::pdf_allow_operation(info, kcrypto::PDF_PERM_PRINT));
    assert(kcrypto::pdf_allow_operation(info, kcrypto::PDF_PERM_MODIFY));
    assert(kcrypto::pdf_allow_operation(info, kcrypto::PDF_PERM_COPY));

    // 2. Encrypted PDF with /P -3900 (allows print bit 4, denies modify bit 8 & copy bit 16: -3900 = ...00100 in low bits -> bit 2 set = 4!)
    // -3900 & 4 == 4 (print allowed), -3900 & 8 == 0 (modify denied), -3900 & 16 == 0 (copy denied)
    let enc_pdf = "%PDF-1.5\n5 0 obj << /Filter /Standard /V 4 /R 4 /P -3900 >> endobj\ntrailer << /Encrypt 5 0 R >>\n%%EOF";
    assert(kcrypto::pdf_inspect_security(enc_pdf, info));
    assert(info.encrypted && info.version_v == 4 && info.revision_r == 4 && info.perm_p == -3900);
    assert(kcrypto::pdf_allow_operation(info, kcrypto::PDF_PERM_PRINT));
    assert(!kcrypto::pdf_allow_operation(info, kcrypto::PDF_PERM_MODIFY));
    assert(!kcrypto::pdf_allow_operation(info, kcrypto::PDF_PERM_COPY));

    // 3. Owner unlock overrides restrictions cleanly
    info.owner_unlocked = true;
    assert(kcrypto::pdf_allow_operation(info, kcrypto::PDF_PERM_MODIFY));
}
