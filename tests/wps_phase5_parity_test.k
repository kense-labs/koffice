import std;
import koffice_raster;

fn test_ttf_ascii_fast_path_cache_parity() {
    var f = raster::TtfFace { valid: true, ascii_ready: true, .. };
    f.ascii_gid[65] = 36; // 'A'
    f.ascii_gid[90] = 61; // 'Z'
    let empty: u8[1] = [0];
    assert(raster::ttf_glyph_id(f, empty[..], 65) == 36);
    assert(raster::ttf_glyph_id(f, empty[..], 90) == 61);
    assert(raster::ttf_glyph_id(f, empty[..], 66) == 0);
}
