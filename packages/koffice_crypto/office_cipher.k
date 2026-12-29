// Pure-K FIPS 197 AES-256-CBC, ECMA-376 OOXML Agile Encryption, and ISO 32000-2 PDF AES-256.
// Layer 1 Pure (zero host I/O, zero external C crypto dependencies).
namespace kcrypto;
import std;
import crypto;
import crypto.aes256;
import koffice_policy;

const OOXML_SEGMENT_BYTES: i64 = 4096;
const OOXML_MIN_SPINS: i64 = 1000;
const OOXML_MAX_SPINS: i64 = 1000000;

// FIPS 197 Inverse S-Box for AES-256 block decryption.
const AES_INV_SBOX: const u8[256] = [
    0x52,0x09,0x6a,0xd5,0x30,0x36,0xa5,0x38,0xbf,0x40,0xa3,0x9e,0x81,0xf3,0xd7,0xfb,
    0x7c,0xe3,0x39,0x82,0x9b,0x2f,0xff,0x87,0x34,0x8e,0x43,0x44,0xc4,0xde,0xe9,0xcb,
    0x54,0x7b,0x94,0x32,0xa6,0xc2,0x23,0x3d,0xee,0x4c,0x95,0x0b,0x42,0xfa,0xc3,0x4e,
    0x08,0x2e,0xa1,0x66,0x28,0xd9,0x24,0xb2,0x76,0x5b,0xa2,0x49,0x6d,0x8b,0xd1,0x25,
    0x72,0xf8,0xf6,0x64,0x86,0x68,0x98,0x16,0xd4,0xa4,0x5c,0xcc,0x5d,0x65,0xb6,0x92,
    0x6c,0x70,0x48,0x50,0xfd,0xed,0xb9,0xda,0x5e,0x15,0x46,0x57,0xa7,0x8d,0x9d,0x84,
    0x90,0xd8,0xab,0x00,0x8c,0xbc,0xd3,0x0a,0xf7,0xe4,0x58,0x05,0xb8,0xb3,0x45,0x06,
    0xd0,0x2c,0x1e,0x8f,0xca,0x3f,0x0f,0x02,0xc1,0xaf,0xbd,0x03,0x01,0x13,0x8a,0x6b,
    0x3a,0x91,0x11,0x41,0x4f,0x67,0xdc,0xea,0x97,0xf2,0xcf,0xce,0xf0,0xb4,0xe6,0x73,
    0x96,0xac,0x74,0x22,0xe7,0xad,0x35,0x85,0xe2,0xf9,0x37,0xe8,0x1c,0x75,0xdf,0x6e,
    0x47,0xf1,0x1a,0x71,0x1d,0x29,0xc5,0x89,0x6f,0xb7,0x62,0x0e,0xaa,0x18,0xbe,0x1b,
    0xfc,0x56,0x3e,0x4b,0xc6,0xd2,0x79,0x20,0x9a,0xdb,0xc0,0xfe,0x78,0xcd,0x5a,0xf4,
    0x1f,0xdd,0xa8,0x33,0x88,0x07,0xc7,0x31,0xb1,0x12,0x10,0x59,0x27,0x80,0xec,0x5f,
    0x60,0x51,0x7f,0xa9,0x19,0xb5,0x4a,0x0d,0x2d,0xe5,0x7a,0x9f,0x93,0xc9,0x9c,0xef,
    0xa0,0xe0,0x3b,0x4d,0xae,0x2a,0xf5,0xb0,0xc8,0xeb,0xbb,0x3c,0x83,0x53,0x99,0x61,
    0x17,0x2b,0x04,0x7e,0xba,0x77,0xd6,0x26,0xe1,0x69,0x14,0x63,0x55,0x21,0x0c,0x7d
];

// Provably aligned PKCS#7 padding length for 16-byte AES blocks.
fn pkcs7_pad_len(plain_len: i64) -> i64
    requires non_neg: plain_len >= 0 && plain_len <= 1073741824
    ensures in_range: result >= 1 && result <= 16
    ensures block_aligned: (plain_len + result) % 16 == 0
{
    return 16 - (plain_len % 16);
}

