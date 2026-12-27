// KGPUI Bundled Noto Font Asset Loader & Native Window Session Configuration.
// Encapsulates host font loading and window lifecycle inside Layer 3 (`kgpui`).
namespace kgpui_window;
import std;
import os;
import koffice_raster;

root struct FontBundle {
    latin_bytes: u8[>..] = [],
    latin_face: raster::TtfFace = raster::TtfFace { .. },
    cjk_bytes: u8[>..] = [],
    cjk_face: raster::TtfFace = raster::TtfFace { .. },
    arabic_bytes: u8[>..] = [],
    hebrew_bytes: u8[>..] = [],
    emoji_bytes: u8[>..] = [],
    cjk_loaded: bool = false,
    cjk_size_bytes: i64 = 0,
    arabic_face: raster::TtfFace = raster::TtfFace { .. },
    hebrew_face: raster::TtfFace = raster::TtfFace { .. },
}

fn load_face(path: const u8[:], bytes: u8[>..]&) -> raster::TtfFace {
    bytes.clear();
    if !read_file(path, bytes) { return raster::TtfFace { .. }; }
    return raster::parse_ttf_face(bytes[..]);
}

// All five faces have to parse. Existence of a file is insufficient.
fn load_fonts(fb: FontBundle&, assets_dir: const u8[:]) -> bool {
    let base = if assets_dir.len > 0 { assets_dir } else { "assets/fonts" };
    fb.latin_face = load_face(str(base, "/noto-sans-regular.ttf"), fb.latin_bytes);
    fb.arabic_face = load_face(str(base, "/noto-naskh-arabic-regular.ttf"), fb.arabic_bytes);
    fb.hebrew_face = load_face(str(base, "/noto-sans-hebrew-regular.ttf"), fb.hebrew_bytes);
    fb.cjk_face = load_face(str(base, "/noto-sans-hans-regular.otf"), fb.cjk_bytes);
    fb.cjk_loaded = fb.cjk_face.valid && fb.cjk_face.cff_off >= 0;
    fb.cjk_size_bytes = fb.cjk_bytes.len;
    let emoji = load_face(str(base, "/noto-emoji-regular.ttf"), fb.emoji_bytes);
    let sub,_ = raster::emoji_table(fb.emoji_bytes[..]);
    return emoji.valid && sub > 0 && fb.latin_face.valid && fb.arabic_face.valid &&
           fb.hebrew_face.valid && fb.cjk_loaded;
}

fn load_bundled_fonts(fb: FontBundle&) -> bool {
    var base: u8[>..] = [];
    if resource_dir(base) {
        if load_fonts(fb, str(base[..], "assets/fonts")) { return true; }
        if load_fonts(fb, str(base[..], "../assets/fonts")) { return true; }
    }
    return load_fonts(fb, "assets/fonts");
}

fn attach_fonts(c: raster::Canvas&, fb: const FontBundle&) -> bool {
    return raster::attach_ttf_font(c, fb.latin_bytes[..]) &&
           raster::add_fallback_font(c, fb.arabic_bytes[..]) &&
           raster::add_fallback_font(c, fb.hebrew_bytes[..]) &&
           raster::add_fallback_font(c, fb.cjk_bytes[..]) &&
           raster::add_emoji_font(c, fb.emoji_bytes[..]);
}

struct WindowConfig {
    title: u8[..128] = "KOffice",
    width: i64 = 1280,
    height: i64 = 800,
    theme_mode: i64 = 0,
    locale_zh: bool = true,
    headless: bool = true,
}
