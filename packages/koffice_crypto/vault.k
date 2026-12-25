// Pure-K Enterprise Document Vault: FIPS 197 AES-256-GCM AEAD + Iterated HMAC-SHA256 / HKDF-SHA256 KDF.
// Zero C dependencies, zero host I/O (Layer 1 Pure), guarded by Z3-verified AEAD/KDF contracts.
//
// Binary Envelope Format ("KOFVLT01"):
//   [0..8)   Magic "KOFVLT01"
//   [8]      Version = 1
//   [9..13)  KDF iterations (u32 big-endian)
//   [13..29) Salt (16 bytes)
//   [29..41) GCM Nonce (12 bytes)
//   --- Entire 41-byte header above is authenticated as GCM AAD ---
//   [41..57) GCM Tag (16 bytes)
//   [57..)   AES-256-GCM Ciphertext (same length as plaintext)
namespace kcrypto;
import std;
import crypto;
import crypto.aes256;
import crypto.hkdf;
import koffice_policy;

const VAULT_MAGIC: const u8[:] = "KOFVLT01";
const VAULT_VERSION: u8 = 1;
const VAULT_HEADER_LEN: i64 = 41;
const VAULT_TAG_LEN: i64 = 16;
const VAULT_OVERHEAD: i64 = 57; // 41 header + 16 tag
const VAULT_DEFAULT_ITERS: i64 = 4096;

// Derive a 32-byte AES-256 key from `password` and 16-byte `salt` using iterated HMAC-SHA256 + HKDF-SHA256.
fn derive_vault_key(password: const u8[:], salt: const u8[:], iters: i64, key_out: u8[:]) -> bool {
    if password.len == 0 || salt.len != 16 || key_out.len != 32 { return false; }
    if !policy::kdf_iterations_safe(iters) { return false; }
    // PBKDF2-HMAC-SHA256 single-block derivation (DK = U1 ^ U2 ^ ... ^ Uc)
    var msg: u8[20] = [0; 20];
    for i in 16 { msg[i] = salt[i]; }
    msg[19] = 1; // block index 1 (big-endian u32)
    var u = crypto::hmac_sha256(password, msg[..]);
    var dk: u8[32] = [0; 32];
    for i in 32 { dk[i] = u[i]; }
    for _ in 1..iters {
        u = crypto::hmac_sha256(password, u[..]);
        for i in 32 { dk[i] ^= u[i]; }
    }
    var expanded: u8[>..] = [];
    if !hkdf::derive_sha256(salt, dk[..], "koffice-vault-v1-aes256gcm", 32, expanded) || expanded.len != 32 {
        secure_zero(dk[..]);
        return false;
    }
    for i in 32 { key_out[i] = expanded[i]; }
    secure_zero(dk[..]);
    secure_zero(expanded[..]);
    return true;
}

// Seal `plaintext` into an authenticated KOFVLT01 AES-256-GCM vault envelope.
// Header (magic, version, iters, salt, nonce) is cryptographically bound via GCM AAD.
fn vault_seal(
    plaintext: const u8[:],
    password: const u8[:],
    salt: const u8[:],
    nonce: const u8[:],
    iters: i64,
    out: u8[>..]&
) -> bool {
    out.clear();
    if password.len == 0 || salt.len != 16 { return false; }
    if !policy::aead_nonce_len_ok(nonce.len) || !policy::kdf_iterations_safe(iters) { return false; }

    var key: u8[32] = [0; 32];
    if !derive_vault_key(password, salt, iters, key[..]) { return false; }

    // Build 41-byte authenticated header (AAD)
    out.append(VAULT_MAGIC);
    out.push(VAULT_VERSION);
    out.push(((iters >> 24) & 0xFF) as! u8);
    out.push(((iters >> 16) & 0xFF) as! u8);
    out.push(((iters >> 8) & 0xFF) as! u8);
    out.push((iters & 0xFF) as! u8);
    out.append(salt);
    out.append(nonce);

    var aad: u8[41] = [0; 41];
    for i in 41 { aad[i] = out[i]; }

    var ct: u8[>..] = [];
    var tag: u8[16] = [0; 16];
    if !policy::aead_tag_len_ok(tag.len) {
        secure_zero(key[..]);
        out.clear();
        return false;
    }
    let ok = aes256::gcm_seal(key[..], nonce, aad[..], plaintext, ct, tag[..]);
    secure_zero(key[..]);
    if !ok {
        out.clear();
        return false;
    }
    out.append(tag[..]);
    out.append(ct[..]);
    return true;
}

// Open & authenticate a KOFVLT01 AES-256-GCM vault envelope.
// Fail-closed: verifies magic, version, KDF bounds, AAD, and constant-time 128-bit GCM tag
// BEFORE emitting any plaintext; leaves `plaintext_out` empty on any tamper or wrong password.
fn vault_open(blob: const u8[:], password: const u8[:], plaintext_out: u8[>..]&) -> bool {
    plaintext_out.clear();
    if blob.len < VAULT_OVERHEAD || password.len == 0 { return false; }
    if blob[0..8] != VAULT_MAGIC || blob[8] != VAULT_VERSION { return false; }
    let iters: i64 = ((blob[9] as i64) << 24)
        | ((blob[10] as i64) << 16)
        | ((blob[11] as i64) << 8)
        | blob[12];
    if !policy::kdf_iterations_safe(iters) { return false; }

    let aad = blob[0..41];
    let salt = blob[13..29];
    let nonce = blob[29..41];
    let tag = blob[41..57];
    let ct = blob[57..];
    if !policy::aead_nonce_len_ok(nonce.len) || !policy::aead_tag_len_ok(tag.len) { return false; }

    var key: u8[32] = [0; 32];
    if !derive_vault_key(password, salt, iters, key[..]) { return false; }
    let ok = aes256::gcm_open(key[..], nonce, aad, ct, tag, plaintext_out);
    secure_zero(key[..]);
    if !ok { plaintext_out.clear(); return false; }
    return true;
}

// Deterministically derive a fresh 16-byte salt + 12-byte nonce from caller entropy + payload hash
// (for reproducible testing or CLI use when combining host randomness with payload uniqueness).
fn derive_salt_nonce(entropy: const u8[:], payload: const u8[:], salt_out: u8[:], nonce_out: u8[:]) -> bool {
    if salt_out.len != 16 || nonce_out.len != 12 { return false; }
    var st = crypto::sha256_init();
    crypto::sha256_update(st, "koffice-salt-nonce-v1");
    crypto::sha256_update(st, entropy);
    crypto::sha256_update(st, payload);
    let dig = crypto::sha256_final(st);
    for i in 16 { salt_out[i] = dig[i]; }
    for i in 12 { nonce_out[i] = dig[16 + i]; }
    return true;
}