// Provably bounded OOXML Agile KDF spin count guard (anti-DoS & anti-weak-KDF).
fn ooxml_spin_count_ok(spins: i64) -> bool
    ensures bounded: result == (spins >= 1000 && spins <= 1000000)
{
    return spins >= OOXML_MIN_SPINS && spins <= OOXML_MAX_SPINS;
}

// Provably bounded AES-CBC block alignment guard.
fn cbc_len_valid(len: i64) -> bool
    ensures valid: result == (len >= 16 && len <= 67108864 && (len % 16) == 0)
{
    return len >= 16 && len <= 67108864 && (len % 16) == 0;
}

// Constant-time GF(2^8) multiplication (AES irreducible polynomial 0x11B).
fn gf_mul(a_in: u8, b_in: u8) -> u8 {
    var a = a_in;
    var b = b_in;
    var p: u8 = 0;
    for _ in 8 {
        let mask: u8 = if (b & 1) != 0 { 0xFF } else { 0 };
        p ^= a & mask;
        a = crypto::aes_xtime(a);
        b = b >> 1;
    }
    return p;
}

// Constant-time Inverse S-Box lookup (scans all 256 entries without secret-dependent indexing).
fn aes_inv_sbox_ct(x: u8) -> u8 {
    var acc: u8 = 0;
    for i in 256 {
        let eq: u8 = if (i as! u8) == x { 0xFF } else { 0 };
        acc |= AES_INV_SBOX[i] & eq;
    }
    return acc;
}

// Constant-time 14-round AES-256 block decryption using an expanded 240-byte schedule.
fn aes256_decrypt_block_rk(rk: const u8[:], src: const u8[:], dst: u8[:]) {
    var s: u8[16] = [0; 16];
    for i in 16 { s[i] = src[i] ^ rk[224 + i]; }
    var t: u8[16] = [0; 16];
    var r: i64 = 13;
    while r >= 1 {
        // InvShiftRows + InvSubBytes
        t[0]  = aes_inv_sbox_ct(s[0]);  t[1]  = aes_inv_sbox_ct(s[13]);
        t[2]  = aes_inv_sbox_ct(s[10]); t[3]  = aes_inv_sbox_ct(s[7]);
        t[4]  = aes_inv_sbox_ct(s[4]);  t[5]  = aes_inv_sbox_ct(s[1]);
        t[6]  = aes_inv_sbox_ct(s[14]); t[7]  = aes_inv_sbox_ct(s[11]);
        t[8]  = aes_inv_sbox_ct(s[8]);  t[9]  = aes_inv_sbox_ct(s[5]);
        t[10] = aes_inv_sbox_ct(s[2]);  t[11] = aes_inv_sbox_ct(s[15]);
        t[12] = aes_inv_sbox_ct(s[12]); t[13] = aes_inv_sbox_ct(s[9]);
        t[14] = aes_inv_sbox_ct(s[6]);  t[15] = aes_inv_sbox_ct(s[3]);

        // AddRoundKey
        let off = r * 16;
        for i in 16 { t[i] ^= rk[off + i]; }

        // InvMixColumns
        for col in 4 {
            let i = col * 4;
            let a0 = t[i]; let a1 = t[i + 1]; let a2 = t[i + 2]; let a3 = t[i + 3];
            s[i]     = gf_mul(a0, 14) ^ gf_mul(a1, 11) ^ gf_mul(a2, 13) ^ gf_mul(a3, 9);
            s[i + 1] = gf_mul(a0, 9)  ^ gf_mul(a1, 14) ^ gf_mul(a2, 11) ^ gf_mul(a3, 13);
            s[i + 2] = gf_mul(a0, 13) ^ gf_mul(a1, 9)  ^ gf_mul(a2, 14) ^ gf_mul(a3, 11);
            s[i + 3] = gf_mul(a0, 11) ^ gf_mul(a1, 13) ^ gf_mul(a2, 9)  ^ gf_mul(a3, 14);
        }
        r--;
    }
    secure_zero(t[..]);
    // Final InvShiftRows + InvSubBytes + AddRoundKey(0)
    dst[0]  = aes_inv_sbox_ct(s[0])  ^ rk[0];
    dst[1]  = aes_inv_sbox_ct(s[13]) ^ rk[1];
    dst[2]  = aes_inv_sbox_ct(s[10]) ^ rk[2];
    dst[3]  = aes_inv_sbox_ct(s[7])  ^ rk[3];
    dst[4]  = aes_inv_sbox_ct(s[4])  ^ rk[4];
    dst[5]  = aes_inv_sbox_ct(s[1])  ^ rk[5];
    dst[6]  = aes_inv_sbox_ct(s[14]) ^ rk[6];
    dst[7]  = aes_inv_sbox_ct(s[11]) ^ rk[7];
    dst[8]  = aes_inv_sbox_ct(s[8])  ^ rk[8];
    dst[9]  = aes_inv_sbox_ct(s[5])  ^ rk[9];
    dst[10] = aes_inv_sbox_ct(s[2])  ^ rk[10];
    dst[11] = aes_inv_sbox_ct(s[15]) ^ rk[11];
    dst[12] = aes_inv_sbox_ct(s[12]) ^ rk[12];
    dst[13] = aes_inv_sbox_ct(s[9])  ^ rk[13];
    dst[14] = aes_inv_sbox_ct(s[6])  ^ rk[14];
    dst[15] = aes_inv_sbox_ct(s[3])  ^ rk[15];
    secure_zero(s[..]);
}

