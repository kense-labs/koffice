// OOXML inspection decodes XML separately from the bytes used for export and hashing.
namespace xml_dom;
import std;
import text.unicode;

fn xml_encoding(data: const u8[:], decoded: u8[>..]&) -> const u8[:] {
    decoded.clear();
    let le = data.len >= 2 && ((data[0] == 255 && data[1] == 254) || (data[0] == '<' && data[1] == 0));
    let be = data.len >= 2 && ((data[0] == 254 && data[1] == 255) || (data[0] == 0 && data[1] == '<'));
    if !le && !be {
        if !unicode::valid_utf8(data) { return ""; }
        let bom = data.len >= 3 && data[0] == 239 && data[1] == 187 && data[2] == 191;
        decoded.append(if bom { data[3..] } else { data });
        return "utf8";
    }
    if data.len % 2 != 0 { return ""; }
    var i = if data[0] >= 254 { 2 } else { 0 };
    let high = if le { 1 } else { 0 };
    var lead = 0;
    while i < data.len {
        var cp = (data[i+high] as i64)*256 + data[i+1-high];
        i += 2;
        if lead != 0 {
            if cp < 0xDC00 || cp > 0xDFFF { return ""; }
            cp = 0x10000 + (lead-0xD800)*1024 + cp-0xDC00;
            lead = 0;
        } else if cp >= 0xD800 && cp <= 0xDBFF {
            lead = cp;
            continue;
        } else if cp >= 0xDC00 && cp <= 0xDFFF { return ""; }
        push_utf8(decoded,cp);
    }
    if lead != 0 { return ""; }
    return if le { "utf16-little-endian" } else { "utf16-big-endian" };
}
