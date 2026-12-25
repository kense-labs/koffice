import std;
import os;
import koffice_raster;
import koffice_surface;
import kgpui;
import kgpui.native_host;

fn test_ga_aa_truetype_multiple_font_sizes_10_to_36px() {
    var fb = kgpui_window::FontBundle { .. };
    assert(kgpui_window::load_fonts(fb, "assets/fonts"));
    var c = raster::Canvas { .. };
    let bg = raster::rgb(255, 255, 255);
    let fg = raster::rgb(20, 20, 20);
    assert(raster::init(c, 420, 140, bg));
    assert(raster::attach_ttf_font(c, fb.latin_bytes[..]));
    let w10 = raster::draw_text(c, 10, 10, "Small 10px Text", 10, fg);
    let w16 = raster::draw_text(c, 10, 32, "Medium 16px Text", 16, fg);
    let w32 = raster::draw_text(c, 10, 64, "Large 32px GA", 32, fg);
    assert(w10 > 30 && w16 > w10 && w32 > 100);
    assert(raster::count_antialiased_pixels(c, 8, 8, 400, 130, bg, fg) > 200);
}

fn test_ga_aa_truetype_arabic_and_hebrew_bidi_classification() {
    assert(raster::is_rtl_codepoint(0x05D0));
    assert(raster::is_rtl_codepoint(0x05EA));
    assert(raster::is_rtl_codepoint(0x0627));
    assert(raster::is_rtl_codepoint(0x064A));
    assert(!raster::is_rtl_codepoint(0x0041));
    assert(!raster::is_rtl_codepoint(0x0030));
    assert(!raster::is_rtl_codepoint(0x4E2D)); // CJK Zhong is LTR
}

fn test_ga_bidi_rtl_reorder_run_utf8_and_empty() {
    var out: u8[>..] = [];
    raster::rtl_reorder_run("12345", out);
    assert(out[..] == "54321");
    raster::rtl_reorder_run("", out);
    assert(out.len == 0);
}

fn test_ga_gpu_probe_and_tight_rgba_different_sizes() {
    var drv: u8[>..] = [];
    assert(kgpui_native::probe_headless_gpu(128, 96, drv) && drv.len > 0);
    var c = raster::Canvas { .. };
    assert(raster::init(c, 16, 10, raster::rgb(0x11, 0x22, 0x33)));
    var rgba: u8[>..] = [];
    assert(kgpui_native::canvas_to_tight_rgba(c, rgba));
    assert(rgba.len == 16 * 10 * 4);
    assert(rgba[0] == 0x11 && rgba[1] == 0x22 && rgba[2] == 0x33 && rgba[3] == 255);
}

fn test_ga_virtual_grid_top_origin_and_negative_scroll_clamp() {
    let w = koffice_surface::compute_virtual_grid_window(-500, -100, 600, 1000, 24, 100, 50000, 200, 2);
    assert(w.valid && w.first_row == 0 && w.first_col == 0 && w.offset_y_px == 0 && w.offset_x_px == 0);
    assert(w.last_row == 27 && w.last_col == 12);
}

fn test_ga_virtual_grid_zero_overscan_and_huge_scroll() {
    let w = koffice_surface::compute_virtual_grid_window(100000 * 24, 0, 720, 1200, 24, 100, 100000, 100, 0);
    assert(w.valid && w.first_row == 100000 && w.last_row == 100000);
}

fn test_ga_virtual_grid_invalid_dims_fail_closed() {
    let w1 = koffice_surface::compute_virtual_grid_window(0, 0, 720, 1200, 0, 100, 1000, 100, 2);
    let w2 = koffice_surface::compute_virtual_grid_window(0, 0, 0, 1200, 24, 100, 1000, 100, 2);
    let w3 = koffice_surface::compute_virtual_grid_window(0, 0, 720, 1200, 24, 100, 0, 100, 2);
    assert(!w1.valid && !w2.valid && !w3.valid);
}

fn test_ga_virtual_page_window_single_and_multi_page() {
    let p1 = koffice_surface::compute_virtual_page_window(0, 800, 1123, 24, 1, 1);
    assert(p1.valid && p1.first_page == 0 && p1.last_page == 1);
    let p2 = koffice_surface::compute_virtual_page_window(499 * 1147, 800, 1123, 24, 500, 2);
    assert(p2.valid && p2.first_page == 497 && p2.last_page == 500);
    let bad = koffice_surface::compute_virtual_page_window(0, 800, 0, 0, 500, 1);
    assert(!bad.valid);
}

fn test_ga_wal_multi_record_sequential_recovery() {
    let p = "/tmp/koffice_ga_wal_seq.koffice-wal";
    assert(koffice_surface::wal_checkpoint_truncate(p));
    for i in 1..11 {
        let pay = str("snapshot-state-", i);
        assert(koffice_surface::wal_append_record(p, i, pay[..]));
    }
    var out: u8[>..] = [];
    let r = koffice_surface::wal_recover_latest(p, out);
    assert(r.ok && r.applied_records == 10 && r.last_seq == 10 && !r.torn_tail_discarded);
    assert(out[..] == "snapshot-state-10");
}

fn test_ga_wal_rejects_non_monotonic_sequence() {
    let p = "/tmp/koffice_ga_wal_nonmono.koffice-wal";
    assert(koffice_surface::wal_checkpoint_truncate(p));
    assert(koffice_surface::wal_append_record(p, 5, "state-5"));
    assert(koffice_surface::wal_append_record(p, 4, "stale-4")); // sequence rewind!
    var out: u8[>..] = [];
    let r = koffice_surface::wal_recover_latest(p, out);
    assert(r.ok && r.applied_records == 1 && r.last_seq == 5 && r.torn_tail_discarded);
    assert(out[..] == "state-5");
}

fn test_ga_wal_rejects_truncated_header_and_bad_magic() {
    let p = "/tmp/koffice_ga_wal_badhdr.koffice-wal";
    assert(os::write_file(p, "BADMAGIC\t1\t3\t0000\nabc\n"));
    var out: u8[>..] = [];
    let r = koffice_surface::wal_recover_latest(p, out);
    assert(!r.ok && r.applied_records == 0 && r.torn_tail_discarded);
}

fn test_ga_wal_rejects_zero_seq_and_empty_path() {
    assert(!koffice_surface::wal_append_record("", 1, "x"));
    assert(!koffice_surface::wal_append_record("/tmp/koffice_ga_wal_z.wal", 0, "x"));
}