// AES-256-CBC encryption (optional PKCS#7 padding).
fn aes256_cbc_encrypt(
    key: const u8[:],
    iv: const u8[:],
    plain: const u8[:],
    pkcs7_pad: bool,
    out: u8[>..]&
) -> bool {
    out.clear();
    if key.len != 32 || iv.len != 16 || plain.len > 67108848 { return false; }
    if !pkcs7_pad && !cbc_len_valid(plain.len) { return false; }
    var rk: u8[240] = [0; 240];
    aes256::expand_key(key, rk[..]);
    var prev: u8[16] = [0; 16];
    for i in 16 { prev[i] = iv[i]; }
    var blk: u8[16] = [0; 16];
    var enc: u8[16] = [0; 16];

    var pos: i64 = 0;
    while pos + 16 <= plain.len {
        for i in 16 { blk[i] = plain[pos + i] ^ prev[i]; }
        aes256::encrypt_block_rk(rk[..], blk[..], enc[..]);
        out.append(enc[..]);
        for i in 16 { prev[i] = enc[i]; }
        pos += 16;
    }
    if pkcs7_pad {
        let pad_n = pkcs7_pad_len(plain.len);
        let rem = plain.len - pos;
        for i in rem { blk[i] = plain[pos + i] ^ prev[i]; }
        for i in rem..16 { blk[i] = (pad_n as! u8) ^ prev[i]; }
        aes256::encrypt_block_rk(rk[..], blk[..], enc[..]);
        out.append(enc[..]);
    }
    secure_zero(rk[..]);
    secure_zero(prev[..]);
    secure_zero(blk[..]);
    secure_zero(enc[..]);
    return true;
}

// AES-256-CBC decryption (fail-closed constant-time PKCS#7 unpadding).
fn aes256_cbc_decrypt(
    key: const u8[:],
    iv: const u8[:],
    cipher: const u8[:],
    pkcs7_unpad: bool,
    out: u8[>..]&
) -> bool {
    out.clear();
    if key.len != 32 || iv.len != 16 || !cbc_len_valid(cipher.len) { return false; }
    var rk: u8[240] = [0; 240];
    aes256::expand_key(key, rk[..]);
    var prev: u8[16] = [0; 16];
    for i in 16 { prev[i] = iv[i]; }
    var dec: u8[16] = [0; 16];

    var pos: i64 = 0;
    while pos < cipher.len {
        aes256_decrypt_block_rk(rk[..], cipher[pos..pos + 16], dec[..]);
        for i in 16 { out.push(dec[i] ^ prev[i]); }
        for i in 16 { prev[i] = cipher[pos + i]; }
        pos += 16;
    }
    secure_zero(rk[..]);
    secure_zero(prev[..]);
    secure_zero(dec[..]);

    if pkcs7_unpad {
        let pad_n: i64 = out[out.len - 1];
        var bad: u8 = if pad_n < 1 || pad_n > 16 || pad_n > out.len { 1 } else { 0 };
        let start = if pad_n >= 1 && pad_n <= 16 && pad_n <= out.len { out.len - pad_n } else { out.len - 1 };
        for i in 16 {
            let idx = out.len - 16 + i;
            if idx >= start {
                bad |= out[idx] ^ (pad_n as! u8);
            }
        }
        if bad != 0 {
            secure_zero(out[..]);
            out.clear();
            return false;
        }
        out.resize(out.len - pad_n, 0);
    }
    return true;
}

