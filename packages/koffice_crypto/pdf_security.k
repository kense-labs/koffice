// Pure-K PDF /Encrypt Dictionary & ISO 32000-1 Table 22 Permission Enforcement.
// Zero host I/O (Layer 1 Pure), guarded by Z3-verified `policy::pdf_perm_allows_op`.
namespace kcrypto;
import std;
import koffice_policy;

// Standard ISO 32000-1 Table 22 permission bitmasks (1-based bit positions -> 0-based bit flags)
const PDF_PERM_PRINT: i64 = 4;       // bit 3 (0x0004)
const PDF_PERM_MODIFY: i64 = 8;      // bit 4 (0x0008)
const PDF_PERM_COPY: i64 = 16;       // bit 5 (0x0010)
const PDF_PERM_ANNOTATE: i64 = 32;   // bit 6 (0x0020)
const PDF_PERM_FILL_FORMS: i64 = 256; // bit 9 (0x0100)
const PDF_PERM_ASSEMBLE: i64 = 1024;  // bit 11 (0x0400)

struct PdfSecurityInfo {
    encrypted: bool = false,
    version_v: i64 = 0,
    revision_r: i64 = 0,
    perm_p: i64 = -1,
    owner_unlocked: bool = false,
}

fn parse_pdf_int_after(seg: const u8[:], key: const u8[:]) -> i64, bool {
    let p = find(seg, key);
    if p < 0 { return 0, false; }
    var i = p + key.len;
    while i < seg.len && (seg[i] == ' ' || seg[i] == '\t' || seg[i] == '\r' || seg[i] == '\n') { i++; }
    let s = i;
    if i < seg.len && (seg[i] == '-' || seg[i] == '+') { i++; }
    while i < seg.len && seg[i] >= '0' && seg[i] <= '9' { i++; }
    if i <= s { return 0, false; }
    return parse_int(seg[s..i]);
}

// Inspect raw PDF bytes for a `/Encrypt` dictionary and extract `/V`, `/R`, and `/P` permissions.
fn pdf_inspect_security(raw: const u8[:], info: PdfSecurityInfo&) -> bool {
    info = PdfSecurityInfo { .. };
    if find(raw, "/Encrypt") < 0 {
        return true; // Unencrypted PDF
    }
    info.encrypted = true;
    // Locate the Encrypt dictionary containing /Filter /Standard or /V and /P
    var search_from = 0;
    let std_pos = find(raw, "/Standard");
    if std_pos >= 0 {
        search_from = max(0, std_pos - 128);
    } else {
        search_from = max(0, find(raw, "/Encrypt"));
    }
    let seg_end = min(raw.len, search_from + 512);
    let seg = raw[search_from..seg_end];

    let v, okv = parse_pdf_int_after(seg, "/V");
    if okv { info.version_v = v; }
    let r, okr = parse_pdf_int_after(seg, "/R");
    if okr { info.revision_r = r; }
    let p, okp = parse_pdf_int_after(seg, "/P");
    if okp { info.perm_p = p; }
    else { info.perm_p = 0; } // Fail-closed: encrypted PDF with missing /P denies restricted ops
    return true;
}

// Check whether a specific ISO 32000-1 permission flag is allowed under Z3-verified policy.
fn pdf_allow_operation(info: const PdfSecurityInfo&, req_flag: i64) -> bool {
    let granted = (info.perm_p & req_flag) == req_flag;
    return policy::pdf_perm_allows_op(info.encrypted, granted, info.owner_unlocked);
}
