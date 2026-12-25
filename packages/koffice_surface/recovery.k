// Crash-Safe Checksummed Write-Ahead Autosave Journal (.koffice-wal).
// Every journal record carries a SHA-256 integrity digest over its payload;
// crash recovery replays ONLY checksum-verified complete records (Z3-guarded)
// and safely discards any torn or corrupted tail bytes without losing prior commits.
namespace koffice_surface;
import std;
import os;
import crypto;
import hex;
import koffice_policy;

const WAL_MAGIC: const u8[:] = "KWAL1";

struct WalRecoveryResult {
    ok: bool = false,
    applied_records: i64 = 0,
    last_seq: i64 = 0,
    torn_tail_discarded: bool = false,
}

fn wal_sha256_hex(payload: const u8[:], out: u8[>..]&) {
    out.clear();
    var st = crypto::sha256_init();
    crypto::sha256_update(st, payload);
    let dig = crypto::sha256_final(st);
    hex::encode(out, dig[..]);
}

// Append one checksummed WAL record to `wal_path`.
// Record wire layout: "KWAL1\t<seq>\t<len>\t<sha256_hex>\n<payload_bytes>\n"
fn wal_append_record(wal_path: const u8[:], seq: i64, payload: const u8[:]) -> bool {
    if wal_path.len == 0 || seq < 1 { return false; }
    var existing: u8[>..] = [];
    let _ = os::read_file(wal_path, existing);

    var dig_hex: u8[>..] = [];
    wal_sha256_hex(payload, dig_hex);

    existing.append(WAL_MAGIC);
    existing.push('\t');
    format(existing, seq);
    existing.push('\t');
    format(existing, payload.len);
    existing.push('\t');
    existing.append(dig_hex[..]);
    existing.push('\n');
    existing.append(payload);
    existing.push('\n');
    return os::write_file(wal_path, existing[..]);
}

// Recover the latest intact payload from a .koffice-wal file.
// Verifies EVERY record's header, length, trailing newline, and SHA-256 digest;
// stops fail-closed at the first torn or corrupted record and returns the last valid state.
fn wal_recover_latest(wal_path: const u8[:], recovered_out: u8[>..]&) -> WalRecoveryResult {
    recovered_out.clear();
    var res = WalRecoveryResult { .. };
    var raw: u8[>..] = [];
    if !os::read_file(wal_path, raw) { return res; }
    if raw.len == 0 {
        res.ok = true;
        return res;
    }

    var pos: i64 = 0;
    var expected_hex: u8[>..] = [];
    while pos < raw.len {
        let nl = find(raw[pos..], "\n");
        if nl < 0 {
            res.torn_tail_discarded = true;
            break;
        }
        let hdr = raw[pos..pos + nl];
        // Parse: KWAL1 \t seq \t len \t sha256_hex
        let t1 = find(hdr, "\t");
        if t1 < 0 || hdr[..t1] != WAL_MAGIC {
            res.torn_tail_discarded = true;
            break;
        }
        let r1 = hdr[t1 + 1..];
        let t2 = find(r1, "\t");
        if t2 < 0 { res.torn_tail_discarded = true; break; }
        let seq, ok_seq = parse_int(r1[..t2]);

        let r2 = r1[t2 + 1..];
        let t3 = find(r2, "\t");
        if t3 < 0 { res.torn_tail_discarded = true; break; }
        let plen, ok_len = parse_int(r2[..t3]);
        let sha_field = r2[t3 + 1..];

        let body_start = pos + nl + 1;
        let complete = ok_seq && ok_len && seq > res.last_seq && plen >= 0
            && sha_field.len == 64 && body_start + plen + 1 <= raw.len && raw[body_start + plen] == '\n';
        if !complete {
            res.torn_tail_discarded = true;
            break;
        }

        let payload = raw[body_start..body_start + plen];
        wal_sha256_hex(payload, expected_hex);
        let checksum_ok = expected_hex[..] == sha_field;
        if !policy::wal_checksum_required(checksum_ok, complete) {
            res.torn_tail_discarded = true;
            break;
        }

        recovered_out.clear();
        recovered_out.append(payload);
        res.applied_records++;
        res.last_seq = seq;
        pos = body_start + plen + 1;
    }
    res.ok = res.applied_records > 0 || !res.torn_tail_discarded;
    return res;
}

// Truncate/checkpoint WAL cleanly once atomic document save has succeeded on disk.
fn wal_checkpoint_truncate(wal_path: const u8[:]) -> bool {
    if wal_path.len == 0 { return false; }
    let empty: u8[0] = [];
    return os::write_file(wal_path, empty[..]);
}
