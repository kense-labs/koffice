// Pure-K Multi-Section, Multi-Column, Header/Footer & Footnote Layout Engine (Layer 1 Pure).
// Extends single-column pagination.k to support WPS/OOXML section breaks, mixed page sizes,
// mirrored margins/gutters, 1..6 newspaper columns, and per-page footnote reservation.
namespace layout;
import std;
import math;
import koffice_policy;
import .pagination;

const SEC_BREAK_NEXT_PAGE: i64 = 0;
const SEC_BREAK_CONTINUOUS: i64 = 1;
const SEC_BREAK_EVEN_PAGE: i64 = 2;
const SEC_BREAK_ODD_PAGE: i64 = 3;

const MAX_SECTIONS: i64 = 256;

struct SectionSpec {
    page: PageMetrics = PageMetrics { .. },
    columns: i64 = 1,
    column_gap: f64 = 24.0,
    gutter: f64 = 0.0,
    mirror_margins: bool = false,
    different_first_page: bool = false,
    break_kind: i64 = SEC_BREAK_NEXT_PAGE,
}

struct SectionBlock {
    section_index: i64 = 0,
    item: Block = Block { .. },
    footnote_height: f64 = 0.0,
    span_all_columns: bool = false,
}

struct SectionPlacement {
    block_id: i64 = 0,
    section_index: i64 = 0,
    page_index: i64 = 0,
    column_index: i64 = 0,
    x: f64 = 0.0,
    y: f64 = 0.0,
    width: f64 = 0.0,
    height: f64 = 0.0,
    overflow: bool = false,
}

struct SectionPage {
    page_index: i64 = 0,
    section_index: i64 = 0,
    width: f64 = 794.0,
    height: f64 = 1123.0,
    margin_left: f64 = 87.0,
    margin_right: f64 = 87.0,
    header_y: f64 = 0.0,
    header_h: f64 = 0.0,
    body_y: f64 = 96.0,
    body_h: f64 = 931.0,
    footer_y: f64 = 1027.0,
    footer_h: f64 = 0.0,
    footnote_h: f64 = 0.0,
    columns: i64 = 1,
    column_width: f64 = 620.0,
    is_blank_filler: bool = false,
    placement_count: i64 = 0,
}

root struct MultiSectionLayout {
    pages: SectionPage[>..] = [],
    placements: SectionPlacement[>..] = [],
}

// Provably positive integer column slot width that never exceeds total body width (cols in 1..6).
fn column_slot_width(body_w: i64, cols: i64, total_gap: i64) -> i64
    requires valid: body_w >= 1 && body_w <= 100000 && cols >= 1 && cols <= 6 && total_gap >= 0 && total_gap + cols <= body_w
    ensures positive: result >= 1
    ensures fits_1: cols != 1 || result + total_gap == body_w
    ensures fits_2: cols != 2 || 2 * result + total_gap <= body_w
    ensures fits_3: cols != 3 || 3 * result + total_gap <= body_w
    ensures fits_4: cols != 4 || 4 * result + total_gap <= body_w
    ensures fits_5: cols != 5 || 5 * result + total_gap <= body_w
    ensures fits_6: cols != 6 || 6 * result + total_gap <= body_w
{
    let avail = body_w - total_gap;
    if cols == 1 { return avail; }
    if cols == 2 { return avail / 2; }
    if cols == 3 { return avail / 3; }
    if cols == 4 { return avail / 4; }
    if cols == 5 { return avail / 5; }
    return avail / 6;
}

// Compute how many page advances are required by a section break starting after `current_page` (1-based).
// Ensures even-page breaks land on an even page and odd-page breaks land on an odd page.
fn section_break_advance(current_page: i64, break_kind: i64) -> i64
    requires valid: current_page >= 1 && current_page <= 100000 && break_kind >= 0 && break_kind <= 3
    ensures bounded: result >= 0 && result <= 2
    ensures continuous_zero: break_kind != 1 || result == 0
    ensures next_one: break_kind != 0 || result == 1
    ensures even_parity: break_kind != 2 || ((current_page + result) % 2 == 0 && result >= 1)
    ensures odd_parity: break_kind != 3 || ((current_page + result) % 2 == 1 && result >= 1)
{
    if break_kind == SEC_BREAK_CONTINUOUS { return 0; }
    if break_kind == SEC_BREAK_NEXT_PAGE { return 1; }
    if break_kind == SEC_BREAK_EVEN_PAGE {
        return if ((current_page + 1) % 2 == 0) { 1 } else { 2 };
    }
    return if ((current_page + 1) % 2 == 1) { 1 } else { 2 };
}

