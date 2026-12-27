import std;
import koffice_grapheme;

fn test_grapheme_clusters_and_utf16_offsets() {
    let g1, v1, w1 = grapheme::measure("Hello world");
    assert(g1 == 11 && v1 == 10 && w1 == 2);

    // CJK characters
    let g2, v2, w2 = grapheme::measure("你好世界");
    assert(g2 == 4 && v2 == 4 && w2 == 1);
    assert(grapheme::utf16_len("你好世界") == 4);
    assert(grapheme::utf16_to_byte_offset("你好世界", 2) == 6);

    // Supplementary plane emoji (2 UTF-16 code units, 4 UTF-8 bytes)
    let emoji = "A😀B";
    assert(grapheme::utf16_len(emoji) == 4);
    assert(grapheme::utf16_to_byte_offset(emoji, 0) == 0);
    assert(grapheme::utf16_to_byte_offset(emoji, 1) == 1);
    assert(grapheme::utf16_to_byte_offset(emoji, 2) == -1); // mid-surrogate rejected
    assert(grapheme::utf16_to_byte_offset(emoji, 3) == 5);
    assert(grapheme::utf16_to_byte_offset(emoji, 4) == 6);
}

fn test_offsets_and_measure_agree_on_clusters() {
    var stops: i64[>..] = [];
    let text = "中é👩🏽‍💻🇨🇳\r\n";
    grapheme::offsets(text, stops);
    let n, _, _ = grapheme::measure(text);
    assert(n == 5 && stops.len == 6);
    assert(stops[0] == 0 && stops[1] == 3 && stops[2] == 6);
    assert(stops[3] == 21 && stops[4] == 29 && stops[5] == text.len);
    grapheme::offsets("", stops);
    assert(stops.len == 1 && stops[0] == 0);
}
