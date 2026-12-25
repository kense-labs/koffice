// Deterministic Document Pagination & Tab-Stop Layout Kernel (Protocol v16).
// Pure K, zero IO/UI dependencies; aligned 1:1 with crates/office/crates/web-kernel/src/lib.rs.
namespace layout;
import std;
import math;
import koffice_policy;

const PROTOCOL_VERSION: i64 = 16;
const MAX_BLOCKS: i64 = 200000;
const MAX_EXTENT: f64 = 1000000.0;

struct PageMetrics {
    width: f64 = 794.0,
    height: f64 = 1123.0,
    margin_top: f64 = 96.0,
    margin_right: f64 = 87.0,
    margin_bottom: f64 = 96.0,
    margin_left: f64 = 87.0,
    header_height: f64 = 0.0,
    footer_height: f64 = 0.0,
    page_gap: f64 = 24.0,
}

fn available_height(p: PageMetrics) -> f64 {
    let h = p.height - p.margin_top - p.margin_bottom;
    return if h > 1.0 { h } else { 1.0 };
}

fn validate_page(p: PageMetrics) -> bool {
    if !is_finite(p.width) || !is_finite(p.height) || !is_finite(p.margin_top) ||
       !is_finite(p.margin_bottom) || !is_finite(p.margin_left) || !is_finite(p.margin_right) ||
       !is_finite(p.page_gap) { return false; }
    if p.width <= p.margin_left + p.margin_right || p.height <= p.margin_top + p.margin_bottom { return false; }
    return policy::page_metrics_positive(p.width as i64, p.height as i64, (p.margin_left + p.margin_right) as i64, (p.margin_top + p.margin_bottom) as i64);
}

struct Block {
    id: i64 = 0,
    height: f64 = 0.0,
    break_before: bool = false,
    break_after: bool = false,
    keep_together: bool = false,
    keep_with_next: bool = false,
    flow_id: i64 = 0, // 0 = standalone block
    flow_index: i64 = 0,
    flow_count: i64 = 0,
    min_fragments_per_page: i64 = 1,
    repeat_header_count: i64 = 0,
    repeat_header_height: f64 = 0.0,
}

struct Placement {
    block_id: i64 = 0,
    page_index: i64 = 0,
    y: f64 = 0.0,
    height: f64 = 0.0,
    overflow: bool = false,
}

struct PageSummary {
    index: i64 = 0,
    used_height: f64 = 0.0,
    available_height: f64 = 0.0,
    first_block_id: i64 = -1,
    placement_count: i64 = 0,
}

struct PageBreak {
    before_block_id: i64 = 0,
    page_index: i64 = 0,
    spacer_height: f64 = 0.0,
    remaining_body_height: f64 = 0.0,
}

root struct LayoutResult {
    protocol: i64 = PROTOCOL_VERSION,
    epoch: i64 = 0,
    pages: PageSummary[>..] = [],
    placements: Placement[>..] = [],
    breaks: PageBreak[>..] = [],
}

fn push_empty_page(res: LayoutResult&, page_idx: i64, avail: f64) {
    res.pages.push(PageSummary {
        index: page_idx,
        used_height: 0.0,
        available_height: avail,
        first_block_id: -1,
        placement_count: 0,
    });
}

fn place_block(res: LayoutResult&, blk: Block, avail: f64) {
    let pi = res.pages.len - 1;
    var pg = res.pages[pi];
    let y = pg.used_height;
    let ov = blk.height > avail || (y + blk.height > avail);
    res.placements.push(Placement {
        block_id: blk.id,
        page_index: pg.index,
        y: y,
        height: blk.height,
        overflow: ov,
    });
    if pg.placement_count == 0 { pg.first_block_id = blk.id; }
    pg.placement_count++;
    pg.used_height += blk.height;
    res.pages[pi] = pg;
}

