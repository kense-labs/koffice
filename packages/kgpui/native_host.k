// KGPUI Native OS GPU & Windowing Bridge (Apple Metal + Cocoa on macOS, portable fallback on Linux/Windows).
// Strictly isolated inside Layer 3 (`kgpui`, FFI-allowlisted).
namespace kgpui_native;
import std;
import koffice_policy;
import koffice_raster;

extern fn host_probe_gpu(w: i64, h: i64, out_name: u8[:]) -> i64 = "kgpui_host_probe_gpu";
extern fn host_read_clipboard(out_buf: u8[:]) -> i64 = "kgpui_host_read_clipboard";
extern fn host_open_window(title: const u8[:], w: i64, h: i64, rgba: const u8[:], max_frames: i64) -> bool = "kgpui_host_open_window";

// Convert PNG-strided Canvas buffer (1 filter byte + width * 4 RGBA per row)
// into tightly-packed width * height * 4 RGBA8 bytes for GPU/Window texture upload.
fn canvas_to_tight_rgba(c: const raster::Canvas&, out: u8[>..]&) -> bool {
    out.clear();
    if c.width < 1 || c.height < 1 { return false; }
    let row_bytes = c.width * 4;
    out.resize(c.height * row_bytes, 0);
    for y in c.height {
        let src_row = y * c.stride + 1;
        let dst_row = y * row_bytes;
        for b in row_bytes {
            out[dst_row + b] = c.pixels[src_row + b];
        }
    }
    return true;
}

// Verify real headless Metal GPU device initialization, name query, and RGBA8 MTLTexture upload!
fn probe_headless_gpu(w: i64, h: i64, driver_out: u8[>..]&) -> bool {
    driver_out.clear();
    if w < 1 || h < 1 || w > 4096 || h > 4096 { return false; }
    var buf: u8[>..] = [];
    buf.resize(128, 0);
    let n = host_probe_gpu(w, h, buf[..]);
    if n <= 0 { return false; }
    driver_out.append(buf[..min(n, 128)]);
    return true;
}

// Open a real native OS window displaying KOffice's anti-aliased RGBA8 framebuffer.
fn open_and_present_window(title: const u8[:], c: const raster::Canvas&, max_frames: i64) -> bool {
    var rgba_buf: u8[>..] = [];
    if !canvas_to_tight_rgba(c, rgba_buf) { return false; }
    return host_open_window(title, c.width, c.height, rgba_buf[..], max_frames);
}

// Read host OS clipboard safely obeying Z3 `clipboard_size_bounded`.
fn read_host_clipboard(out: u8[>..]&) -> bool {
    out.clear();
    var buf: u8[>..] = [];
    buf.resize(65536, 0);
    let n = host_read_clipboard(buf[..]);
    if n < 0 || !policy::clipboard_size_bounded(n) { return false; }
    if n > 0 { out.append(buf[..min(n, 65536)]); }
    return true;
}
