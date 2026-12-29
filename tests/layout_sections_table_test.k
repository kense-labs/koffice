import std;
import koffice_layout;

fn test_multi_section_columns_mirror_and_odd_break() {
    var secs: layout::SectionSpec[>..] = [];
    // Section 0: 2 columns, mirrored margins with gutter, odd-page start
    secs.push(layout::SectionSpec {
        page: layout::PageMetrics {
            width: 600.0, height: 300.0,
            margin_top: 50.0, margin_bottom: 50.0,
            margin_left: 40.0, margin_right: 30.0,
            header_height: 20.0, footer_height: 20.0,
            page_gap: 24.0,
        },
        columns: 2,
        column_gap: 20.0,
        gutter: 10.0,
        mirror_margins: true,
        break_kind: layout::SEC_BREAK_NEXT_PAGE,
        ..
    });
    // Section 1: 1 column landscape, odd-page break (from page 1 -> inserts blank page 2, starts on page 3!)
    secs.push(layout::SectionSpec {
        page: layout::PageMetrics {
            width: 800.0, height: 500.0,
            margin_top: 40.0, margin_bottom: 40.0,
            margin_left: 50.0, margin_right: 50.0,
            header_height: 18.0, footer_height: 18.0,
            page_gap: 24.0,
        },
        columns: 1,
        break_kind: layout::SEC_BREAK_ODD_PAGE,
        ..
    });

    var blks: layout::SectionBlock[>..] = [];
    // Body height = 200. Span-all heading (40px) + two column blocks (120px each) -> fills col 0 & col 1 on page 0
    blks.push(layout::SectionBlock { section_index: 0, item: layout::Block { id: 1, height: 40.0, .. }, span_all_columns: true, .. });
    blks.push(layout::SectionBlock { section_index: 0, item: layout::Block { id: 2, height: 120.0, .. }, footnote_height: 20.0, .. });
    blks.push(layout::SectionBlock { section_index: 0, item: layout::Block { id: 3, height: 120.0, .. }, .. });
    // Section 1 block on odd page (index 2 = 3rd page; index 1 = blank filler)
    blks.push(layout::SectionBlock { section_index: 1, item: layout::Block { id: 4, height: 100.0, .. }, .. });

    var res = layout::MultiSectionLayout { .. };
    assert(layout::paginate_sections(secs[..], blks[..], res));
    assert(res.pages.len == 3);
    assert(res.pages[1].is_blank_filler);
    assert(res.pages[2].width == 800.0 && res.pages[2].section_index == 1);
    assert(res.placements.len == 4);
    // Block 1 spans full width (600 - (40+10) - 30 = 520)
    assert(res.placements[0].width == 520.0 && res.placements[0].column_index == 0);
    // Block 2 in col 0, Block 3 flows into col 1 on same page 0
    assert(res.placements[1].page_index == 0 && res.placements[1].column_index == 0);
    assert(res.placements[2].page_index == 0 && res.placements[2].column_index == 1);
    assert(res.placements[2].x > res.placements[1].x);
    assert(res.pages[0].footnote_h == 20.0);
    // Block 4 lands on page index 2 (odd page 3)
    assert(res.placements[3].page_index == 2 && res.placements[3].section_index == 1);
}

fn test_table_layout_spans_and_repeat_headers() {
    var cols: layout::TableColumnSpec[>..] = [];
    cols.push(layout::TableColumnSpec { fixed_width: 100.0, .. });
    cols.push(layout::TableColumnSpec { fixed_width: 0.0, weight: 1.0, .. });
    cols.push(layout::TableColumnSpec { fixed_width: 0.0, weight: 2.0, .. });

    var row_h: f64[>..] = [];
    row_h.push(30.0); // repeating header
    row_h.push(80.0);
    row_h.push(80.0);
    row_h.push(80.0);

    var cells: layout::TableCellInput[>..] = [];
    cells.push(layout::TableCellInput { row: 0, col: 0, col_span: 1, row_span: 1, content_height: 14.0, valign: layout::VALIGN_MIDDLE });
    cells.push(layout::TableCellInput { row: 0, col: 1, col_span: 2, row_span: 1, content_height: 14.0, valign: layout::VALIGN_BOTTOM });
    cells.push(layout::TableCellInput { row: 1, col: 0, col_span: 1, row_span: 1, content_height: 20.0, valign: layout::VALIGN_TOP });
    cells.push(layout::TableCellInput { row: 2, col: 0, col_span: 1, row_span: 1, content_height: 20.0, valign: layout::VALIGN_TOP });
    cells.push(layout::TableCellInput { row: 3, col: 0, col_span: 3, row_span: 1, content_height: 20.0, valign: layout::VALIGN_TOP });

    var res = layout::TableLayoutResult { .. };
    // Total width 400 -> col0=100, col1=100, col2=200; page height 200 -> rows 0,1,2 on page 0 (190px), row 3 on page 1 with repeated header
    assert(layout::layout_table(400.0, 200.0, 0.0, 1, cols[..], row_h[..], cells[..], res));
    assert(res.page_count == 2);
    assert(res.col_widths.len == 3);
    assert(res.col_widths[0] == 100.0 && res.col_widths[1] == 100.0 && res.col_widths[2] == 200.0);
    // 5 original cells + 2 repeated header cells on page 1 = 7 placed boxes
    assert(res.boxes.len == 7);
    assert(res.boxes[0].content_y_offset == 8.0);  // (30 - 14) / 2
    assert(res.boxes[1].width == 300.0 && res.boxes[1].content_y_offset == 16.0);
    assert(res.boxes[4].width == 400.0 && res.boxes[4].page_index == 1 && res.boxes[4].y == 30.0);
    assert(res.boxes[5].repeated_header && res.boxes[5].page_index == 1 && res.boxes[5].y == 0.0);
    assert(res.boxes[6].repeated_header && res.boxes[6].page_index == 1 && res.boxes[6].width == 300.0);
}
