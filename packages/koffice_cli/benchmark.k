namespace office_cli;

fn cmd_bench(as_json: bool) -> i64 {
    // 1. 100,000-cell sparse spreadsheet + 10,000 formula recalculations
    let t0 = clock_ns();
    var wb = formula::Workbook { .. };
    let s = formula::add_sheet(wb, "Scale100K");
    for r in 90000 {
        let _ = formula::set_cell_value(wb, s, r, 0, formula::val_num(r + 1));
    }
    for r in 10000 {
        let f = str("=A", r + 1, "*2+1");
        let _ = formula::set_cell_formula(wb, s, r, 1, f[..]);
    }
    let recalced = formula::recalculate_all(wb);
    let sheet_ms = (clock_ns() - t0) / 1000000;

    // 2. 500-page Writer layout pagination (20,000 blocks)
    let t1 = clock_ns();
    var blocks: layout::Block[>..] = [];
    for _ in 20000 { blocks.push(layout::Block { height: 24.0, .. }); }
    var lres = layout::LayoutResult { .. };
    let pm = layout::PageMetrics { width: 794.0, height: 1123.0, margin_top: 96.0, margin_bottom: 96.0, .. };
    let _ = layout::paginate(pm, blocks[..], 0, 1, lres);
    let pages = lres.pages.len;
    let page_ms = (clock_ns() - t1) / 1000000;

    // 3. 10,000-line Markdown parse
    let t2 = clock_ns();
    var md_src: u8[>..] = [];
    for i in 10000 {
        if i % 50 == 0 { md_src.append("## Section Heading\n"); }
        else { md_src.append("- Enterprise markdown benchmark bullet line.\n"); }
    }
    var mdoc = markdown::MdDocument { .. };
    let _ = markdown::parse(md_src[..], mdoc);
    let md_ms = (clock_ns() - t2) / 1000000;

    // 4. 10,000 O(1) virtual viewport culling queries on 100k-row grid
    let t3 = clock_ns();
    var vis_acc: i64 = 0;
    for q in 10000 {
        let sy = (q * 239) % (100000 * 24);
        let r0 = max(0, (sy / 24) - 2);
        let r1 = min(100000, ((sy + 720 + 23) / 24) + 2);
        if policy::virtual_row_bounds_ok(r0, r1 - r0, 100000) { vis_acc += r1 - r0; }
    }
    let vp_ms = (clock_ns() - t3) / 1000000;

    emit_ok(as_json,
        str("Benchmarks: sheet100k=", sheet_ms, "ms, pages500=", page_ms, "ms, md10k=", md_ms, "ms, vp10k=", vp_ms, "ms"),
        str("{\"spreadsheetMs\":", sheet_ms, ",\"spreadsheetCells\":", wb.cells.len,
            ",\"spreadsheetFormulas\":", recalced, ",\"paginationMs\":", page_ms,
            ",\"writerPages\":", pages, ",\"markdownMs\":", md_ms,
            ",\"markdownBlocks\":", mdoc.blocks.len, ",\"viewportMs\":", vp_ms,
            ",\"viewportSamples\":", vis_acc, "}"));
    return 0;
}
