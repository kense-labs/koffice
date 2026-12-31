// Pure-K OpenDocument Format (ODT / ODS / ODP) safe detector and content extractor.
// Rejects encrypted archives, oversized inputs, and malformed XML fail-closed.
namespace odf;
import std;
import encoding.xml;
import koffice_xml;
import .container;

const ODF_UNKNOWN: i64 = 0;
const ODF_ODT: i64 = 1;
const ODF_ODS: i64 = 2;
const ODF_ODP: i64 = 3;

const MAX_ODF_BYTES: i64 = 8388608; // 8 MiB

const MIME_ODT: const u8[:] = "application/vnd.oasis.opendocument.text";
const MIME_ODS: const u8[:] = "application/vnd.oasis.opendocument.spreadsheet";
const MIME_ODP: const u8[:] = "application/vnd.oasis.opendocument.presentation";

fn detect_kind(raw: const u8[:]) -> i64 {
    if raw.len == 0 || raw.len > MAX_ODF_BYTES { return ODF_UNKNOWN; }
    var book = opc::Book { .. };
    if !opc::open_archive(raw, book, MAX_ODF_BYTES, opc::MAX_INFLATED) { return ODF_UNKNOWN; }
    let manifest = opc::read(book, "META-INF/manifest.xml");
    if manifest.len == 0 || !xml_dom::validate(manifest) { return ODF_UNKNOWN; }
    // Fail closed on ODF encryption metadata
    if find(manifest, "encryption-data") >= 0 { return ODF_UNKNOWN; }
    let mime = trim(opc::read(book, "mimetype"));
    if mime == MIME_ODT { return ODF_ODT; }
    if mime == MIME_ODS { return ODF_ODS; }
    if mime == MIME_ODP { return ODF_ODP; }
    return ODF_UNKNOWN;
}

// Extract newline-separated plain text blocks from ODT (paragraphs/headings),
// ODP (slide frames/paragraphs), or multi-sheet ODS (sheet names + cell text).
fn extract_text(raw: const u8[:], kind_out: i64&, out_text: u8[>..]&) -> bool {
    kind_out = detect_kind(raw);
    if kind_out == ODF_UNKNOWN { return false; }
    var book = opc::Book { .. };
    if !opc::open_archive(raw, book, MAX_ODF_BYTES, opc::MAX_INFLATED) { return false; }
    let src = opc::read(book, "content.xml");
    if src.len == 0 || src.len > MAX_ODF_BYTES || !xml_dom::validate(src) { return false; }

    out_text.clear();
    var parser = xml::parser_new(src);
    var in_text_block = false;
    var block_has_chars = false;
    var current: u8[>..] = [];
    loop {
        let tok = xml::next_token(parser);
        if tok.kind == xml::TOK_EOF { break; }
        if tok.kind == xml::TOK_START_ELEM {
            let tag = src[tok.name_start..tok.name_start + tok.name_len];
            let attrs = src[tok.data_start..tok.data_start + tok.data_len];
            if kind_out == ODF_ODS && tag == "table:table" {
                let sname = xml_dom::get_attr(attrs, "table:name");
                if sname.len > 0 {
                    if out_text.len > 0 { out_text.push('\n'); }
                    out_text.append("[");
                    out_text.append(sname[..]);
                    out_text.append("]");
                }
            } else if tag == "text:p" || tag == "text:h" {
                in_text_block = true;
                block_has_chars = false;
                current.clear();
            }
        } else if tok.kind == xml::TOK_SELF_CLOSE {
            let tag = src[tok.name_start..tok.name_start + tok.name_len];
            if in_text_block && tag == "text:s" {
                current.push(' ');
                block_has_chars = true;
            } else if in_text_block && tag == "text:tab" {
                current.push('\t');
                block_has_chars = true;
            }
        } else if tok.kind == xml::TOK_TEXT && in_text_block {
            let frag = src[tok.data_start..tok.data_start + tok.data_len];
            if frag.len > 0 {
                var decoded: u8[>..] = [];
                if !xml::unescape(frag, decoded) { return false; }
                current.append(decoded[..]);
                block_has_chars = true;
            }
        } else if tok.kind == xml::TOK_END_ELEM {
            let tag = src[tok.name_start..tok.name_start + tok.name_len];
            if in_text_block && (tag == "text:p" || tag == "text:h") {
                if block_has_chars && current.len > 0 {
                    if out_text.len > 0 { out_text.push('\n'); }
                    out_text.append(current[..]);
                }
                in_text_block = false;
                block_has_chars = false;
                current.clear();
            }
        }
    }
    return true;
}
