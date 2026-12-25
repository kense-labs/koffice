// KGPUI Bundled Noto Font Asset Loader & Native Window Session Configuration.
// Encapsulates host font loading and window lifecycle inside Layer 3 (`kgpui`).
namespace kgpui_window;
import std;
import os;
import koffice_raster;

root struct FontBundle {
    latin_bytes: u8[>..] = [],
    latin_face: raster::TtfFace = raster::TtfFace { .. },
    cjk_loaded: bool = false,
    cjk_size_bytes: i64 = 0,
    arabic_face: raster::TtfFace = raster::TtfFace { .. },
    hebrew_face: raster::TtfFace = raster::TtfFace { .. },
}

// Load bundled Noto fonts from `<assets_dir>/fonts/` (with graceful fallback to cwd-relative path).
fn load_fonts(fb: FontBundle&, assets_dir: const u8[:]) -> bool {
    fb.latin_bytes.clear();
    fb.latin_face = raster::TtfFace { .. };
    fb.cjk_loaded = false;
    fb.cjk_size_bytes = 0;

    let base = if assets_dir.len > 0 { assets_dir } else { "assets/fonts" };
    let latin_p = str(base, "/noto-sans-regular.ttf");
    if read_file(latin_p[..], fb.latin_bytes) {
        fb.latin_face = raster::parse_ttf_face(fb.latin_bytes[..]);
    }
    let cjk_p = str(base, "/noto-sans-hans-regular.otf");
    var cjk_hdr: u8[>..] = [];
    if file_exists(cjk_p[..]) {
        fb.cjk_loaded = true;
    }
    var ar_bytes: u8[>..] = [];
    let ar_p = str(base, "/noto-naskh-arabic-regular.ttf");
    if read_file(ar_p[..], ar_bytes) {
        fb.arabic_face = raster::parse_ttf_face(ar_bytes[..]);
    }
    var he_bytes: u8[>..] = [];
    let he_p = str(base, "/noto-sans-hebrew-regular.ttf");
    if read_file(he_p[..], he_bytes) {
        fb.hebrew_face = raster::parse_ttf_face(he_bytes[..]);
    }
    return fb.latin_face.valid;
}

struct WindowConfig {
    title: u8[..128] = "KOffice",
    width: i64 = 1280,
    height: i64 = 800,
    theme_mode: i64 = 0,
    locale_zh: bool = true,
    headless: bool = true,
}