fn paginate(page: PageMetrics, blocks: const Block[:], start_page_index: i64, epoch: i64, out: LayoutResult&) -> bool {
    out.pages.clear();
    out.placements.clear();
    out.breaks.clear();
    out.protocol = PROTOCOL_VERSION;
    out.epoch = epoch;
    if !validate_page(page) || blocks.len > MAX_BLOCKS || start_page_index < 0 { return false; }

    let avail = available_height(page);
    push_empty_page(out, start_page_index, avail);

    var i = 0;
    while i < blocks.len {
        let blk = blocks[i];
        if !is_finite(blk.height) || blk.height < 0.0 || blk.height > MAX_EXTENT { return false; }

        if blk.flow_id > 0 && blk.flow_count > 0 {
            let end = i + blk.flow_count;
            if end > blocks.len { return false; }
            let cur_pg = out.pages[out.pages.len - 1];
            if blk.break_before && cur_pg.placement_count > 0 {
                push_empty_page(out, cur_pg.index + 1, avail);
            }
            var total_h = 0.0;
            var k = i;
            while k < end { total_h += blocks[k].height; k++; }
            let cur2 = out.pages[out.pages.len - 1];
            let rem2 = max(0.0, avail - cur2.used_height);
            if blk.keep_together && cur2.placement_count > 0 && total_h <= avail && total_h > rem2 {
                push_empty_page(out, cur2.index + 1, avail);
            }
            let min_frag = max(1, blk.min_fragments_per_page);
            var cursor = i;
            while cursor < end {
                let pi = out.pages.len - 1;
                if cursor >= i + blk.repeat_header_count && cursor > i && blk.repeat_header_height > 0.0 &&
                   out.pages[pi].placement_count == 0 && out.pages[pi].used_height == 0.0 {
                    var pg_rep = out.pages[pi];
                    pg_rep.used_height = blk.repeat_header_height;
                    out.pages[pi] = pg_rep;
                }
                let pg = out.pages[out.pages.len - 1];
                let rem = max(0.0, avail - pg.used_height);
                let remaining = end - cursor;
                var used = 0.0;
                var fit = 0;
                while cursor + fit < end && used + blocks[cursor + fit].height <= rem {
                    used += blocks[cursor + fit].height;
                    fit++;
                }
                if fit == remaining {
                    var c = cursor;
                    while c < end { place_block(out, blocks[c], avail); c++; }
                    cursor = end;
                    continue;
                }
                if fit == 0 {
                    if pg.placement_count > 0 {
                        push_empty_page(out, pg.index + 1, avail);
                        continue;
                    }
                    fit = 1;
                }
                if remaining > min_frag && fit > remaining - min_frag {
                    fit = remaining - min_frag;
                }
                let min_here = min(min_frag, remaining);
                if fit < min_here && pg.placement_count > 0 {
                    push_empty_page(out, pg.index + 1, avail);
                    continue;
                }
                let take = max(1, fit);
                var c = 0;
                while c < take { place_block(out, blocks[cursor + c], avail); c++; }
                cursor += take;
                if cursor < end {
                    let last_p = out.pages[out.pages.len - 1];
                    push_empty_page(out, last_p.index + 1, avail);
                }
            }
            let last_blk = blocks[end - 1];
            if last_blk.break_after && end < blocks.len {
                let last_p = out.pages[out.pages.len - 1];
                push_empty_page(out, last_p.index + 1, avail);
            }
            i = end;
        } else {
            let cur = out.pages[out.pages.len - 1];
            if blk.break_before && cur.placement_count > 0 {
                push_empty_page(out, cur.index + 1, avail);
            }
            let cur2 = out.pages[out.pages.len - 1];
            let rem = max(0.0, avail - cur2.used_height);
            let next_h = if blk.keep_with_next && i + 1 < blocks.len && !blocks[i + 1].break_before { blocks[i + 1].height } else { 0.0 };
            let grouped = blk.height + next_h;
            if cur2.placement_count > 0 && (blk.height > rem || ((blk.keep_together || blk.keep_with_next) && grouped <= avail && grouped > rem)) {
                push_empty_page(out, cur2.index + 1, avail);
            }
            place_block(out, blk, avail);
            if blk.break_after && i + 1 < blocks.len {
                let last_p = out.pages[out.pages.len - 1];
                push_empty_page(out, last_p.index + 1, avail);
            }
            i++;
        }
    }

    // Pop trailing empty page if more than 1 page
    if out.pages.len > 1 && out.pages[out.pages.len - 1].placement_count == 0 {
        out.pages.pop();
    }

    // Compute LayoutBreaks matching web-kernel spacer formula
    var p = 1;
    while p < out.pages.len {
        let prev = out.pages[p - 1];
        let curr = out.pages[p];
        if curr.first_block_id >= 0 {
            let rem_body = max(0.0, prev.available_height - prev.used_height);
            let spacer = rem_body + page.margin_bottom + page.page_gap + page.margin_top;
            out.breaks.push(PageBreak {
                before_block_id: curr.first_block_id,
                page_index: curr.index,
                spacer_height: spacer,
                remaining_body_height: rem_body,
            });
        }
        p++;
    }
    return true;
}
