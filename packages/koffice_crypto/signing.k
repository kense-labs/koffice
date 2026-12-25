// Pure-K RFC 8032 Ed25519 Digital Signatures & Signed Audit Receipts.
// Zero C dependencies, zero host I/O (Layer 1 Pure).
namespace kcrypto;
import std;
import crypto;
import crypto.ed25519;
import hex;
import json;

// Derive 32-byte Ed25519 public key (64 hex chars) from a 32-byte secret seed (64 hex chars).
fn ed25519_derive_pub_hex(seed_hex: const u8[:], pub_hex_out: u8[>..]&) -> bool {
    pub_hex_out.clear();
    var seed: u8[>..] = [];
    if !hex::decode(seed, trim(seed_hex)) || seed.len != 32 { return false; }
    var pub_b: u8[32] = [0; 32];
    let ok = ed25519::public_key(seed[..], pub_b[..]);
    secure_zero(seed[..]);
    if !ok { return false; }
    hex::encode(pub_hex_out, pub_b[..]);
    return true;
}

// Sign `msg` with a 64-hex-char Ed25519 seed, writing 128-hex-char signature and 64-hex-char public key.
fn ed25519_sign_hex(
    seed_hex: const u8[:],
    msg: const u8[:],
    sig_hex_out: u8[>..]&,
    pub_hex_out: u8[>..]&
) -> bool {
    sig_hex_out.clear();
    pub_hex_out.clear();
    var seed: u8[>..] = [];
    if !hex::decode(seed, trim(seed_hex)) || seed.len != 32 { return false; }
    var pub_b: u8[32] = [0; 32];
    var sig_b: u8[64] = [0; 64];
    let ok1 = ed25519::public_key(seed[..], pub_b[..]);
    let ok2 = ed25519::sign(seed[..], msg, sig_b[..]);
    secure_zero(seed[..]);
    if !ok1 || !ok2 { return false; }
    hex::encode(pub_hex_out, pub_b[..]);
    hex::encode(sig_hex_out, sig_b[..]);
    return true;
}

// Verify a 128-hex-char Ed25519 signature over `msg` against a 64-hex-char public key.
fn ed25519_verify_hex(pub_hex: const u8[:], msg: const u8[:], sig_hex: const u8[:]) -> bool {
    var pub_b: u8[>..] = [];
    var sig_b: u8[>..] = [];
    if !hex::decode(pub_b, trim(pub_hex)) || pub_b.len != 32 { return false; }
    if !hex::decode(sig_b, trim(sig_hex)) || sig_b.len != 64 { return false; }
    return ed25519::verify(pub_b[..], msg, sig_b[..]);
}

// Emit a canonical JSON audit signature receipt for any checkpoint, redaction, or release manifest.
fn sign_audit_receipt_json(
    seed_hex: const u8[:],
    artifact_name: const u8[:],
    payload: const u8[:],
    out_json: u8[>..]&
) -> bool {
    out_json.clear();
    var sig_hex: u8[>..] = [];
    var pub_hex: u8[>..] = [];
    if !ed25519_sign_hex(seed_hex, payload, sig_hex, pub_hex) { return false; }
    var st = crypto::sha256_init();
    crypto::sha256_update(st, payload);
    let dig = crypto::sha256_final(st);
    var sha_hex: u8[>..] = [];
    hex::encode(sha_hex, dig[..]);

    var art_j: u8[>..] = [];
    json::format_string(art_j, artifact_name);
    out_json.append("{\"algorithm\":\"ed25519\",\"artifact\":");
    out_json.append(art_j[..]);
    out_json.append(",\"bytes\":");
    format(out_json, payload.len);
    out_json.append(",\"sha256\":\"");
    out_json.append(sha_hex[..]);
    out_json.append("\",\"publicKeyHex\":\"");
    out_json.append(pub_hex[..]);
    out_json.append("\",\"signatureHex\":\"");
    out_json.append(sig_hex[..]);
    out_json.append("\"}");
    return true;
}
