import std;
import os;
import koffice_surface;
import koffice_layout;
import koffice_markdown;
import koffice_formula;

fn test_virtual_viewport_culling_100k_rows_and_500_pages() {
    // 1. 100,000-row x 256-col spreadsheet scrolled midway (row 50,000)
    let row_h = 24;
    let col_w = 100;
    let w = koffice_surface::compute_virtual_grid_window(50000 * row_h, 10 * col_w, 720, 1200, row_h, col_w, 100000, 256, 2);
    assert(w.valid);
    assert(w.first_row == 49998);
    assert(w.last_row == 50032);
    assert(w.last_row - w.first_row == 34); // Only 34 rows painted out of 100,000!
    assert(w.first_col == 8 && w.last_col == 24);

    // 2. Clamps cleanly at bottom of 100k sheet
    let wb = koffice_surface::compute_virtual_grid_window(99990 * row_h, 0, 720, 1200, row_h, col_w, 100000, 256, 2);
    assert(wb.valid && wb.last_row == 100000);

    // 3. 500-page document virtual page window
    let pw = koffice_surface::compute_virtual_page_window(250 * 1147, 800, 1123, 24, 500, 1);
    assert(pw.valid && pw.first_page == 249 && pw.last_page == 252);
}

fn test_crash_safe_sha256_wal_recovery_and_torn_tail_rejection() {
    let wal_path = "/tmp/koffice_unit_test_wal_recovery.koffice-wal";
    assert(koffice_surface::wal_checkpoint_truncate(wal_path));

    // Append 3 valid autosave snapshots
    assert(koffice_surface::wal_append_record(wal_path, 1, "{\"doc\":\"v1\",\"text\":\"Draft 1\"}"));
    assert(koffice_surface::wal_append_record(wal_path, 2, "{\"doc\":\"v2\",\"text\":\"Draft 2\"}"));
    assert(koffice_surface::wal_append_record(wal_path, 3, "{\"doc\":\"v3\",\"text\":\"Draft 3 Final\"}"));

    // Clean recovery restores seq=3
    var rec: u8[>..] = [];
    let r1 = koffice_surface::wal_recover_latest(wal_path, rec);
    assert(r1.ok && r1.applied_records == 3 && r1.last_seq == 3 && !r1.torn_tail_discarded);
    assert(rec[..] == "{\"doc\":\"v3\",\"text\":\"Draft 3 Final\"}");

    // Simulate power-loss torn write + corrupt checksum record appended at tail!
    var raw: u8[>..] = [];
    assert(os::read_file(wal_path, raw));
    raw.append("KWAL1\t4\t20\t0000000000000000000000000000000000000000000000000000000000000000\ncorrupt_payload_1234\n");
    assert(os::write_file(wal_path, raw[..]));

    // Fail-closed crash recovery MUST reject seq=4 corrupt record and restore seq=3 intact!
    let r2 = koffice_surface::wal_recover_latest(wal_path, rec);
    assert(r2.ok && r2.applied_records == 3 && r2.last_seq == 3 && r2.torn_tail_discarded);
    assert(rec[..] == "{\"doc\":\"v3\",\"text\":\"Draft 3 Final\"}");

    // Checkpoint truncate clears WAL cleanly
    assert(koffice_surface::wal_checkpoint_truncate(wal_path));
    let r3 = koffice_surface::wal_recover_latest(wal_path, rec);
    assert(r3.ok && r3.applied_records == 0 && rec.len == 0);
}

fn test_enterprise_scale_500_page_pagination_and_10k_line_markdown() {
    // 1. Paginate 20,000 blocks -> 500+ pages cleanly in pure K layout engine
    var blocks: layout::Block[>..] = [];
    for _ in 20000 {
        blocks.push(layout::Block { height: 24.0, .. });
    }
    var lres = layout::LayoutResult { .. };
    let pm = layout::PageMetrics { width: 794.0, height: 1123.0, margin_top: 96.0, margin_bottom: 96.0, .. };
    assert(layout::paginate(pm, blocks[..], 0, 1, lres));
    assert(lres.pages.len >= 500 && lres.placements.len == 20000);

    // 2. Parse 10,000 lines of Markdown cleanly
    var md_src: u8[>..] = [];
    for i in 10000 {
        if i % 50 == 0 { md_src.append("## Section Heading\n"); }
        else { md_src.append("- Enterprise markdown benchmark bullet line.\n"); }
    }
    var doc = markdown::MdDocument { .. };
    assert(markdown::parse(md_src[..], doc));
    assert(doc.blocks.len >= 5000);
}