// --- ECMA-376 OOXML Agile Encryption (SHA-256 + AES-256-CBC) ---

// Convert UTF-8 ASCII/BMP password bytes to UTF-16LE bytes per ECMA-376 §2.3.4.11.
fn utf8_to_utf16le(src: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var i: i64 = 0;
    while i < src.len {
        let b0: i64 = src[i];
        var cp: i64 = 0;
        if b0 < 0x80 {
            cp = b0;
            i += 1;
        } else if (b0 & 0xE0) == 0xC0 && i + 1 < src.len {
            cp = ((b0 & 0x1F) << 6) | (src[i + 1] & 0x3F);
            i += 2;
        } else if (b0 & 0xF0) == 0xE0 && i + 2 < src.len {
            cp = ((b0 & 0x0F) << 12) | ((src[i + 1] & 0x3F) << 6) | (src[i + 2] & 0x3F);
            i += 3;
        } else if (b0 & 0xF8) == 0xF0 && i + 3 < src.len {
            cp = ((b0 & 0x07) << 18) | ((src[i + 1] & 0x3F) << 12) | ((src[i + 2] & 0x3F) << 6) | (src[i + 3] & 0x3F);
            i += 4;
        } else {
            return false;
        }
        if cp <= 0xFFFF {
            out.push((cp & 0xFF) as! u8);
            out.push(((cp >> 8) & 0xFF) as! u8);
        } else {
            let v = cp - 0x10000;
            let hi = 0xD800 + (v >> 10);
            let lo = 0xDC00 + (v & 0x3FF);
            out.push((hi & 0xFF) as! u8); out.push(((hi >> 8) & 0xFF) as! u8);
            out.push((lo & 0xFF) as! u8); out.push(((lo >> 8) & 0xFF) as! u8);
        }
    }
    return true;
}

// ECMA-376 §2.3.4.11: H_0 = SHA256(salt || UTF16LE(password)); H_i = SHA256(LE32(i) || H_{i-1}).
fn ooxml_agile_hash_password(password_utf8: const u8[:], salt: const u8[:], spins: i64, out_hash: u8[:]) -> bool {
    if salt.len < 16 || out_hash.len != 32 || !ooxml_spin_count_ok(spins) { return false; }
    var pw16: u8[>..] = [];
    if !utf8_to_utf16le(password_utf8, pw16) { return false; }
    var st = crypto::sha256_init();
    crypto::sha256_update(st, salt);
    crypto::sha256_update(st, pw16[..]);
    secure_zero(pw16[..]);
    var h = crypto::sha256_final(st);

    var ctr: u8[4] = [0; 4];
    for i in spins {
        ctr[0] = (i & 0xFF) as! u8;
        ctr[1] = ((i >> 8) & 0xFF) as! u8;
        ctr[2] = ((i >> 16) & 0xFF) as! u8;
        ctr[3] = ((i >> 24) & 0xFF) as! u8;
        var st_i = crypto::sha256_init();
        crypto::sha256_update(st_i, ctr[..]);
        crypto::sha256_update(st_i, h[..]);
        h = crypto::sha256_final(st_i);
    }
    for i in 32 { out_hash[i] = h[i]; }
    secure_zero(h[..]);
    return true;
}

// ECMA-376 §2.3.4.11: derive 32-byte encryption key from H_final and 8-byte blockKey.
fn ooxml_agile_derive_key(pw_hash: const u8[:], block_key: const u8[:], out_key: u8[:]) -> bool {
    if pw_hash.len != 32 || block_key.len != 8 || out_key.len != 32 { return false; }
    var st = crypto::sha256_init();
    crypto::sha256_update(st, pw_hash);
    crypto::sha256_update(st, block_key);
    let dig = crypto::sha256_final(st);
    for i in 32 { out_key[i] = dig[i]; }
    return true;
}

