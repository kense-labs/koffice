import std;
import koffice_layout;

fn test_layout_pagination_keep_with_next_and_repeat_header() {
    let page = layout::PageMetrics {
        width: 794.0, height: 300.0,
        margin_top: 50.0, margin_bottom: 50.0,
        margin_left: 50.0, margin_right: 50.0,
        page_gap: 24.0, ..
    };
    // Available body height = 200.0
    var blocks: layout::Block[>..] = [];
    blocks.push(layout::Block { id: 1, height: 140.0, .. });
    // Heading (50px) + keep_with_next with next paragraph (40px) = 90px > 60px remaining -> moves together to page 2!
    blocks.push(layout::Block { id: 2, height: 50.0, keep_with_next: true, .. });
    blocks.push(layout::Block { id: 3, height: 40.0, .. });

    var res = layout::LayoutResult { .. };
    assert(layout::paginate(page, blocks[..], 0, 7, res));
    assert(res.protocol == layout::PROTOCOL_VERSION);
    assert(res.pages.len == 2);
    assert(res.placements.len == 3);
    assert(res.placements[0].page_index == 0);
    assert(res.placements[1].page_index == 1 && res.placements[1].y == 0.0);
    assert(res.placements[2].page_index == 1 && res.placements[2].y == 50.0);
    assert(res.breaks.len == 1 && res.breaks[0].before_block_id == 2);
    // remaining_body(60) + margin_bottom(50) + page_gap(24) + margin_top(50) = 184
    assert(res.breaks[0].spacer_height == 184.0);

    // Table flow with repeated header (30px) across pages
    var tbl_blocks: layout::Block[>..] = [];
    tbl_blocks.push(layout::Block { id: 10, height: 30.0, flow_id: 1, flow_index: 0, flow_count: 4, min_fragments_per_page: 1, repeat_header_count: 1, repeat_header_height: 30.0, .. });
    tbl_blocks.push(layout::Block { id: 11, height: 80.0, flow_id: 1, flow_index: 1, flow_count: 4, min_fragments_per_page: 1, repeat_header_count: 1, repeat_header_height: 30.0, .. });
    tbl_blocks.push(layout::Block { id: 12, height: 80.0, flow_id: 1, flow_index: 2, flow_count: 4, min_fragments_per_page: 1, repeat_header_count: 1, repeat_header_height: 30.0, .. });
    tbl_blocks.push(layout::Block { id: 13, height: 80.0, flow_id: 1, flow_index: 3, flow_count: 4, min_fragments_per_page: 1, repeat_header_count: 1, repeat_header_height: 30.0, .. });
    var tres = layout::LayoutResult { .. };
    assert(layout::paginate(page, tbl_blocks[..], 0, 8, tres));
    assert(tres.pages.len == 2);
    // Page 2 row starts at y = repeat_header_height (30.0)
    assert(tres.placements[3].page_index == 1 && tres.placements[3].y == 30.0);
}
