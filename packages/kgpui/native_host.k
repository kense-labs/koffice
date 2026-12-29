// KGPUI Native OS GPU & Windowing Bridge (Apple Metal + Cocoa on macOS, portable fallback on Linux/Windows).
// Strictly isolated inside Layer 3 (`kgpui`, FFI-allowlisted).
namespace kgpui_native;
import std;
import koffice_policy;
import koffice_raster;
import .input;

extern fn host_probe_gpu(w: i64, h: i64, out_name: u8[:]) -> i64 = "kgpui_host_probe_gpu";
extern fn host_read_clipboard(out_buf: u8[:]) -> i64 = "kgpui_host_read_clipboard";
extern fn host_write_clipboard(data: const u8[:]) -> bool = "kgpui_host_write_clipboard";
extern fn host_open_window(title: const u8[:], w: i64, h: i64, rgba: const u8[:], max_frames: i64) -> bool = "kgpui_host_open_window";
extern fn host_window_create(title: const u8[:], w: i64, h: i64) -> i64 = "kgpui_host_window_create";
extern fn host_window_is_open(handle: i64) -> bool = "kgpui_host_window_is_open";
extern fn host_window_present(handle: i64, w: i64, h: i64, rgba: const u8[:]) -> bool = "kgpui_host_window_present";
extern fn host_window_poll_event(handle: i64, out_meta: i64[:], out_key: u8[:], out_text: u8[:]) -> i64 = "kgpui_host_window_poll_event";
extern fn host_window_close(handle: i64) -> bool = "kgpui_host_window_close";
extern fn host_open_file_dialog(out_path: u8[:]) -> i64 = "kgpui_host_open_file_dialog";
extern fn host_save_file_dialog(suggested: const u8[:], out_path: u8[:]) -> i64 = "kgpui_host_save_file_dialog";

struct NativeWindow {
    handle: i64 = 0,
    width: i64 = 1280,
    height: i64 = 800,
    frames_presented: i64 = 0,
    reduced_motion: bool = true,
}

// Convert PNG-strided Canvas buffer (1 filter byte + width * 4 RGBA per row)
// into tightly-packed width * height * 4 RGBA8 bytes for GPU/Window texture upload.
fn canvas_to_tight_rgba(c: const raster::Canvas&, out: u8[>..]&) -> bool {
    out.clear();
    if c.width < 1 || c.height < 1 || c.width > 4096 || c.height > 4096 { return false; }
    let stride = policy::rgba_row_stride(c.width);
    if c.stride != stride || c.pixels.len != stride * c.height { return false; }
    let row_bytes = stride - 1;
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
    if n > 128 || buf[..n] == "software-headless" { return false; }
    driver_out.append(buf[..n]);
    return true;
}

// Open a real native OS window displaying KOffice's anti-aliased RGBA8 framebuffer (single-frame helper).
fn open_and_present_window(title: const u8[:], c: const raster::Canvas&, max_frames: i64) -> bool {
    var rgba_buf: u8[>..] = [];
    if !canvas_to_tight_rgba(c, rgba_buf) { return false; }
    return host_open_window(title, c.width, c.height, rgba_buf[..], max_frames);
}

// Create an interactive native Metal/Cocoa window handle.
fn create_window(title: const u8[:], w: i64, h: i64, win: NativeWindow&) -> bool {
    win.handle = 0;
    win.frames_presented = 0;
    if w < 320 || h < 240 || w > 4096 || h > 4096 { return false; }
    let hdl = host_window_create(title, w, h);
    if hdl == 0 { return false; }
    win.handle = hdl;
    win.width = w;
    win.height = h;
    return true;
}

fn is_window_open(win: const NativeWindow&) -> bool {
    if win.handle == 0 { return false; }
    return host_window_is_open(win.handle);
}

fn present_canvas(win: NativeWindow&, c: const raster::Canvas&, scratch_rgba: u8[>..]&) -> bool {
    if !canvas_to_tight_rgba(c, scratch_rgba) { return false; }
    return present_pixels(win,c.width,c.height,scratch_rgba[..]);
}

fn present_pixels(win: NativeWindow&, width: i64, height: i64, pixels: const u8[:]) -> bool {
    let open = is_window_open(win);
    let valid = width >= 1 && width <= 4096 && height >= 1 && height <= 4096 && pixels.len == width*height*4;
    if !policy::present_allowed(win.handle != 0, open, valid) { return false; }
    let ok = host_window_present(win.handle,width,height,pixels);
    if ok {
        win.width = width;
        win.height = height;
        win.frames_presented++;
    }
    return ok;
}

// Poll one native UI event (returns 1 if an event was popped, 0 if idle, -1 if closed).
fn poll_event(win: NativeWindow&, ev: kgpui_input::UiEvent&) -> i64 {
    ev = kgpui_input::UiEvent { .. };
    if win.handle == 0 { return -1; }
    var meta: i64[8] = [0; 8];
    meta[7] = 1;
    var kbuf: u8[32] = [0; 32];
    var tbuf: u8[256] = [0; 256];
    let rc = host_window_poll_event(win.handle, meta[..], kbuf[..], tbuf[..]);
    win.reduced_motion = meta[7] != 0;
    if rc <= 0 { return rc; }
    ev.kind = meta[0];
    ev.x = meta[1];
    ev.y = meta[2];
    ev.delta_y = meta[3];
    ev.mods = meta[4];
    let klen = min(max(meta[5], 0), 32);
    if klen > 0 { ev.key.append(kbuf[..klen]); }
    let tlen = min(max(meta[6], 0), 256);
    if tlen > 0 { ev.text.append(tbuf[..tlen]); }
    return 1;
}

fn close_window(win: NativeWindow&) -> bool {
    if win.handle == 0 { return true; }
    let h = win.handle;
    win.handle = 0;
    return host_window_close(h);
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

// Write UTF-8 text to host OS clipboard safely obeying Z3 `clipboard_size_bounded`.
fn write_host_clipboard(text: const u8[:]) -> bool {
    if !policy::clipboard_size_bounded(text.len) { return false; }
    return host_write_clipboard(text);
}

// Show native OS open-file dialog (NSOpenPanel on macOS, returns false if cancelled or headless).
fn open_file_dialog(out_path: u8[>..]&) -> bool {
    out_path.clear();
    var buf: u8[>..] = [];
    buf.resize(4096, 0);
    let n = host_open_file_dialog(buf[..]);
    if n <= 0 || n > 4096 { return false; }
    out_path.append(buf[..n]);
    return true;
}

// Show native OS save-file dialog (NSSavePanel on macOS, returns false if cancelled or headless).
fn save_file_dialog(suggested: const u8[:], out_path: u8[>..]&) -> bool {
    out_path.clear();
    var buf: u8[>..] = [];
    buf.resize(4096, 0);
    let n = host_save_file_dialog(suggested, buf[..]);
    if n <= 0 || n > 4096 { return false; }
    out_path.append(buf[..n]);
    return true;
}
