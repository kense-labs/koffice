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