// Mirrored left margin including gutter on odd pages (and right margin on even pages).
fn effective_left_margin(is_even_page: bool, mirror: bool, ml: i64, mr: i64, gutter: i64) -> i64
    requires bounded: ml >= 0 && mr >= 0 && gutter >= 0 && ml <= 50000 && mr <= 50000 && gutter <= 10000
    ensures non_negative: result >= 0
    ensures unmirrored: mirror || result == ml + gutter
    ensures mirrored_odd: !mirror || is_even_page || result == ml + gutter
    ensures mirrored_even: !mirror || !is_even_page || result == mr
{
    if mirror && is_even_page { return mr; }
    return ml + gutter;
}

fn effective_right_margin(is_even_page: bool, mirror: bool, ml: i64, mr: i64, gutter: i64) -> i64
    requires bounded: ml >= 0 && mr >= 0 && gutter >= 0 && ml <= 50000 && mr <= 50000 && gutter <= 10000
    ensures non_negative: result >= 0
    ensures unmirrored: mirror || result == mr
    ensures mirrored_odd: !mirror || is_even_page || result == mr
    ensures mirrored_even: !mirror || !is_even_page || result == ml + gutter
{
    if mirror && is_even_page { return ml + gutter; }
    return mr;
}

fn validate_section(s: const SectionSpec&) -> bool {
    if !validate_page(s.page) { return false; }
    if !policy::docx_columns_ok(s.columns) { return false; }
    if !is_finite(s.column_gap) || s.column_gap < 0.0 || s.column_gap > 5000.0 { return false; }
    if !is_finite(s.gutter) || s.gutter < 0.0 || s.gutter > 10000.0 { return false; }
    if !is_finite(s.page.header_height) || s.page.header_height < 0.0 { return false; }
    if !is_finite(s.page.footer_height) || s.page.footer_height < 0.0 { return false; }
    if s.break_kind < 0 || s.break_kind > 3 { return false; }
    let body_w = s.page.width - s.page.margin_left - s.page.margin_right - s.gutter;
    if body_w <= (s.columns - 1) as f64 * s.column_gap + (s.columns as f64) { return false; }
    let body_h = s.page.height - s.page.margin_top - s.page.margin_bottom - s.page.header_height - s.page.footer_height;
    return body_h >= 1.0;
}

fn push_section_page(out: MultiSectionLayout&, s: const SectionSpec&, sec_idx: i64, page_idx: i64, filler: bool) {
    let is_even = ((page_idx + 1) % 2) == 0;
    let ml = effective_left_margin(is_even, s.mirror_margins, s.page.margin_left as i64, s.page.margin_right as i64, s.gutter as i64) as f64;
    let mr = effective_right_margin(is_even, s.mirror_margins, s.page.margin_left as i64, s.page.margin_right as i64, s.gutter as i64) as f64;
    let body_w = max(1.0, s.page.width - ml - mr);
    let col_w = max(1.0, (body_w - ((s.columns - 1) as f64) * s.column_gap) / (s.columns as f64));
    let header_y = max(0.0, s.page.margin_top - s.page.header_height);
    let body_y = s.page.margin_top;
    let body_h = max(1.0, s.page.height - s.page.margin_top - s.page.margin_bottom);
    let footer_y = s.page.height - s.page.margin_bottom;
    out.pages.push(SectionPage {
        page_index: page_idx,
        section_index: sec_idx,
        width: s.page.width,
        height: s.page.height,
        margin_left: ml,
        margin_right: mr,
        header_y: header_y,
        header_h: s.page.header_height,
        body_y: body_y,
        body_h: body_h,
        footer_y: footer_y,
        footer_h: s.page.footer_height,
        footnote_h: 0.0,
        columns: s.columns,
        column_width: col_w,
        is_blank_filler: filler,
        placement_count: 0,
    });
}