// ECMA-376 §2.3.4.15: encrypt a package payload in 4096-byte AES-256-CBC segments with per-segment IV.
fn ooxml_agile_encrypt_package(key: const u8[:], salt: const u8[:], plain: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    if key.len != 32 || salt.len < 16 || plain.len > 67108864 { return false; }
    // 8-byte little-endian uncompressed size prefix (ECMA-376 EncryptedPackage header)
    let sz: u64 = plain.len as u64;
    for b in 8 { out.push(((sz >> ((b * 8) as u64)) & 0xFF) as! u8); }

    var seg_idx: i64 = 0;
    var pos: i64 = 0;
    var ctr: u8[4] = [0; 4];
    var seg_buf: u8[>..] = [];
    var seg_ct: u8[>..] = [];
    while pos < plain.len {
        let take = min(OOXML_SEGMENT_BYTES, plain.len - pos);
        ctr[0] = (seg_idx & 0xFF) as! u8;
        ctr[1] = ((seg_idx >> 8) & 0xFF) as! u8;
        ctr[2] = ((seg_idx >> 16) & 0xFF) as! u8;
        ctr[3] = ((seg_idx >> 24) & 0xFF) as! u8;
        var st = crypto::sha256_init();
        crypto::sha256_update(st, salt);
        crypto::sha256_update(st, ctr[..]);
        let iv_dig = crypto::sha256_final(st);

        seg_buf.clear();
        seg_buf.append(plain[pos..pos + take]);
        let rem = seg_buf.len % 16;
        if rem != 0 {
            for _ in (16 - rem) { seg_buf.push(0); }
        }
        if !aes256_cbc_encrypt(key, iv_dig[0..16], seg_buf[..], false, seg_ct) {
            out.clear();
            return false;
        }
        out.append(seg_ct[..]);
        pos += take;
        seg_idx++;
    }
    return true;
}

// ECMA-376 §2.3.4.15: decrypt a segmented EncryptedPackage stream back to exact original length.
fn ooxml_agile_decrypt_package(key: const u8[:], salt: const u8[:], blob: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    if key.len != 32 || salt.len < 16 || blob.len < 8 { return false; }
    var orig_len: i64 = 0;
    for b in 8 { orig_len |= (blob[b] as i64) << (b * 8); }
    if orig_len < 0 || orig_len > 67108864 { return false; }
    let cipher = blob[8..];
    if orig_len == 0 { return cipher.len == 0; }
    if !cbc_len_valid(cipher.len) || cipher.len < orig_len { return false; }

    var seg_idx: i64 = 0;
    var pos: i64 = 0;
    var ctr: u8[4] = [0; 4];
    var seg_pt: u8[>..] = [];
    while pos < cipher.len {
        let take = min(OOXML_SEGMENT_BYTES, cipher.len - pos);
        if (take % 16) != 0 { out.clear(); return false; }
        ctr[0] = (seg_idx & 0xFF) as! u8;
        ctr[1] = ((seg_idx >> 8) & 0xFF) as! u8;
        ctr[2] = ((seg_idx >> 16) & 0xFF) as! u8;
        ctr[3] = ((seg_idx >> 24) & 0xFF) as! u8;
        var st = crypto::sha256_init();
        crypto::sha256_update(st, salt);
        crypto::sha256_update(st, ctr[..]);
        let iv_dig = crypto::sha256_final(st);

        if !aes256_cbc_decrypt(key, iv_dig[0..16], cipher[pos..pos + take], false, seg_pt) {
            out.clear();
            return false;
        }
        out.append(seg_pt[..]);
        pos += take;
        seg_idx++;
    }
    if out.len < orig_len { out.clear(); return false; }
    out.resize(orig_len, 0);
    return true;
}

// --- ISO 32000-2 §7.6.3 PDF AES-256-CBC Stream Encrypt / Decrypt ---

fn pdf_aes256_encrypt_stream(file_key: const u8[:], iv: const u8[:], plain: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    if file_key.len != 32 || iv.len != 16 { return false; }
    var ct: u8[>..] = [];
    if !aes256_cbc_encrypt(file_key, iv, plain, true, ct) { return false; }
    out.append(iv);
    out.append(ct[..]);
    return true;
}

fn pdf_aes256_decrypt_stream(file_key: const u8[:], blob: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    if file_key.len != 32 || blob.len < 32 { return false; }
    return aes256_cbc_decrypt(file_key, blob[0..16], blob[16..], true, out);
}