// Lay out a multi-section, multi-column document with per-page footnote reservation.
fn paginate_sections(
    sections: const SectionSpec[:],
    blocks: const SectionBlock[:],
    out: MultiSectionLayout&
) -> bool {
    out.pages.clear();
    out.placements.clear();
    if sections.len == 0 || sections.len > MAX_SECTIONS || blocks.len > MAX_BLOCKS { return false; }
    for s in sections {
        if !validate_section(s) { return false; }
    }
    var cur_sec: i64 = 0;
    var cur_col: i64 = 0;
    var col_y: f64 = 0.0;
    var col_base_y: f64 = 0.0; // supports continuous section / span-all-columns offset
    push_section_page(out, sections[0], 0, 0, false);

    for sb in blocks {
        if sb.section_index < cur_sec || sb.section_index >= sections.len { return false; }
        if !is_finite(sb.item.height) || sb.item.height < 0.0 || sb.item.height > MAX_EXTENT { return false; }
        if !is_finite(sb.footnote_height) || sb.footnote_height < 0.0 || sb.footnote_height > MAX_EXTENT { return false; }

        // Handle section transitions
        while cur_sec < sb.section_index {
            cur_sec++;
            let next_sec = sections[cur_sec];
            let adv = section_break_advance(out.pages.len, next_sec.break_kind);
            if adv == 0 {
                // Continuous break: stay on current page below max used y
                col_base_y = max(col_base_y, col_y);
                col_y = col_base_y;
                cur_col = 0;
                var pg = out.pages[out.pages.len - 1];
                pg.columns = next_sec.columns;
                let bw = max(1.0, pg.width - pg.margin_left - pg.margin_right);
                pg.column_width = max(1.0, (bw - ((next_sec.columns - 1) as f64) * next_sec.column_gap) / (next_sec.columns as f64));
                out.pages[out.pages.len - 1] = pg;
            } else {
                if adv == 2 {
                    push_section_page(out, sections[cur_sec - 1], cur_sec - 1, out.pages.len, true);
                }
                push_section_page(out, next_sec, cur_sec, out.pages.len, false);
                cur_col = 0;
                col_base_y = 0.0;
                col_y = 0.0;
            }
        }

        let sec = sections[cur_sec];
        var pg = out.pages[out.pages.len - 1];
        if sb.item.break_before && (pg.placement_count > 0 || col_y > col_base_y) {
            push_section_page(out, sec, cur_sec, out.pages.len, false);
            cur_col = 0;
            col_base_y = 0.0;
            col_y = 0.0;
            pg = out.pages[out.pages.len - 1];
        }

        if sb.span_all_columns && sec.columns > 1 {
            // Advance below current column content and span entire body width
            if cur_col > 0 || col_y > col_base_y {
                col_base_y = max(col_base_y, col_y);
                col_y = col_base_y;
                cur_col = 0;
            }
            let avail_h = max(1.0, pg.body_h - pg.footnote_h - sb.footnote_height);
            if col_y + sb.item.height > avail_h && pg.placement_count > 0 {
                push_section_page(out, sec, cur_sec, out.pages.len, false);
                cur_col = 0;
                col_base_y = 0.0;
                col_y = 0.0;
                pg = out.pages[out.pages.len - 1];
            }
            let full_w = max(1.0, pg.width - pg.margin_left - pg.margin_right);
            let avail_now = max(1.0, pg.body_h - pg.footnote_h - sb.footnote_height);
            out.placements.push(SectionPlacement {
                block_id: sb.item.id,
                section_index: cur_sec,
                page_index: pg.page_index,
                column_index: 0,
                x: pg.margin_left,
                y: pg.body_y + col_y,
                width: full_w,
                height: sb.item.height,
                overflow: col_y + sb.item.height > avail_now,
            });
            pg.placement_count++;
            pg.footnote_h += sb.footnote_height;
            out.pages[out.pages.len - 1] = pg;
            col_y += sb.item.height;
            col_base_y = col_y;
            cur_col = 0;
        } else {
            let avail_h = max(1.0, pg.body_h - pg.footnote_h - sb.footnote_height);
            if col_y + sb.item.height > avail_h && (col_y > col_base_y || pg.placement_count > 0) {
                if cur_col + 1 < sec.columns {
                    cur_col++;
                    col_y = col_base_y;
                } else {
                    push_section_page(out, sec, cur_sec, out.pages.len, false);
                    cur_col = 0;
                    col_base_y = 0.0;
                    col_y = 0.0;
                    pg = out.pages[out.pages.len - 1];
                }
            }
            let x = pg.margin_left + (cur_col as f64) * (pg.column_width + sec.column_gap);
            let avail_now = max(1.0, pg.body_h - pg.footnote_h - sb.footnote_height);
            out.placements.push(SectionPlacement {
                block_id: sb.item.id,
                section_index: cur_sec,
                page_index: pg.page_index,
                column_index: cur_col,
                x: x,
                y: pg.body_y + col_y,
                width: pg.column_width,
                height: sb.item.height,
                overflow: col_y + sb.item.height > avail_now,
            });
            pg.placement_count++;
            pg.footnote_h += sb.footnote_height;
            out.pages[out.pages.len - 1] = pg;
            col_y += sb.item.height;
        }

        if sb.item.break_after {
            push_section_page(out, sec, cur_sec, out.pages.len, false);
            cur_col = 0;
            col_base_y = 0.0;
            col_y = 0.0;
        }
    }
    return true;
}
