// Controlled KGPUI spreadsheet. The grid and native hit testing use the same
// logical-pixel cell pitch. The sheet tabs and status share one footer.
namespace koffice_surface;
import std;
import fmt;
import koffice_raster;
import kgpui;
import koffice_xlsx;
import koffice_formula;
import koffice_policy;
import .office_ribbon;
import .scrollbar;
import .sheet_grid;
import .sheet_ribbon;

const GRID_LEFT: i64 = 42;
const GRID_HEADER: i64 = 22;
const GRID_MIN_COLS: i64 = 12;
const CELL_WIDTH: i64 = 97;
const CELL_HEIGHT: i64 = 25;
const SHEET_BAR_HEIGHT: i64 = 24;

struct CellInput {
    active: bool = false,
    changed: bool = false,
    prior_dirty: bool = false,
    text: u8[..256] = "",
    caret: i64 = 0,
    anchor: i64 = 0,
}

struct SpreadsheetSurfaceSpec {
    input: CellInput = CellInput { .. },
    origin: SheetOrigin = SheetOrigin { .. },
    width: i64 = 1280,
    height: i64 = 800,
    zoom_pct: i64 = 100,
    theme_mode: i64 = kgpui_theme::THEME_LIGHT,
    ribbon_collapsed: bool = false,
    ribbon_tab: i64 = 0,
    ribbon_scroll: i64 = 0,
    alignment_enabled: bool = true,
    format_focus: bool = false,
    active_row: i64 = 0,
    active_col: i64 = 0,
    range_row: i64 = -1,
    range_col: i64 = -1,
    filter_col: i64 = -1,
    show_table_tab: bool = false,
    crosshair_mode: bool = false,
    english: bool = false,
    resize_guide_x: i64 = -1,
    resize_guide_y: i64 = -1,
}

// A newly opened worksheet has at least twelve columns. Show the trailing
// partial column on narrow displays and grow the extent with the used range.
fn sheet_column_count(width: i64, calc: const formula::Workbook&, sheet_id: i64) -> i64 {
    let visible = max(0, (width - GRID_LEFT + CELL_WIDTH - 1) / CELL_WIDTH);
    var extent = GRID_MIN_COLS;
    if visible <= extent { return visible; }
    for cell in calc.cells {
        if cell.sheet == sheet_id { extent = max(extent, cell.col + 1); }
        if extent >= visible { break; }
    }
    return min(visible, extent);
}

fn grid_first_row(lo: kgpui_layout::ChromeLayout) -> i64 {
    return lo.workspace.y + kgpui_theme::FORMULA_BAR_HEIGHT + GRID_HEADER;
}

fn draw_cell_entry(c: raster::Canvas&, input: CellInput, ink: raster::Rgba,
    x: i64, y: i64, end: i64, bottom: i64, font: i64) {
    if end <= x || bottom <= y { return; }
    let before = raster::measure_canvas_text(c,input.text[..input.caret],font);
    let left = min(x,end-2-before);
    let src = input.text[..];
    if input.anchor == input.caret && src.len >= 2 && src[0] == '=' {
        // WPS/Excel-style colored cell/range reference tokens inside the active formula bar
        let ref_colors: u32[4] = [0x2563EB, 0x16A34A, 0x9333EA, 0xEA580C];
        var ri_col = 0;
        var pen = left;
        var seg_start = 0;
        var fi = 1;
        while fi < src.len {
            let prev_ok = fi == 1 || !((src[fi - 1] >= 'A' && src[fi - 1] <= 'Z') ||
                                       (src[fi - 1] >= 'a' && src[fi - 1] <= 'z') ||
                                       (src[fi - 1] >= '0' && src[fi - 1] <= '9'));
            if prev_ok {
                let np, _, _, _, _ = parse_formula_ref(src, fi);
                if np > fi {
                    if fi > seg_start {
                        pen += raster::draw_text_clipped(c, pen, y, src[seg_start..fi], font, ink, x, y, end, bottom);
                    }
                    let rc = raster::hex(ref_colors[ri_col % 4]);
                    pen += raster::draw_text_clipped(c, pen, y, src[fi..np], font, rc, x, y, end, bottom);
                    ri_col++;
                    seg_start = np;
                    fi = np;
                    continue;
                }
            }
            fi++;
        }
        if seg_start < src.len {
            let _ = raster::draw_text_clipped(c, pen, y, src[seg_start..], font, ink, x, y, end, bottom);
        }
        raster::fill_rect(c,max(x,left+before),y,1,min(bottom-y,font+2),ink);
        return;
    }
    raster::draw_text_clipped(c,left,y,src,font,ink,x,y,end,bottom);
    if input.anchor != input.caret {
        let anchor = raster::measure_canvas_text(c,input.text[..input.anchor],font);
        let start = max(x,left+min(before,anchor));
        let limit = min(end,left+max(before,anchor));
        if limit > start {
            raster::fill_rect(c,start,y,limit-start,min(bottom-y,font+2),raster::hex(0x1764bc));
            raster::draw_text_clipped(c,left,y,src,font,raster::hex(0xffffff),start,y,limit,bottom);
        }
        return;
    }
    raster::fill_rect(c,max(x,left+before),y,1,min(bottom-y,font+2),ink);
}

// Parse one A1 or A1:B5 cell/range reference starting at `pos` inside a formula string.
// Returns (next_pos, r0, c0, r1, c1); next_pos == pos when no reference starts at `pos`.
fn parse_cell_token(src: const u8[:], pos: i64) -> i64, i64, i64 {
    var i = pos;
    if i < src.len && src[i] == '$' { i++; }
    let c_start = i;
    var col = 0;
    while i < src.len && ((src[i] >= 'A' && src[i] <= 'Z') || (src[i] >= 'a' && src[i] <= 'z')) {
        let ch = src[i];
        let v = if ch >= 'a' { ch - 'a' + 1 } else { ch - 'A' + 1 };
        col = col * 26 + v;
        i++;
        if i - c_start > 3 { return pos, -1, -1; }
    }
    if i == c_start || col <= 0 { return pos, -1, -1; }
    if i < src.len && src[i] == '$' { i++; }
    let r_start = i;
    var row = 0;
    while i < src.len && src[i] >= '0' && src[i] <= '9' {
        row = row * 10 + (src[i] - '0');
        i++;
        if i - r_start > 6 { return pos, -1, -1; }
    }
    if i == r_start || row <= 0 { return pos, -1, -1; }
    return i, row - 1, col - 1;
}

fn parse_formula_ref(src: const u8[:], pos: i64) -> i64, i64, i64, i64, i64 {
    let p1, r0, c0 = parse_cell_token(src, pos);
    if p1 == pos || r0 < 0 || c0 < 0 { return pos, -1, -1, -1, -1; }
    if p1 < src.len && src[p1] == ':' {
        let p2, r1, c1 = parse_cell_token(src, p1 + 1);
        if p2 > p1 + 1 && r1 >= 0 && c1 >= 0 {
            return p2, min(r0, r1), min(c0, c1), max(r0, r1), max(c0, c1);
        }
    }
    return p1, r0, c0, r0, c0;
}

fn formula_tooltip_hint(src: const u8[:]) -> const u8[:] {
    if src.len < 2 || src[0] != '=' { return ""; }
    var end = 1;
    while end < src.len && ((src[end] >= 'A' && src[end] <= 'Z') || (src[end] >= 'a' && src[end] <= 'z')) {
        end++;
    }
    if end <= 1 { return ""; }
    let fn_name = src[1..end];
    if fn_name == "SUM" || fn_name == "sum" { return "SUM(number1, [number2], ...)"; }
    if fn_name == "AVERAGE" || fn_name == "average" { return "AVERAGE(number1, [number2], ...)"; }
    if fn_name == "IF" || fn_name == "if" { return "IF(logical_test, value_if_true, [value_if_false])"; }
    if fn_name == "VLOOKUP" || fn_name == "vlookup" { return "VLOOKUP(lookup_value, table_array, col_index, [range_lookup])"; }
    if fn_name == "XLOOKUP" || fn_name == "xlookup" { return "XLOOKUP(lookup_value, lookup_array, return_array, [if_not_found])"; }
    if fn_name == "SUMIF" || fn_name == "sumif" { return "SUMIF(range, criteria, [sum_range])"; }
    if fn_name == "COUNTIF" || fn_name == "countif" { return "COUNTIF(range, criteria)"; }
    if fn_name == "COUNT" || fn_name == "count" { return "COUNT(value1, [value2], ...)"; }
    if fn_name == "MAX" || fn_name == "max" { return "MAX(number1, [number2], ...)"; }
    if fn_name == "MIN" || fn_name == "min" { return "MIN(number1, [number2], ...)"; }
    if fn_name == "INDEX" || fn_name == "index" { return "INDEX(array, row_num, [column_num])"; }
    if fn_name == "MATCH" || fn_name == "match" { return "MATCH(lookup_value, lookup_array, [match_type])"; }
    if fn_name == "ROUND" || fn_name == "round" { return "ROUND(number, num_digits)"; }
    return "";
}

fn draw_sheet_formula(c: raster::Canvas&, lo: kgpui_layout::ChromeLayout, pal: kgpui_theme::Palette,
    address: const u8[:], calc: const formula::Workbook&, idx: i64, input: CellInput) {
    let y = lo.workspace.y;
    let h = kgpui_theme::FORMULA_BAR_HEIGHT;
    let w = lo.viewport.w;
    let name_w = kgpui_theme::NAME_BOX_WIDTH;
    let edge = if pal.dark { raster::hex(0x3a414a) } else { raster::hex(0xe5e9e7) };
    raster::fill_rect(c, 0, y, w, h, if pal.dark { raster::hex(0x181c22) } else { raster::hex(0xfafcfb) });
    raster::fill_rect(c, 0, y + h - 1, w, 1, edge);
    raster::fill_rect(c, name_w - 1, y, 1, h, edge);
    raster::fill_rect(c, name_w + 38, y, 1, h, edge);
    let left = max(3, (name_w - 14 - raster::measure_canvas_text(c, address, 12)) / 2);
    raster::draw_text_clipped(c, left + 1, y + 4, address, 12, pal.ink, 0, y, name_w - 14, y + h);
    // Smooth anti-aliased Name Box dropdown chevron
    raster::draw_chevron(c, (name_w - 8) as f64, (y + 13) as f64, 3.0, raster::CHEVRON_DOWN, 1.2, pal.muted);
    if input.active {
        raster::draw_text(c, name_w + 6, y + 6, "✕", 11, pal.red);
        raster::draw_text(c, name_w + 22, y + 6, "✓", 12, pal.accent);
        draw_cell_entry(c,input,pal.ink,name_w+45,y+5,w-4,y+h,12);
        let hint = formula_tooltip_hint(input.text[..]);
        if hint.len > 0 && w >= 400 {
            let tw = min(w - name_w - 56, raster::measure_canvas_text(c, hint, 11) + 18);
            let tx = name_w + 45;
            let ty = y + h + 2;
            raster::fill_rounded_rect(c, tx, ty, tw, 22, 5, pal.panel);
            raster::stroke_rounded_rect(c, tx, ty, tw, 22, 5, 1, pal.accent);
            raster::draw_text_clipped(c, tx + 8, ty + 5, hint, 11, pal.accent, tx + 4, ty, tx + tw - 4, ty + 22);
        }
        return;
    }
    raster::draw_text(c, name_w + 12, y + 7, "fx", 14, pal.muted);
    if idx < 0 { return; }
    var text: u8[>..] = [];
    let cell = calc.cells[idx];
    if cell.has_formula {
        text.push('=');
        text.append(calc.formulas[cell.formula_off..cell.formula_off + cell.formula_len]);
    } else { formula::format_val(cell.cached, text); }
    raster::draw_text_clipped(c, name_w + 45, y + 5, text[..], 12, pal.ink, name_w + 43, y, w - 4, y + h);
}

fn grid_cell_font_px(pt: i64, zoom_pct: i64, base_font: i64) -> i64
    requires valid: zoom_pct >= 10 && zoom_pct <= 400 && base_font >= 6 && base_font <= 96
    ensures bounded: result >= 6 && result <= 96
{
    if pt <= 11 || pt > 72 { return base_font; }
    let scaled = raster::pt_to_px_zoomed(pt, zoom_pct);
    if scaled < 6 { return 6; }
    if scaled > 96 { return 96; }
    return scaled;
}

fn draw_grid_value(c: raster::Canvas&, row: GridBand, col: GridBand, value: formula::Value,
    alignment: xlsx::GridAlignment, style: xlsx::GridCellStyle, date_system: i64, zoom_pct: i64,
    base_font: i64, bottom: i64, default_ink: raster::Rgba, dark: bool, text: u8[>..]&, right_reserve: i64 = 0,
    overflow_right: i64 = 0) {
    if row.size < 3 || col.size < 4 { return; }
    text.clear();
    if !(value.kind == formula::VAL_NUMBER && style.num_fmt_id > 0 &&
         xlsx::format_grid_number(value.num, style.num_fmt_id, date_system, text)) {
        formula::format_val(value, text);
    }
    var font = grid_cell_font_px(style.font_size_pt, zoom_pct, base_font);
    var ink = default_ink;
    if style.text_set && !(dark && !style.fill_set && style.text_rgb == 0) {
        ink = raster::hex(style.text_rgb);
    } else if style.fill_set && !style.text_set {
        let fc = raster::hex(style.fill_rgb);
        let luma = ((fc.r as i64) * 299 + (fc.g as i64) * 587 + (fc.b as i64) * 114) / 1000;
        if dark && luma >= 150 { ink = raster::hex(0x171717); }
        else if !dark && luma < 115 { ink = raster::hex(0xFFFFFF); }
    }
    if !style.text_set && value.kind == formula::VAL_NUMBER && value.num < 0.0 &&
       (style.neg_red || style.num_fmt_id == 6 || style.num_fmt_id == 8 || style.num_fmt_id == 38 || style.num_fmt_id == 40) {
        ink = if dark { raster::hex(0xF87171) } else { raster::hex(0xDC2626) };
    }
    var h_align = alignment.horizontal;
    if h_align == 0 {
        if value.kind == formula::VAL_NUMBER { h_align = 3; }
        else if value.kind == formula::VAL_BOOL || value.kind == formula::VAL_ERROR { h_align = 2; }
    }
    let avail_w = max(4, col.size - right_reserve);
    let inset = if right_reserve > 0 { 3 } else { max(2, (font * 4 + 7) / 14) };
    var tw = raster::measure_canvas_text(c, text[..], font);
    if alignment.shrink_to_fit && !alignment.wrap_text {
        while tw > avail_w - inset * 2 && font > 8 {
            font--;
            tw = raster::measure_canvas_text(c, text[..], font);
        }
    }
    if value.kind == formula::VAL_NUMBER && tw > avail_w - 2 && col.size < 64 && avail_w >= 18 {
        text.clear();
        text.append("###");
        tw = raster::measure_canvas_text(c, text[..], font);
    }
    if right_reserve > 0 && tw > avail_w - inset - 2 && font > 10 {
        font = max(10, font - 2);
        tw = raster::measure_canvas_text(c, text[..], font);
    }
    let ind_px = if alignment.indent > 0 { min(max(0, avail_w / 2), alignment.indent * 10) } else { 0 };
    var x = col.pos + inset + (if h_align <= 1 { ind_px } else { 0 });
    if h_align >= 2 {
        let slack = avail_w - tw;
        x = col.pos + (if h_align == 2 { max(inset, slack / 2) } else { max(inset, slack - inset - ind_px) });
    }
    var y = row.pos + max(1, row.size - font - (font * 8 + 7) / 14);
    if alignment.vertical == 1 { y = row.pos + 1; }
    else if alignment.vertical == 2 || (alignment.vertical == 0 && row.size >= font + 10) {
        y = row.pos + (row.size - font - 2) / 2;
    } else if alignment.vertical == 3 { y = row.pos + row.size - font - 4; }
    let clip_b = min(row.pos + row.size, bottom);
    var clip_r = max(col.pos + 2, col.pos + avail_w - 1);
    if h_align <= 1 && value.kind == formula::VAL_TEXT && right_reserve == 0 && overflow_right > clip_r {
        clip_r = overflow_right;
    }
    // Support explicit multi-line cell text ('\n') with proper vertical alignment
    var nl_pos = -1;
    for ci in text.len { if text[ci] == '\n' { nl_pos = ci; break; } }
    if nl_pos >= 0 && row.size >= font * 2 {
        let line_h = font + 3;
        var lines_n = 1;
        for ch in text[..] { if ch == '\n' { lines_n++; } }
        let total_h = lines_n * line_h;
        var ly = row.pos + 2;
        if alignment.vertical == 2 || alignment.vertical == 0 { ly = row.pos + max(1, (row.size - total_h) / 2); }
        else if alignment.vertical == 3 { ly = row.pos + max(1, row.size - total_h - 2); }
        var lstart = 0;
        for pos in text.len + 1 {
            if pos < text.len && text[pos] != '\n' { continue; }
            let seg = text[lstart..pos];
            let sw_l = raster::measure_canvas_text(c, seg, font);
            var lx = col.pos + inset;
            if h_align == 2 { lx = col.pos + max(inset, (avail_w - sw_l) / 2); }
            else if h_align == 3 { lx = col.pos + max(inset, avail_w - sw_l - inset); }
            if ly < clip_b {
                raster::draw_text_clipped(c, lx, ly, seg, font, ink,
                    col.pos + 2, row.pos + 1, clip_r, clip_b, style.bold, style.italic);
            }
            ly += line_h;
            lstart = pos + 1;
        }
        return;
    }
    // Vertical stacked text (textRotation="255" or steep vertical header 75..180)
    if (alignment.text_rotation == 255 || (alignment.text_rotation >= 75 && alignment.text_rotation <= 180)) &&
        row.size >= font * 2 && text.len > 0 {
        var vstops: i64[>..] = [];
        grapheme::offsets(text[..], vstops);
        let n_ch = max(0, vstops.len - 1);
        if n_ch > 0 {
            let v_step = font + 2;
            let total_vh = n_ch * v_step;
            var vy = row.pos + 2;
            if alignment.vertical == 2 || alignment.vertical == 0 { vy = row.pos + max(2, (row.size - total_vh) / 2); }
            else if alignment.vertical == 3 { vy = row.pos + max(2, row.size - total_vh - 2); }
            for vi in n_ch {
                if vy >= clip_b { break; }
                let gch = text[vstops[vi]..vstops[vi + 1]];
                let gw = raster::measure_canvas_text(c, gch, font);
                var gx = col.pos + max(2, (avail_w - gw) / 2);
                if h_align == 1 { gx = col.pos + inset; }
                else if h_align == 3 { gx = col.pos + max(inset, avail_w - gw - inset); }
                raster::draw_text_clipped(c, gx, vy, gch, font, ink,
                    col.pos + 2, row.pos + 1, clip_r, clip_b, style.bold, style.italic);
                vy += v_step;
            }
            return;
        }
    }
    // Soft-wrap long cell text when wrap_text is enabled and row height accommodates multiple lines
    if alignment.wrap_text && tw > avail_w - inset * 2 && avail_w > inset * 2 + 8 && row.size >= font * 2 {
        let max_lw = avail_w - inset * 2;
        let line_h = font + 3;
        var stops: i64[>..] = [];
        grapheme::offsets(text[..], stops);
        var l_starts: i64[>..] = [0];
        var l_ends: i64[>..] = [];
        var cur_s = 0;
        var prev_s = 0;
        for stp in stops {
            if stp == 0 { continue; }
            if raster::measure_canvas_text(c, text[cur_s..stp], font) > max_lw && prev_s > cur_s {
                l_ends.push(prev_s);
                cur_s = prev_s;
                l_starts.push(cur_s);
            }
            prev_s = stp;
        }
        l_ends.push(text.len);
        let total_h = l_ends.len * line_h;
        var ly = row.pos + 2;
        if alignment.vertical == 2 || alignment.vertical == 0 { ly = row.pos + max(1, (row.size - total_h) / 2); }
        else if alignment.vertical == 3 { ly = row.pos + max(1, row.size - total_h - 2); }
        for li in l_ends.len {
            if ly >= clip_b { break; }
            let seg = text[l_starts[li]..l_ends[li]];
            let sw_l = raster::measure_canvas_text(c, seg, font);
            var lx = col.pos + inset;
            if h_align == 2 { lx = col.pos + max(inset, (avail_w - sw_l) / 2); }
            else if h_align == 3 { lx = col.pos + max(inset, avail_w - sw_l - inset); }
            raster::draw_text_clipped(c, lx, ly, seg, font, ink,
                col.pos + 2, row.pos + 1, clip_r, clip_b, style.bold, style.italic);
            ly += line_h;
        }
        return;
    }
    raster::draw_text_clipped(c, x, y, text[..], font, ink,
        col.pos + 2, row.pos + 1, clip_r, clip_b, style.bold, style.italic);
    if style.underline && tw > 0 {
        let uy = y + font + 1;
        if uy < clip_b {
            let ux = max(col.pos + 2, x);
            let uw = min(clip_r, x + tw) - ux;
            if uw > 0 { raster::fill_rect(c, ux, uy, uw, 1, ink); }
        }
    }
    if style.strike && tw > 0 {
        let sy = y + font / 2;
        if sy >= row.pos + 1 && sy < clip_b {
            let sx = max(col.pos + 2, x);
            let sw = min(clip_r, x + tw) - sx;
            if sw > 0 { raster::fill_rect(c, sx, sy, sw, 1, ink); }
        }
    }
}

fn is_autofilter_header(model: const xlsx::SpreadsheetModel&, row: i64, col: i64) -> bool {
    for af in model.auto_filters {
        if af.sheet == model.active_sheet && row == af.r0 && col >= af.c0 && col <= af.c1 {
            return true;
        }
    }
    return false;
}

fn apply_cond_formats(model: const xlsx::SpreadsheetModel&, calc: const formula::Workbook&,
    row: i64, col: i64, st: xlsx::GridCellStyle&) {
    if model.cond_formats.len == 0 { return; }
    let idx = formula::find_cell(calc, model.active_sheet, row, col);
    if idx < 0 { return; }
    let v = calc.cells[idx].cached;
    let is_num = v.kind == formula::VAL_NUMBER;
    for cf in model.cond_formats {
        if cf.sheet != model.active_sheet { continue; }
        if row < cf.r0 || row > cf.r1 || col < cf.c0 || col > cf.c1 { continue; }
        if xlsx::eval_cond_format(cf, v.num, is_num, v.text[..]) {
            if cf.fill_set { st.fill_set = true; st.fill_rgb = cf.fill_rgb; }
            if cf.text_set { st.text_set = true; st.text_rgb = cf.text_rgb; }
            return;
        }
    }
}

fn cf_range_bounds(calc: const formula::Workbook&, sheet: i64, r0: i64, c0: i64, r1: i64, c1: i64) -> f64, f64, bool {
    var min_v = 0.0;
    var max_v = 0.0;
    var found = false;
    var scanned = 0;
    for r in r0..r1 + 1 {
        for col in c0..c1 + 1 {
            if scanned >= 256 { return min_v, max_v, found; }
            scanned++;
            let idx = formula::find_cell(calc, sheet, r, col);
            if idx < 0 || calc.cells[idx].cached.kind != formula::VAL_NUMBER { continue; }
            let v = calc.cells[idx].cached.num;
            if !found { min_v = v; max_v = v; found = true; }
            else {
                if v < min_v { min_v = v; }
                if v > max_v { max_v = v; }
            }
        }
    }
    return min_v, max_v, found;
}

fn draw_sheet_grid(c: raster::Canvas&, lo: kgpui_layout::ChromeLayout, pal: kgpui_theme::Palette,
    spec: SpreadsheetSurfaceSpec, model: const xlsx::SpreadsheetModel&, calc: const formula::Workbook&) {
    let top = lo.workspace.y + kgpui_theme::FORMULA_BAR_HEIGHT;
    let first = grid_first_row(lo);
    let bottom = lo.status_bar.y - SHEET_BAR_HEIGHT;
    let w = lo.viewport.w;
    if top >= bottom { return; }
    var rows: GridBand[>..] = [];
    var cols: GridBand[>..] = [];
    grid_layout_at(lo,model,calc,spec.zoom_pct,spec.origin,rows,cols);
    let end = if cols.len == 0 { GRID_LEFT } else { cols[cols.len-1].pos+cols[cols.len-1].size };
    if pal.dark { raster::fill_rect(c, 0, top, end + 1, bottom - top, raster::hex(0x171717)); }
    let line = if pal.dark { raster::hex(0x313131) } else { raster::hex(0xdfdfdf) };
    let ink = if pal.dark { raster::hex(0xe8e8e8) } else { raster::hex(0x000000) };
    let header = if pal.dark { raster::hex(0x1d1d1d) } else { raster::hex(0xededed) };
    let shade = if pal.dark { raster::rgba(46, 160, 108, 48) } else { raster::rgba(16, 124, 65, 34) };
    let target_col = if spec.input.active || spec.range_col < 0 { spec.active_col } else { spec.range_col };
    let target_row = if spec.input.active || spec.range_row < 0 { spec.active_row } else { spec.range_row };
    var left = min(spec.active_col,target_col);
    var right = max(spec.active_col,target_col);
    var upper = min(spec.active_row,target_row);
    var lower = max(spec.active_row,target_row);
    var single_cell = (left == right && upper == lower);
    if single_cell {
        let mi = xlsx::find_merge(model, model.active_sheet, upper, left);
        if mi >= 0 {
            let mr = model.merges[mi];
            upper = mr.r0; lower = mr.r1; left = mr.c0; right = mr.c1;
        }
    }
    let ax,sw = grid_span(cols[..],left,right,GRID_LEFT);
    let ay,sh = grid_span(rows[..],upper,lower,first);
    let visible = sw > 0 && sh > 0;

    // 1. WPS Reading Crosshair Highlight (高亮行列模式) painted BEFORE explicit fills so styled headers keep exact colors.
    if spec.crosshair_mode && visible {
        let cross_bg = if pal.dark { raster::rgba(46, 160, 108, 34) } else { raster::rgba(16, 124, 65, 22) };
        raster::fill_rect(c, GRID_LEFT + 1, ay + 1, max(0, end - GRID_LEFT), max(0, min(sh, bottom - ay) - 1), cross_bg);
        raster::fill_rect(c, ax + 1, first + 1, max(0, sw - 1), max(0, bottom - first - 1), cross_bg);
    }
    // Paint per-cell solid fills before gridlines so non-merged data rows keep subtle gridlines.
    for row in rows {
        for col in cols {
            var st = xlsx::grid_cell_style(model, model.active_sheet, row.index, col.index);
            apply_cond_formats(model, calc, row.index, col.index, st);
            if st.fill_set {
                let fy = row.pos + 1;
                let fh = min(row.pos + row.size, bottom) - fy;
                if fh > 0 && col.size > 1 {
                    raster::fill_rect(c, col.pos + 1, fy, col.size - 1, fh, raster::hex(st.fill_rgb));
                }
            } else if model.table_bands.len > 0 {
                for tb in model.table_bands {
                    if tb.sheet == model.active_sheet && tb.banded_rows &&
                        row.index > tb.r0 && row.index <= tb.r1 &&
                        col.index >= tb.c0 && col.index <= tb.c1 && ((row.index - tb.r0) % 2) == 0 {
                        let fy = row.pos + 1;
                        let fh = min(row.pos + row.size, bottom) - fy;
                        if fh > 0 && col.size > 1 {
                            let zbg = if pal.dark { raster::hex(0x1E242B) } else { raster::hex(0xF8FAFC) };
                            raster::fill_rect(c, col.pos + 1, fy, col.size - 1, fh, zbg);
                        }
                        break;
                    }
                }
            }
            // Conditional Formatting Data Bars & Color Scales (WPS gradient / smooth interpolation)
            if model.cond_formats.len > 0 {
                let cidx = formula::find_cell(calc, model.active_sheet, row.index, col.index);
                if cidx >= 0 && calc.cells[cidx].cached.kind == formula::VAL_NUMBER {
                    let cval = calc.cells[cidx].cached.num;
                    for cf in model.cond_formats {
                        if cf.sheet != model.active_sheet { continue; }
                        if row.index < cf.r0 || row.index > cf.r1 || col.index < cf.c0 || col.index > cf.c1 { continue; }
                        let denom = if cf.threshold > 0.0 { cf.threshold } else { 100.0 };
                        let r_min, r_max, r_ok = cf_range_bounds(calc, model.active_sheet, cf.r0, cf.c0, cf.r1, cf.c1);
                        let frac = if r_ok && r_max > r_min {
                            clamp((cval - r_min) / (r_max - r_min), 0.0, 1.0)
                        } else {
                            clamp(cval / denom, 0.0, 1.0)
                        };
                        if cf.kind == xlsx::CF_DATA_BAR {
                            let max_abs = max(abs(r_min), abs(r_max));
                            let bar_denom = if r_ok && r_max > r_min && max_abs > 0.0 { max_abs } else { denom };
                            let mag_frac = clamp(abs(cval) / bar_denom, 0.0, 1.0);
                            let bw = trunc(((col.size - 6) as f64) * mag_frac) as i64;
                            let bh = min(row.pos + row.size - 3, bottom - 2) - (row.pos + 3);
                            if bw >= 2 && bh >= 4 {
                                let bar_c = if cval < 0.0 { raster::hex(0xEF4444) } else { raster::hex(cf.fill_rgb) };
                                let end_c = raster::rgba(bar_c.r, bar_c.g, bar_c.b, 95);
                                raster::fill_rect_gradient(c, col.pos + 3, row.pos + 3, bw, bh, bar_c, end_c, false);
                                raster::stroke_rect(c, col.pos + 3, row.pos + 3, bw, bh, 1, bar_c);
                            }
                            break;
                        } else if cf.kind == xlsx::CF_COLOR_SCALE {
                            let lo_c = if pal.dark { raster::hex(0x7F1D1D) } else { raster::hex(0xF8696B) };
                            let mid_c = if pal.dark { raster::hex(0x713F12) } else { raster::hex(0xFFEB84) };
                            let hi_c = if pal.dark { raster::hex(0x14532D) } else { raster::hex(0x63BE7B) };
                            var c0 = lo_c;
                            var c1 = mid_c;
                            var seg_p = 0;
                            if frac < 0.5 {
                                seg_p = clamp(trunc(frac * 200.0 + 0.5) as i64, 0, 100);
                            } else {
                                c0 = mid_c;
                                c1 = hi_c;
                                seg_p = clamp(trunc((frac - 0.5) * 200.0 + 0.5) as i64, 0, 100);
                            }
                            let cr = raster::lerp_channel(c0.r, c1.r, seg_p, 100);
                            let cg = raster::lerp_channel(c0.g, c1.g, seg_p, 100);
                            let cb = raster::lerp_channel(c0.b, c1.b, seg_p, 100);
                            let fy = row.pos + 1;
                            let fh = min(row.pos + row.size, bottom) - fy;
                            if fh > 0 && col.size > 1 {
                                raster::fill_rect(c, col.pos + 1, fy, col.size - 1, fh, raster::rgb(cr, cg, cb));
                            }
                            break;
                        } else if cf.kind == xlsx::CF_ICON_SET {
                            let ic_c = if frac >= 0.67 { raster::hex(0x16A34A) }
                                       else if frac >= 0.33 { raster::hex(0xEAB308) }
                                       else { raster::hex(0xDC2626) };
                            let icy = row.pos + row.size / 2;
                            if icy + 4 < bottom && col.size >= 18 {
                                var icp = raster::Path2D { .. };
                                let icx = (col.pos + 9) as f64;
                                let icyf = icy as f64;
                                if cf.icon_style == 1 {
                                    if frac >= 0.67 {
                                        raster::path_move_to(icp, icx, icyf - 4.5);
                                        raster::path_line_to(icp, icx + 4.5, icyf + 0.5);
                                        raster::path_line_to(icp, icx + 1.8, icyf + 0.5);
                                        raster::path_line_to(icp, icx + 1.8, icyf + 4.5);
                                        raster::path_line_to(icp, icx - 1.8, icyf + 4.5);
                                        raster::path_line_to(icp, icx - 1.8, icyf + 0.5);
                                        raster::path_line_to(icp, icx - 4.5, icyf + 0.5);
                                        raster::path_close(icp);
                                    } else if frac >= 0.33 {
                                        raster::path_move_to(icp, icx + 4.5, icyf);
                                        raster::path_line_to(icp, icx - 0.5, icyf - 4.0);
                                        raster::path_line_to(icp, icx - 0.5, icyf - 1.5);
                                        raster::path_line_to(icp, icx - 4.5, icyf - 1.5);
                                        raster::path_line_to(icp, icx - 4.5, icyf + 1.5);
                                        raster::path_line_to(icp, icx - 0.5, icyf + 1.5);
                                        raster::path_line_to(icp, icx - 0.5, icyf + 4.0);
                                        raster::path_close(icp);
                                    } else {
                                        raster::path_move_to(icp, icx, icyf + 4.5);
                                        raster::path_line_to(icp, icx + 4.5, icyf - 0.5);
                                        raster::path_line_to(icp, icx + 1.8, icyf - 0.5);
                                        raster::path_line_to(icp, icx + 1.8, icyf - 4.5);
                                        raster::path_line_to(icp, icx - 1.8, icyf - 4.5);
                                        raster::path_line_to(icp, icx - 1.8, icyf - 0.5);
                                        raster::path_line_to(icp, icx - 4.5, icyf - 0.5);
                                        raster::path_close(icp);
                                    }
                                } else {
                                    raster::path_circle(icp, icx, icyf, 4.0, 14);
                                }
                                raster::fill_path(c, icp, ic_c, raster::FILL_NONZERO);
                            }
                            break;
                        }
                    }
                }
            }
        }
    }

    raster::fill_rect(c, 0, first, end + 1, 1, line);
    raster::fill_rect(c, GRID_LEFT, top, 1, bottom - top, line);
    let show_grid = xlsx::sheet_shows_gridlines(model, model.active_sheet);
    var text: u8[>..] = [];
    let hdr_act_bg = if pal.dark { raster::hex(0x1e3329) } else { raster::hex(0xe6f4ec) };
    for col in cols {
        let x = col.pos;
        raster::fill_rect(c, x + col.size, top, 1, if show_grid { bottom - top } else { GRID_HEADER }, line);
        let col_act = col.index >= left && col.index <= right;
        if col_act {
            raster::fill_rect(c, x + 1, top, col.size - 1, GRID_HEADER, hdr_act_bg);
            raster::fill_rect(c, x + 1, first - 2, col.size - 1, 2, pal.accent);
        }
        text.clear();
        xlsx_ops::col_to_letters(col.index, text);
        let tx = x + (col.size - raster::measure_canvas_text(c, text[..], 14)) / 2 + 1;
        raster::draw_text_clipped(c, tx, top + 2, text[..], 14, if col_act { pal.accent } else { ink }, x+1, top, x+col.size, first, col_act, false);
    }
    let font = max(6,(14*spec.zoom_pct+50)/100);
    for row in rows {
        let y = row.pos;
        let row_act = row.index >= upper && row.index <= lower;
        if row_act {
            raster::fill_rect(c, 0, y + 1, GRID_LEFT, row.size - 1, hdr_act_bg);
            raster::fill_rect(c, GRID_LEFT - 2, y + 1, 2, row.size - 1, pal.accent);
        }
        raster::fill_rect(c, 0, y + row.size, if show_grid { end + 1 } else { GRID_LEFT }, 1, line);
        text.clear();
        format(text, row.index + 1);
        let tx = (GRID_LEFT - raster::measure_canvas_text(c, text[..], 14)) / 2 + 1;
        raster::draw_text_clipped(c, tx, y + (row.size-18)/2, text[..], 14, if row_act { pal.accent } else { ink }, 0, y+1, GRID_LEFT, min(y+row.size,bottom), row_act, false);
    }

    // 2. Paint merged cell regions after gridlines so interior gridlines are cleanly erased.
    for mr in model.merges {
        if mr.sheet != model.active_sheet { continue; }
        let mx, mw = grid_span(cols[..], mr.c0, mr.c1, GRID_LEFT);
        let my, mh = grid_span(rows[..], mr.r0, mr.r1, first);
        if mw <= 1 || mh <= 1 { continue; }
        let mh_clip = min(my + mh, bottom) - (my + 1);
        if mh_clip <= 0 { continue; }
        let st = xlsx::grid_cell_style(model, model.active_sheet, mr.r0, mr.c0);
        let bg = if st.fill_set { raster::hex(st.fill_rgb) } else { pal.page_sheet };
        raster::fill_rect(c, mx + 1, my + 1, mw - 1, mh_clip, bg);
    }

    // 3. Paint explicit cell borders (thin / medium-thick / accounting double / dashed + diagonals).
    for row in rows {
        for col in cols {
            let st = xlsx::grid_cell_style(model, model.active_sheet, row.index, col.index);
            if st.border_mask == 0 { continue; }
            let bc = if !pal.dark && (st.border_rgb == 0xCBD5E1 || st.border_rgb == 0xC8CDD0) {
                raster::hex(0x94A3B8)
            } else { raster::hex(st.border_rgb) };
            let y1 = min(row.pos + row.size, bottom);
            let h_span = max(0, y1 - row.pos + 1);
            let thick = if st.border_style == 1 { 2 } else { 1 };
            if st.border_style == 3 {
                if (st.border_mask & 1) != 0 {
                    var dx = col.pos; while dx <= col.pos + col.size { raster::fill_rect(c, dx, row.pos, min(4, col.pos + col.size - dx + 1), 1, bc); dx += 7; }
                }
                if (st.border_mask & 4) != 0 && y1 <= bottom {
                    var dx = col.pos; while dx <= col.pos + col.size { raster::fill_rect(c, dx, y1, min(4, col.pos + col.size - dx + 1), 1, bc); dx += 7; }
                }
                if (st.border_mask & 2) != 0 {
                    var dy = row.pos; while dy < y1 { raster::fill_rect(c, col.pos + col.size, dy, 1, min(4, y1 - dy), bc); dy += 7; }
                }
                if (st.border_mask & 8) != 0 {
                    var dy = row.pos; while dy < y1 { raster::fill_rect(c, col.pos, dy, 1, min(4, y1 - dy), bc); dy += 7; }
                }
            } else {
                if (st.border_mask & 1) != 0 {
                    raster::fill_rect(c, col.pos, row.pos, col.size + 1, thick, bc);
                    if st.border_style == 2 && row.pos + 2 < y1 { raster::fill_rect(c, col.pos, row.pos + 2, col.size + 1, 1, bc); }
                }
                if (st.border_mask & 2) != 0 {
                    raster::fill_rect(c, col.pos + col.size - (thick - 1), row.pos, thick, h_span, bc);
                    if st.border_style == 2 && col.size > 3 { raster::fill_rect(c, col.pos + col.size - 2, row.pos, 1, h_span, bc); }
                }
                if (st.border_mask & 4) != 0 && y1 <= bottom {
                    raster::fill_rect(c, col.pos, y1 - (thick - 1), col.size + 1, thick, bc);
                    if st.border_style == 2 && y1 - 2 > row.pos { raster::fill_rect(c, col.pos, y1 - 2, col.size + 1, 1, bc); }
                }
                if (st.border_mask & 8) != 0 {
                    raster::fill_rect(c, col.pos, row.pos, thick, h_span, bc);
                    if st.border_style == 2 && col.size > 3 { raster::fill_rect(c, col.pos + 2, row.pos, 1, h_span, bc); }
                }
            }
            if (st.border_mask & 16) != 0 && y1 > row.pos + 2 && col.size > 2 {
                raster::draw_line(c, col.pos + 1, y1 - 1, col.pos + col.size - 1, row.pos + 1, bc);
            }
            if (st.border_mask & 32) != 0 && y1 > row.pos + 2 && col.size > 2 {
                raster::draw_line(c, col.pos + 1, row.pos + 1, col.pos + col.size - 1, y1 - 1, bc);
            }
        }
    }

    // 4. Translucent selection tint for multi-cell selections (keep single cell/merge fill crisp).
    if visible && !single_cell {
        let sh_clip = min(ay + sh, bottom) - (ay + 1);
        if sh_clip > 0 && sw > 1 {
            raster::fill_rect(c, ax + 1, ay + 1, sw - 1, sh_clip, shade);
        }
    }
    // Bottom-right Fill Handle square (填充柄) on selection rectangle.
    if visible && ay + sh <= bottom && ax + sw < w {
        raster::fill_rect(c, ax + sw - 3, ay + sh - 3, 7, 7, raster::rgb(255, 255, 255));
        raster::fill_rect(c, ax + sw - 2, ay + sh - 2, 5, 5, pal.accent);
    }

    // 4b. Colored Grid Reference Highlighting when editing a formula (matching WPS/Excel).
    if spec.input.active && spec.input.text.len >= 2 && spec.input.text[0] == '=' {
        let ref_colors: u32[4] = [0x2563EB, 0x16A34A, 0x9333EA, 0xEA580C];
        var ri_col = 0;
        var fi = 1;
        while fi < spec.input.text.len {
            let prev_ok = fi == 1 || !((spec.input.text[fi - 1] >= 'A' && spec.input.text[fi - 1] <= 'Z') ||
                                       (spec.input.text[fi - 1] >= 'a' && spec.input.text[fi - 1] <= 'z') ||
                                       (spec.input.text[fi - 1] >= '0' && spec.input.text[fi - 1] <= '9'));
            if prev_ok {
                let np, rr0, cc0, rr1, cc1 = parse_formula_ref(spec.input.text[..], fi);
                if np > fi {
                    let rx, rw = grid_span(cols[..], cc0, cc1, GRID_LEFT);
                    let ry, rh = grid_span(rows[..], rr0, rr1, first);
                    let rh_clip = min(ry + rh, bottom) - ry;
                    if rw > 1 && rh_clip > 1 {
                        let rc = raster::hex(ref_colors[ri_col % 4]);
                        raster::fill_rect(c, rx + 1, ry + 1, rw - 1, rh_clip - 1, raster::rgba(rc.r, rc.g, rc.b, 28));
                        raster::stroke_rect(c, rx, ry, rw + 1, rh_clip + 1, 2, rc);
                        // Formula precedent trace arrow from reference origin dot toward active formula cell
                        if visible && (rx + rw < ax || rx > ax + sw || ry + rh_clip < ay || ry > ay + sh) {
                            let sx_t = (rx + 5) as f64;
                            let sy_t = (ry + min(10, rh_clip / 2)) as f64;
                            let ex_t = (ax + sw / 2) as f64;
                            let ey_t = (ay + sh / 2) as f64;
                            var ddot = raster::Path2D { .. };
                            raster::path_circle(ddot, sx_t, sy_t, 2.5, 10);
                            raster::fill_path(c, ddot, rc, raster::FILL_NONZERO);
                            var tline = raster::Path2D { .. };
                            raster::path_move_to(tline, sx_t, sy_t);
                            raster::path_line_to(tline, ex_t, ey_t);
                            raster::stroke_path_styled(c, tline, 1.1, raster::rgba(rc.r, rc.g, rc.b, 150), raster::CAP_ROUND, raster::JOIN_ROUND, 0.0, 0.0);
                        }
                    }
                    ri_col++;
                    fi = np;
                    continue;
                }
            }
            fi++;
        }
    }

    // 5. Render cell values (expanding merged origin cells to full merged span, skipping covered cells).
    if calc.cells.len < rows.len*cols.len {
        for cell in calc.cells {
            if cell.sheet != model.active_sheet { continue; }
            let mi = xlsx::find_merge(model, model.active_sheet, cell.row, cell.col);
            var rb = GridBand { index: cell.row, pos: 0, size: 0 };
            var cb = GridBand { index: cell.col, pos: 0, size: 0 };
            if mi >= 0 {
                let mr = model.merges[mi];
                if cell.row != mr.r0 || cell.col != mr.c0 { continue; }
                let mx, mw = grid_span(cols[..], mr.c0, mr.c1, GRID_LEFT);
                let my, mh = grid_span(rows[..], mr.r0, mr.r1, first);
                if mw <= 0 || mh <= 0 { continue; }
                rb = GridBand { index: mr.r0, pos: my, size: mh };
                cb = GridBand { index: mr.c0, pos: mx, size: mw };
            } else {
                let r = grid_band_at(rows[..],cell.row);
                let k = grid_band_at(cols[..],cell.col);
                if r >= rows.len || k >= cols.len || rows[r].index != cell.row || cols[k].index != cell.col { continue; }
                rb = rows[r];
                cb = cols[k];
            }
            let alignment = xlsx::grid_alignment(model,model.active_sheet,cell.row,cell.col);
            var style = xlsx::grid_cell_style(model,model.active_sheet,cell.row,cell.col);
            apply_cond_formats(model, calc, cell.row, cell.col, style);
            let af_pad = if mi < 0 && is_autofilter_header(model, cell.row, cell.col) { 18 } else { 0 };
            var ov_r = cb.pos + cb.size - 1;
            if mi < 0 && af_pad == 0 && cell.cached.kind == formula::VAL_TEXT {
                var nc = grid_band_at(cols[..], cell.col) + 1;
                while nc < cols.len {
                    let ncol = cols[nc].index;
                    if formula::find_cell(calc, model.active_sheet, cell.row, ncol) >= 0 { break; }
                    if xlsx::find_merge(model, model.active_sheet, cell.row, ncol) >= 0 { break; }
                    let nst = xlsx::grid_cell_style(model, model.active_sheet, cell.row, ncol);
                    if nst.fill_set { break; }
                    ov_r = cols[nc].pos + cols[nc].size - 1;
                    nc++;
                }
            }
            draw_grid_value(c,rb,cb,cell.cached,alignment,style,model.date_system,spec.zoom_pct,font,bottom,ink,pal.dark,text,af_pad,ov_r);
        }
    } else {
        for row in rows {
            for col in cols {
                let mi = xlsx::find_merge(model, model.active_sheet, row.index, col.index);
                var rb = row;
                var cb = col;
                if mi >= 0 {
                    let mr = model.merges[mi];
                    if row.index != mr.r0 || col.index != mr.c0 { continue; }
                    let mx, mw = grid_span(cols[..], mr.c0, mr.c1, GRID_LEFT);
                    let my, mh = grid_span(rows[..], mr.r0, mr.r1, first);
                    if mw <= 0 || mh <= 0 { continue; }
                    rb = GridBand { index: mr.r0, pos: my, size: mh };
                    cb = GridBand { index: mr.c0, pos: mx, size: mw };
                }
                let n = formula::find_cell(calc, model.active_sheet, row.index, col.index);
                if n >= 0 {
                    let alignment = xlsx::grid_alignment(model,model.active_sheet,row.index,col.index);
                    var style = xlsx::grid_cell_style(model,model.active_sheet,row.index,col.index);
                    apply_cond_formats(model, calc, row.index, col.index, style);
                    let af_pad = if mi < 0 && is_autofilter_header(model, row.index, col.index) { 18 } else { 0 };
                    var ov_r = cb.pos + cb.size - 1;
                    if mi < 0 && af_pad == 0 && calc.cells[n].cached.kind == formula::VAL_TEXT {
                        var nc = grid_band_at(cols[..], col.index) + 1;
                        while nc < cols.len {
                            let ncol = cols[nc].index;
                            if formula::find_cell(calc, model.active_sheet, row.index, ncol) >= 0 { break; }
                            if xlsx::find_merge(model, model.active_sheet, row.index, ncol) >= 0 { break; }
                            let nst = xlsx::grid_cell_style(model, model.active_sheet, row.index, ncol);
                            if nst.fill_set { break; }
                            ov_r = cols[nc].pos + cols[nc].size - 1;
                            nc++;
                        }
                    }
                    draw_grid_value(c,rb,cb,calc.cells[n].cached,alignment,style,model.date_system,spec.zoom_pct,font,bottom,ink,pal.dark,text,af_pad,ov_r);
                }
            }
        }
    }

    // 5b. Paint AutoFilter header dropdown buttons (matching WPS/Excel).
    for af in model.auto_filters {
        if af.sheet != model.active_sheet { continue; }
        let ri = grid_band_at(rows[..], af.r0);
        if ri >= rows.len || rows[ri].index != af.r0 { continue; }
        let rb = rows[ri];
        if rb.size < 14 || rb.pos >= bottom { continue; }
        for col in cols {
            if col.index < af.c0 || col.index > af.c1 || col.size < 24 { continue; }
            let bx = col.pos + col.size - 16;
            let by = rb.pos + (rb.size - 13) / 2;
            if by + 13 > bottom { continue; }
            let af_open = spec.filter_col == col.index;
            let chip_bg = if af_open { pal.accent } else if pal.dark { raster::hex(0x26352e) } else { raster::hex(0xf0f7f4) };
            let chip_bd = if af_open { pal.accent } else if pal.dark { raster::hex(0x3f5e4f) } else { raster::hex(0xa8cbb9) };
            let tri_c = if af_open { raster::rgb(255, 255, 255) } else if pal.dark { raster::hex(0x9be2bf) } else { pal.accent };
            raster::fill_rounded_rect(c, bx, by, 13, 13, 3, chip_bg);
            raster::stroke_rounded_rect(c, bx, by, 13, 13, 3, 1, chip_bd);
            raster::draw_chevron(c, (bx as f64) + 6.5, (by as f64) + 6.8, 2.8, raster::CHEVRON_DOWN, 1.25, tri_c);
        }
    }

    // 5c. Paint embedded OOXML charts anchored over the grid via Batch 1 raster::render_chart.
    for ch in model.charts {
        if ch.sheet != model.active_sheet || ch.val_count <= 0 { continue; }
        let cx, cw = grid_span(cols[..], ch.c0, ch.c1, GRID_LEFT);
        let cy, ch_h = grid_span(rows[..], ch.r0, ch.r1, first);
        let clip_h = min(cy + ch_h, bottom - 4) - cy;
        if cw < 100 || clip_h < 80 { continue; }
        let title_h = if ch.title.len > 0 { 30 } else { 8 };
        let cat_h = if ch.cat_count > 0 { 20 } else { 0 };
        raster::fill_rounded_rect(c, cx, cy, cw, clip_h, 6, if pal.dark { raster::hex(0x1f242d) } else { raster::hex(0xffffff) });
        raster::stroke_rounded_rect(c, cx, cy, cw, clip_h, 6, 1, if pal.dark { raster::hex(0x3a414a) } else { raster::hex(0xcbd5e1) });
        if ch.title.len > 0 {
            let tw = raster::measure_canvas_text(c, ch.title[..], 15);
            raster::draw_text_clipped(c, cx + max(8, (cw - tw) / 2), cy + 7, ch.title[..], 15, ink,
                cx + 4, cy + 2, cx + cw - 4, cy + title_h, true, false);
        }
        let vals = model.chart_vals[ch.val_start..ch.val_start + ch.val_count];
        var raw_max: f64 = 0.0;
        let n_ser = if ch.series_count > 1 { min(ch.series_count, 8) } else { 1 };
        if ch.kind == raster::CHART_STACKED_BAR && n_ser > 1 {
            for ci in ch.val_count {
                var cat_sum: f64 = 0.0;
                for si in n_ser {
                    if ci < ch.series_lens[si] {
                        let v = model.chart_vals[ch.series_starts[si] + ci];
                        if v > 0.0 { cat_sum += v; }
                    }
                }
                if cat_sum > raw_max { raw_max = cat_sum; }
            }
        } else if n_ser > 1 {
            for si in n_ser {
                for ci in ch.series_lens[si] {
                    let v = model.chart_vals[ch.series_starts[si] + ci];
                    if v > raw_max { raw_max = v; }
                }
            }
        } else {
            for v in vals { if v > raw_max { raw_max = v; } }
        }
        let nice_max, nice_steps = raster::nice_chart_scale(raw_max);
        let is_radial = ch.kind == raster::CHART_PIE || ch.kind == raster::CHART_DONUT || ch.kind == raster::CHART_RADAR;
        let show_leg = ch.show_legend && (ch.ser_name_count > 0 || n_ser > 1) && clip_h >= 110;
        let leg_h = if show_leg { 18 } else { 0 };
        if show_leg {
            let leg_n = max(1, min(8, if ch.ser_name_count > 0 { ch.ser_name_count } else { n_ser }));
            var lx = cx + 14;
            let ly = cy + title_h + 2;
            for li in leg_n {
                if lx + 24 >= cx + cw - 8 { break; }
                let sw_c = if li < 8 && ch.series_rgb_set[li] { raster::hex(ch.series_rgb[li]) }
                           else if n_ser > 1 { raster::chart_palette(li) }
                           else { raster::hex(0x2E74B5) };
                raster::fill_rounded_rect(c, lx, ly + 2, 8, 8, 2, sw_c);
                lx += 12;
                text.clear();
                if li < ch.ser_name_count && ch.ser_name_start + li < model.chart_ser_names.len {
                    text.append(model.chart_ser_names[ch.ser_name_start + li].text[..]);
                } else {
                    format(text, "Series ", li + 1);
                }
                let ltw = raster::measure_canvas_text(c, text[..], 10);
                raster::draw_text_clipped(c, lx, ly, text[..], 10, pal.muted,
                    lx, ly - 1, cx + cw - 8, ly + 15);
                lx += ltw + 14;
            }
        }
        let y_axis_w = if is_radial { 0 } else { 52 };
        var cspec = raster::ChartSpec {
            kind: ch.kind,
            x: cx + 6 + y_axis_w, y: cy + title_h + leg_h,
            width: max(48, cw - 12 - y_axis_w), height: max(48, clip_h - title_h - leg_h - cat_h - 4),
            y_max: nice_max, grid_steps: nice_steps,
            bg: if pal.dark { raster::hex(0x1f242d) } else { raster::hex(0xffffff) },
            border: if pal.dark { raster::hex(0x2d333b) } else { raster::hex(0xf1f5f9) },
            show_values: ch.show_values,
            ..
        };
        if n_ser > 1 {
            for si in n_ser {
                let s_vals = model.chart_vals[ch.series_starts[si]..ch.series_starts[si] + ch.series_lens[si]];
                let s_clr = if ch.series_rgb_set[si] { raster::hex(ch.series_rgb[si]) } else { raster::chart_palette(si) };
                raster::chart_add_series(cspec, s_clr, s_vals);
            }
        } else {
            let s0_clr = if ch.series_rgb_set[0] { raster::hex(ch.series_rgb[0]) } else { raster::hex(0x2E74B5) };
            raster::chart_add_series(cspec, s0_clr, vals);
        }
        let _ = raster::render_chart(c, cspec);
        // Clear default legend bar swatch at bottom-left of plot and paint clean nice-scale Y-axis + category labels
        let plot_y = cspec.y + 16;
        let plot_h = max(16, cspec.height - 42);
        raster::fill_rect(c, cspec.x + 2, cspec.y + cspec.height - 16, max(1, cspec.width - 4), 14, cspec.bg);
        if !is_radial && y_axis_w > 0 {
            let steps = clamp(nice_steps, 2, 10);
            for gi in (steps + 1) {
                let tick_v = nice_max * ((steps - gi) as f64) / (steps as f64);
                text.clear();
                xlsx::format_grid_number(tick_v, 3, model.date_system, text);
                let tw_y = raster::measure_canvas_text(c, text[..], 9);
                let gy = plot_y + (plot_h * gi) / steps - 5;
                raster::draw_text_clipped(c, cx + 6 + y_axis_w + 20 - tw_y, gy, text[..], 9, pal.muted,
                    cx + 4, cy + title_h, cx + 6 + y_axis_w + 24, cy + clip_h);
            }
        }
        if ch.cat_count > 0 && ch.kind != raster::CHART_PIE {
            let plot_x = cspec.x + 28;
            let plot_w = max(1, cspec.width - 44);
            let slot_w = plot_w / ch.cat_count;
            let ly = cy + clip_h - cat_h - 4;
            for ci in ch.cat_count {
                let lbl = model.chart_cats[ch.cat_start + ci].text[..];
                let lw = raster::measure_canvas_text(c, lbl, 10);
                let lx = plot_x + ci * slot_w + max(0, (slot_w - lw) / 2);
                raster::draw_text_clipped(c, lx, ly, lbl, 10, pal.muted, plot_x + ci * slot_w, ly, plot_x + (ci + 1) * slot_w, cy + clip_h);
            }
        }
    }

    // 5a. Formula error cells: iconic WPS/Excel green top-left error-checking corner triangle (#16A34A).
    // 5a0. In-cell Sparkline micro-charts (<x14:sparklineGroups>).
    for sp in model.sparklines {
        if sp.sheet != model.active_sheet { continue; }
        let ri_s = grid_band_at(rows[..], sp.row);
        let ci_s = grid_band_at(cols[..], sp.col);
        if ri_s < 0 || ci_s < 0 { continue; }
        let rb_s = rows[ri_s];
        let cb_s = cols[ci_s];
        let sh_s = min(rb_s.pos + rb_s.size, bottom) - rb_s.pos - 6;
        if sh_s < 6 || cb_s.size < 16 { continue; }
        var svals: f64[>..] = [];
        for rr in sp.r0..sp.r1 + 1 {
            for cc in sp.c0..sp.c1 + 1 {
                if svals.len >= 64 { break; }
                let ci_v = formula::find_cell(calc, model.active_sheet, rr, cc);
                if ci_v >= 0 && calc.cells[ci_v].cached.kind == formula::VAL_NUMBER {
                    svals.push(calc.cells[ci_v].cached.num);
                }
            }
        }
        if svals.len >= 2 {
            let _ = raster::render_sparkline(c, cb_s.pos + 3, rb_s.pos + 3, cb_s.size - 6, sh_s, svals[..], raster::hex(sp.rgb), sp.is_bar);
        }
    }
    for cell in calc.cells {
        if cell.sheet != model.active_sheet || cell.cached.kind != formula::VAL_ERROR { continue; }
        let ri_e = grid_band_at(rows[..], cell.row);
        let ci_e = grid_band_at(cols[..], cell.col);
        if ri_e < 0 || ci_e < 0 { continue; }
        let rb_e = rows[ri_e];
        let cb_e = cols[ci_e];
        if rb_e.pos + 7 >= bottom || cb_e.size < 8 { continue; }
        let lx_e = (cb_e.pos + 1) as f64;
        let ty_e = (rb_e.pos + 1) as f64;
        var etri = raster::Path2D { .. };
        raster::path_move_to(etri, lx_e, ty_e);
        raster::path_line_to(etri, lx_e + 6.0, ty_e);
        raster::path_line_to(etri, lx_e, ty_e + 6.0);
        raster::path_close(etri);
        raster::fill_path(c, etri, raster::hex(0x16A34A), raster::FILL_NONZERO);
    }

    // 5b. Cell comment/note red corner triangles & active comment popover card (WPS/Excel parity).
    for cm in model.comments {
        if cm.sheet != model.active_sheet { continue; }
        let ri_cm = grid_band_at(rows[..], cm.row);
        let ci_cm = grid_band_at(cols[..], cm.col);
        if ri_cm < 0 || ci_cm < 0 { continue; }
        let rb_cm = rows[ri_cm];
        let cb_cm = cols[ci_cm];
        if rb_cm.pos + 7 >= bottom || cb_cm.size < 8 { continue; }
        let rx_cm = (cb_cm.pos + cb_cm.size) as f64;
        let ry_cm = (rb_cm.pos + 1) as f64;
        var ctri = raster::Path2D { .. };
        raster::path_move_to(ctri, rx_cm - 6.0, ry_cm);
        raster::path_line_to(ctri, rx_cm, ry_cm);
        raster::path_line_to(ctri, rx_cm, ry_cm + 6.0);
        raster::path_close(ctri);
        raster::fill_path(c, ctri, raster::hex(0xEF4444), raster::FILL_NONZERO);
        if cm.row == spec.active_row && cm.col == spec.active_col && !spec.input.active {
            let cw_n = min(210, max(120, w - 24));
            let ch_n = 60;
            let cx_n = clamp(cb_cm.pos + cb_cm.size + 14, GRID_LEFT + 8, max(GRID_LEFT + 8, w - cw_n - 8));
            let cy_n = clamp(rb_cm.pos - 8, first + 4, max(first + 4, bottom - ch_n - 8));
            var ldr = raster::Path2D { .. };
            raster::path_move_to(ldr, rx_cm - 1.0, ry_cm + 2.0);
            raster::path_line_to(ldr, cx_n as f64, (cy_n + 14) as f64);
            raster::stroke_path_styled(c, ldr, 1.0, raster::hex(0xD97706), raster::CAP_ROUND, raster::JOIN_ROUND, 3.0, 2.5);
            raster::box_shadow(c, cx_n, cy_n, cw_n, ch_n, 0, 4, 12, raster::rgba(15, 23, 42, if pal.dark { 90 } else { 28 }));
            let note_bg = if pal.dark { raster::hex(0x2E2A1E) } else { raster::hex(0xFEF9C3) };
            let note_bd = if pal.dark { raster::hex(0xB45309) } else { raster::hex(0xEAB308) };
            let note_ink = if pal.dark { raster::hex(0xFEF3C7) } else { raster::hex(0x451A03) };
            raster::fill_rounded_rect(c, cx_n, cy_n, cw_n, ch_n, 6, note_bg);
            raster::stroke_rounded_rect(c, cx_n, cy_n, cw_n, ch_n, 6, 1, note_bd);
            if cm.author.len > 0 {
                raster::draw_text_clipped(c, cx_n + 10, cy_n + 8, cm.author[..], 11, note_ink, cx_n + 8, cy_n + 4, cx_n + cw_n - 8, cy_n + 24, true, false);
            }
            let body_y = if cm.author.len > 0 { cy_n + 26 } else { cy_n + 12 };
            raster::draw_text_clipped(c, cx_n + 10, body_y, cm.text[..], 12, note_ink, cx_n + 8, body_y - 2, cx_n + cw_n - 8, cy_n + ch_n - 6);
        }
    }

    // 6. Freeze-pane divider lines when active sheet has frozen rows/cols.
    // 5c. Excel Table totals_row accounting double bottom border + top separator rule.
    for tb in model.table_bands {
        if tb.sheet != model.active_sheet || !tb.totals_row { continue; }
        let ri_t = grid_band_at(rows[..], tb.r1);
        if ri_t < 0 { continue; }
        let rx_t, rw_t = grid_span(cols[..], tb.c0, tb.c1, GRID_LEFT);
        if rw_t <= 1 { continue; }
        let rb_t = rows[ri_t];
        let y_top = rb_t.pos;
        let y_bot = min(rb_t.pos + rb_t.size, bottom);
        let tb_c = if pal.dark { raster::hex(0x94A3B8) } else { raster::hex(0x334155) };
        if y_top > first && y_top < bottom {
            raster::fill_rect(c, rx_t, y_top, rw_t + 1, 1, tb_c);
        }
        if y_bot <= bottom && y_bot - 3 > y_top {
            raster::fill_rect(c, rx_t, y_bot - 2, rw_t + 1, 1, tb_c);
            raster::fill_rect(c, rx_t, y_bot, rw_t + 1, 1, tb_c);
        }
    }
    // 6a. Print Page-Break dashed blue guide lines (<rowBreaks>/<colBreaks>).
    for pb in model.page_breaks {
        if pb.sheet != model.active_sheet { continue; }
        let pbc = raster::rgba(37, 99, 235, 165);
        if !pb.is_col {
            let ri_pb = grid_band_at(rows[..], pb.index);
            if ri_pb >= 0 && rows[ri_pb].pos > first && rows[ri_pb].pos < bottom {
                var px_d = GRID_LEFT + 1;
                while px_d < end {
                    raster::fill_rect(c, px_d, rows[ri_pb].pos, min(5, end - px_d), 1, pbc);
                    px_d += 9;
                }
            }
        } else {
            let ci_pb = grid_band_at(cols[..], pb.index);
            if ci_pb >= 0 && cols[ci_pb].pos > GRID_LEFT && cols[ci_pb].pos < w {
                var py_d = first + 1;
                while py_d < bottom {
                    raster::fill_rect(c, cols[ci_pb].pos, py_d, 1, min(5, bottom - py_d), pbc);
                    py_d += 9;
                }
            }
        }
    }
    if model.active_sheet >= 0 && model.active_sheet < model.grid_panes.len {
        let pane = model.grid_panes[model.active_sheet];
        let freeze_col = if pal.dark { raster::hex(0x6e7681) } else { raster::hex(0x9ca3af) };
        if pane.rows > 0 {
            let fy, fh = grid_span(rows[..], 0, pane.rows - 1, first);
            if fh > 0 && fy + fh < bottom {
                raster::fill_rect(c, 0, fy + fh, end + 1, 2, freeze_col);
                if fy + fh + 3 < bottom {
                    raster::fill_rect(c, 0, fy + fh + 2, end + 1, 2, raster::rgba(15, 23, 42, if pal.dark { 45 } else { 18 }));
                }
            }
        }
        if pane.cols > 0 {
            let fx, fw = grid_span(cols[..], 0, pane.cols - 1, GRID_LEFT);
            if fw > 0 {
                raster::fill_rect(c, fx + fw, top, 2, bottom - top, freeze_col);
                raster::fill_rect(c, fx + fw + 2, top, 2, bottom - top, raster::rgba(15, 23, 42, if pal.dark { 45 } else { 18 }));
            }
        }
    }

    raster::stroke_rect(c, 0, top, w, bottom - top, 1, if pal.dark { raster::rgba(60, 207, 145, 60) } else { raster::rgba(16, 124, 65, 60) });
    raster::fill_rect(c, 0, top, GRID_LEFT, GRID_HEADER - 1, if pal.dark { raster::hex(0x181c22) } else { raster::hex(0xfafcfb) });
    // Smooth anti-aliased Select-All corner triangle (matching WPS/Excel).
    let tri = if pal.dark { raster::hex(0x4b5563) } else { raster::hex(0xc4c9c7) };
    var corner_tri = raster::Path2D { .. };
    let tx1 = (GRID_LEFT - 3) as f64;
    let ty1 = (first - 3) as f64;
    raster::path_move_to(corner_tri, tx1, ty1 - 9.0);
    raster::path_line_to(corner_tri, tx1, ty1);
    raster::path_line_to(corner_tri, tx1 - 9.0, ty1);
    raster::path_close(corner_tri);
    raster::fill_path(c, corner_tri, tri, raster::FILL_NONZERO);
    let grip = raster::hex(0xdddddd);
    raster::fill_rect(c, GRID_LEFT + 1, top, 3, GRID_HEADER, grip);
    raster::fill_rect(c, 0, first - 1, GRID_LEFT + 1, 3, grip);
    if visible {
        if spec.input.active && sw > 3 && sh > 3 {
            raster::fill_rect(c,ax+1,ay+1,sw-1,sh-1,pal.page_sheet);
            draw_cell_entry(c,spec.input,ink,ax+4,ay+max(2,(sh-font)/2),min(w,ax+sw-2),min(bottom,ay+sh-1),font);
        }
        if sw > 4 && sh > 4 {
            raster::stroke_rect(c, ax + 1, ay + 1, sw - 1, sh - 1, 1, raster::rgba(255, 255, 255, 210));
        }
        raster::stroke_rect(c, ax, ay, sw + 1, sh + 1, 1, pal.accent);
        let far_edge = if pal.dark { raster::hex(0x3fcf92) } else { raster::hex(0x137e43) };
        raster::fill_rect(c, ax + 1, ay + sh, sw - 2, 1, far_edge);
        raster::fill_rect(c, ax + sw, ay + 1, 1, sh - 2, far_edge);
        raster::fill_rect(c, ax + sw - 1, ay + sh - 1, 6, 6, pal.page_sheet);
        raster::fill_rect(c, ax + sw, ay + sh, 4, 4, pal.accent);
    }
    // Interactive AutoFilter Sort/Filter Popover
    if spec.resize_guide_x >= GRID_LEFT && spec.resize_guide_x < w {
        var rgx = raster::Path2D { .. };
        raster::path_move_to(rgx, spec.resize_guide_x as f64, top as f64);
        raster::path_line_to(rgx, spec.resize_guide_x as f64, bottom as f64);
        raster::stroke_path_styled(c, rgx, 1.0, pal.accent, raster::CAP_BUTT, raster::JOIN_MITER, 4.0, 3.0);
    }
    if spec.resize_guide_y >= first && spec.resize_guide_y < bottom {
        var rgy = raster::Path2D { .. };
        raster::path_move_to(rgy, 0.0, spec.resize_guide_y as f64);
        raster::path_line_to(rgy, end as f64, spec.resize_guide_y as f64);
        raster::stroke_path_styled(c, rgy, 1.0, pal.accent, raster::CAP_BUTT, raster::JOIN_MITER, 4.0, 3.0);
    }
    if spec.filter_col >= 0 && model.auto_filters.len > 0 {
        let af = model.auto_filters[0];
        let ri = grid_band_at(rows[..], af.r0);
        let ci = grid_band_at(cols[..], spec.filter_col);
        if ri < rows.len && ci < cols.len {
            let px = clamp(cols[ci].pos, GRID_LEFT + 2, max(GRID_LEFT + 2, w - 168));
            let py = min(rows[ri].pos + rows[ri].size + 1, max(first, bottom - 104));
            raster::fill_rounded_rect(c, px, py, 160, 96, 6, pal.panel);
            raster::stroke_rounded_rect(c, px, py, 160, 96, 6, 1, pal.line_strong);
            let items: const u8[:][3] = if spec.english { ["Sort A to Z", "Sort Z to A", "Clear Filter"] }
                                        else { ["升序排序 (A→Z)", "降序排序 (Z→A)", "清除筛选"] };
            for i in 3 {
                let iy = py + 6 + i * 28;
                raster::draw_text(c, px + 14, iy + 6, items[i], 12, if i == 2 { pal.muted } else { pal.ink });
                if i < 2 { raster::fill_rect(c, px + 10, iy + 27, 140, 1, pal.line); }
            }
        }
    }
}

fn filter_popover_hit(lo: kgpui_layout::ChromeLayout, model: const xlsx::SpreadsheetModel&,
                      rows: const GridBand[:], cols: const GridBand[:], filter_col: i64, x: i64, y: i64) -> i64 {
    if filter_col < 0 || model.auto_filters.len == 0 { return -1; }
    let af = model.auto_filters[0];
    let ri = grid_band_at(rows, af.r0);
    let ci = grid_band_at(cols, filter_col);
    if ri >= rows.len || ci >= cols.len { return -1; }
    let first = grid_first_row(lo);
    let bottom = lo.status_bar.y - SHEET_BAR_HEIGHT;
    let px = clamp(cols[ci].pos, GRID_LEFT + 2, max(GRID_LEFT + 2, lo.viewport.w - 168));
    let py = min(rows[ri].pos + rows[ri].size + 1, max(first, bottom - 104));
    if x < px || x >= px + 160 || y < py + 6 || y >= py + 90 { return -1; }
    return (y - (py + 6)) / 28;
}

fn sheet_add_button_hit(w: i64, x: i64) -> bool {
    let shift = if w <= 700 { 46 } else { 0 };
    return x >= 76 - shift && x < 98 - shift;
}

fn col_header_hit(lo: kgpui_layout::ChromeLayout, cols: const GridBand[:], x: i64, y: i64) -> i64 {
    let top = lo.workspace.y + kgpui_theme::FORMULA_BAR_HEIGHT;
    if y < top || y >= top + GRID_HEADER || x < GRID_LEFT { return -1; }
    return grid_pick(cols, x);
}

fn row_header_hit(lo: kgpui_layout::ChromeLayout, rows: const GridBand[:], x: i64, y: i64) -> i64 {
    if x < 0 || x >= GRID_LEFT || y < grid_first_row(lo) || y >= lo.status_bar.y - SHEET_BAR_HEIGHT { return -1; }
    return grid_pick(rows, y);
}

// Geometry and targeting use the same logical tab slots, independent of
// platform font metrics. Keep the selected tab visible if the strip overflows.
fn sheet_tab_layout(w: i64, active: i64, count: i64) -> i64, i64, i64, i64 {
    let left = if w <= 700 { 57 } else { 103 };
    let right = w - (if w <= 700 { 158 } else if w <= 960 { 227 } else { 324 });
    let width = if count == 1 || w <= 700 { 78 } else { 108 };
    let slots = max(1, (right - left) / width);
    let start = max(0, min(active - slots / 2, count - slots));
    return left, right, width, start;
}

fn sheet_tab_at(w: i64, x: i64, active: i64, count: i64) -> i64 {
    let left, right, width, start = sheet_tab_layout(w, active, count);
    if count <= 0 { return -1; }
    if w > 700 {
        if x >= 5 && x < 27 && active > 0 { return active - 1; }
        if x >= 28 && x < 50 && active + 1 < count { return active + 1; }
    }
    // On compact layouts the sheet-list button cycles through offscreen tabs.
    if x >= left - 52 && x < left - 30 { return (active + 1) % count; }
    if x < left || x >= right { return -1; }
    let index = start + (x - left) / width;
    return if index < count { index } else { -1 };
}

fn fill_handle_hit(lo: kgpui_layout::ChromeLayout, rows: const GridBand[:], cols: const GridBand[:],
                   r1: i64, c1: i64, x: i64, y: i64) -> bool {
    let first = grid_first_row(lo);
    let ax, sw = grid_span(cols, c1, c1, GRID_LEFT);
    let ay, sh = grid_span(rows, r1, r1, first);
    if sw <= 0 || sh <= 0 { return false; }
    let hx = ax + sw;
    let hy = ay + sh;
    return abs(x - hx) <= 5 && abs(y - hy) <= 5;
}

fn sheet_crosshair_hit(w: i64, status_y: i64, x: i64, y: i64) -> bool {
    if w <= 700 || y < status_y { return false; }
    let zx = if w <= 960 { w - 192 } else { w - 202 };
    return x >= zx && x < zx + 24;
}

fn col_border_hit(lo: kgpui_layout::ChromeLayout, cols: const GridBand[:], x: i64, y: i64) -> i64 {
    let top = lo.workspace.y + kgpui_theme::FORMULA_BAR_HEIGHT;
    if y < top || y >= top + GRID_HEADER { return -1; }
    for col in cols {
        let edge = col.pos + col.size;
        if abs(x - edge) <= 4 { return col.index; }
    }
    return -1;
}

fn row_border_hit(lo: kgpui_layout::ChromeLayout, rows: const GridBand[:], x: i64, y: i64) -> i64 {
    if x < 0 || x >= GRID_LEFT { return -1; }
    for row in rows {
        let edge = row.pos + row.size;
        if abs(y - edge) <= 4 { return row.index; }
    }
    return -1;
}

fn autofilter_hit(model: const xlsx::SpreadsheetModel&, rows: const GridBand[:], cols: const GridBand[:], x: i64, y: i64) -> i64 {
    if model.auto_filters.len == 0 { return -1; }
    let r = grid_pick(rows, y);
    let c = grid_pick(cols, x);
    if r < 0 || c < 0 || !is_autofilter_header(model, r, c) { return -1; }
    let bi = grid_band_at(cols, c);
    if bi < cols.len && x >= cols[bi].pos + cols[bi].size - 18 { return c; }
    return -1;
}

fn format_stat_num(v: f64, out: u8[>..]&) {
    let r = (v * 100.0 + (if v < 0.0 { -0.5 } else { 0.5 })) as i64;
    if r < 0 { out.push('-'); }
    let a = abs(r);
    format(out, a / 100);
    let frac = a % 100;
    if frac != 0 {
        out.push('.');
        if frac % 10 == 0 { format(out, frac / 10); }
        else {
            if frac < 10 { out.push('0'); }
            format(out, frac);
        }
    }
}

fn draw_sheet_footer(c: raster::Canvas&, lo: kgpui_layout::ChromeLayout, pal: kgpui_theme::Palette,
    spec: SpreadsheetSurfaceSpec, address: const u8[:], model: const xlsx::SpreadsheetModel&, calc: const formula::Workbook&) {
    let english = spec.english;
    let zoom = spec.zoom_pct;
    let w = lo.viewport.w;
    let edge = if pal.dark { raster::hex(0x3a414a) } else { raster::hex(0xe5e9e7) };
    let dim = if pal.dark { pal.body } else { raster::hex(0xd5d5d5) };
    let compact = w <= 700;
    let shift = if compact { 46 } else { 0 };

    // 1. Dedicated 24px Sheet-Tab Strip (above Status Bar, matching WPS Spreadsheets)
    let tab_y = lo.status_bar.y - SHEET_BAR_HEIGHT;
    let tab_h = SHEET_BAR_HEIGHT;
    let tab_mid = tab_y + tab_h / 2 + 1;
    raster::fill_rect(c, 0, tab_y, w, tab_h, if pal.dark { raster::hex(0x1c2128) } else { raster::hex(0xf3f5f4) });
    raster::fill_rect(c, 0, tab_y, w, 1, edge);
    if !compact {
        raster::draw_chevron(c, 15.0, tab_mid as f64, 3.6, raster::CHEVRON_LEFT, 1.25, dim);
        raster::draw_chevron(c, 39.0, tab_mid as f64, 3.6, raster::CHEVRON_RIGHT, 1.25, dim);
    }
    raster::draw_line(c, 56 - shift, tab_mid - 3, 62 - shift, tab_mid - 6, pal.muted);
    raster::draw_line(c, 62 - shift, tab_mid - 6, 68 - shift, tab_mid - 3, pal.muted);
    for offset in 2 {
        let base = tab_mid - 3 + offset * 5;
        raster::draw_line(c, 56 - shift, base, 62 - shift, base + 3, pal.muted);
        raster::draw_line(c, 62 - shift, base + 3, 68 - shift, base, pal.muted);
    }
    // "+" Add Sheet button
    raster::fill_rect(c, 87 - shift, tab_mid - 5, 1, 10, pal.accent);
    raster::fill_rect(c, 82 - shift, tab_mid, 11, 1, pal.accent);
    let left, right, slot_w, first = sheet_tab_layout(w, model.active_sheet, model.sheet_count);
    let tab_right = w - 12;
    var tab_x = left;
    var si = 0;
    var start = 0;
    for pos in calc.sheet_names.len + 1 {
        if tab_x >= tab_right || si >= model.sheet_count { break; }
        if pos < calc.sheet_names.len && calc.sheet_names[pos] != '\n' { continue; }
        if si < first { si++; start = pos + 1; continue; }
        let name = calc.sheet_names[start..pos];
        let active = si == model.active_sheet;
        let tab_w = min(tab_right - tab_x, slot_w);
        var has_tab_c = false;
        var tab_c = pal.accent;
        for tc in model.tab_colors {
            if tc.sheet == si { has_tab_c = true; tab_c = raster::hex(tc.rgb); break; }
        }
        if active {
            raster::fill_rect(c, tab_x, tab_y + 1, tab_w, tab_h - 1, if pal.dark { raster::hex(0x181f25) } else { raster::hex(0xffffff) });
            raster::fill_rect(c, tab_x + 8, tab_y + tab_h - 2, tab_w - 16, 2, tab_c);
        } else if has_tab_c {
            raster::fill_rect(c, tab_x + 1, tab_y + 1, max(0, tab_w - 1), tab_h - 1, raster::rgba(tab_c.r, tab_c.g, tab_c.b, 34));
            raster::fill_rect(c, tab_x + 1, tab_y + tab_h - 3, max(0, tab_w - 1), 3, tab_c);
        }
        raster::fill_rect(c, tab_x, tab_y + 1, 1, tab_h - 1, edge);
        raster::button_text(c,tab_x+4,tab_y+1,tab_w-8,tab_h-1,name,11,if active { tab_c } else { pal.ink },active);
        tab_x += tab_w;
        start = pos + 1;
        si++;
    }
    raster::fill_rect(c, tab_x, tab_y + 1, 1, tab_h - 1, edge);

    // 2. Clean 24px Bottom Status Bar (Ready | Address | Save State | Live Avg/Count/Sum | Crosshair | Zoom)
    let y = lo.status_bar.y;
    let h = lo.status_bar.h;
    let mid = y + h / 2 + 1;
    raster::fill_rect(c, 0, y, w, h, if pal.dark { raster::hex(0x181c22) } else { raster::hex(0xfafcfb) });
    raster::fill_rect(c, 0, y, w, 1, edge);
    let ready_lbl = if model.dirty { if english { "Modified" } else { "已修改" } }
                    else { if english { "Ready" } else { "就绪" } };
    raster::draw_text(c, 12, mid - 8, ready_lbl, 11, pal.muted);
    let status_w = w - right;
    // Multi-cell live selection stats (Avg / Count / Sum) in the spacious center-left status strip.
    let tr = if spec.range_row < 0 { spec.active_row } else { spec.range_row };
    let tc = if spec.range_col < 0 { spec.active_col } else { spec.range_col };
    if (tr != spec.active_row || tc != spec.active_col) && right > 220 {
        let r0 = min(spec.active_row, tr);
        let r1 = max(spec.active_row, tr);
        let c0 = min(spec.active_col, tc);
        let c1 = max(spec.active_col, tc);
        var cnt = 0;
        var num_cnt = 0;
        var sum = 0.0;
        var scanned = 0;
        for rr in r0..r1 + 1 {
            for cc in c0..c1 + 1 {
                if scanned >= 256 { break; }
                scanned++;
                let ci = formula::find_cell(calc, model.active_sheet, rr, cc);
                if ci >= 0 {
                    let cv = calc.cells[ci].cached;
                    if cv.kind == formula::VAL_NUMBER { cnt++; num_cnt++; sum += cv.num; }
                    else if cv.kind == formula::VAL_TEXT && cv.text.len > 0 { cnt++; }
                }
            }
            if scanned >= 256 { break; }
        }
        if cnt > 0 {
            var stats: u8[>..] = [];
            if num_cnt > 0 {
                stats.append(if english { "Avg: " } else { "平均值: " });
                format_stat_num(sum / num_cnt, stats);
                stats.append(if english { "   Count: " } else { "   计数: " });
                format(stats, cnt);
                stats.append(if english { "   Sum: " } else { "   求和: " });
                format_stat_num(sum, stats);
            } else {
                stats.append(if english { "Count: " } else { "计数: " });
                format(stats, cnt);
            }
            let sw = raster::measure_canvas_text(c, stats[..], 11);
            let sx = max(72, right - sw - 14);
            raster::draw_text_clipped(c, sx, mid - 8, stats[..], 11, pal.body, 68, y, right - 6, y + h);
        }
    }
    if w <= 264 { return; }
    raster::fill_rect(c, right, y + 1, 1, h - 1, edge);
    if status_w == 227 {
        raster::draw_text_clipped(c, right + 8, mid - 9, address, 12, pal.muted, right, y, right + 32, y + h);
    }
    if status_w == 324 {
        let status = if model.dirty { if english { "Unsaved" } else { "未保存" } }
                     else { if english { "Saved" } else { "已保存" } };
        raster::draw_text_clipped(c, right + 12, mid - 9, address, 12, pal.muted, right, y, right + 47, y + h);
        raster::draw_icon(c, raster::ICON_SAVE, right + 47, mid - 7, 14, pal.muted);
        raster::draw_text(c, right + 64, mid - 9, status, 12, pal.muted);
    }
    let zx = if compact { w - 184 } else if w <= 960 { w - 192 } else { w - 202 };
    if !compact {
        let ch_bg = if spec.crosshair_mode { pal.accent }
                    else if pal.dark { raster::hex(0x1b2c2c) } else { raster::hex(0xe5f1ea) };
        let ch_fg = if spec.crosshair_mode { raster::rgb(255, 255, 255) } else { pal.accent };
        raster::fill_rounded_rect(c, zx, mid - 11, 22, 22, 4, ch_bg);
        raster::stroke_rect(c, zx + 6, mid - 6, 11, 11, 1, ch_fg);
        for i in 2 {
            raster::fill_rect(c, zx + 9 + 4 * i, mid - 6, 1, 11, ch_fg);
            raster::fill_rect(c, zx + 6, mid - 3 + 4 * i, 11, 1, ch_fg);
        }
        raster::fill_rect(c, zx + 27, mid - 8, 1, 16, edge);
    }
    raster::fill_rect(c, zx + 40, mid - 1, 9, 1, pal.muted);
    raster::draw_text(c, zx + 58, mid - 9, str(zoom,"%")[..], 12, pal.muted);
    raster::fill_rect(c, zx + 96, mid - 1, w - zx - 130, 3, pal.line_strong);
    let knob = if zoom <= 100 { (zoom-25)*24/75 } else { 24+(zoom-100)*(w-zx-154)/300 };
    raster::fill_rect(c, zx + 96, mid - 1, knob, 3, pal.accent);
    raster::fill_rounded_rect(c, zx + 90 + knob, mid - 6, 12, 12, 5, pal.accent);
    raster::fill_rounded_rect(c, zx + 92 + knob, mid - 4, 8, 8, 3, pal.panel);
    raster::fill_rect(c, w - 23, mid - 1, 9, 1, pal.muted);
    raster::fill_rect(c, w - 19, mid - 5, 1, 9, pal.muted);
}

fn render_spreadsheet_surface(c: raster::Canvas&, spec: SpreadsheetSurfaceSpec,
    model: const xlsx::SpreadsheetModel&, calc: const formula::Workbook&) -> bool {
    if !policy::zoom_pct_bounded(spec.zoom_pct) || !policy::spreadsheet_coord_ok(spec.active_row, spec.active_col) { return false; }
    let surface = kgpui_theme::SURFACE_SPREADSHEET;
    let pal = kgpui_theme::palette(spec.theme_mode, surface);
    let lo = office_layout(spec.width, spec.height, spec.ribbon_collapsed, surface);
    if !raster::init(c, lo.viewport.w, lo.viewport.h, pal.panel) { return false; }
    draw_office_ribbon(c, lo.viewport.w, surface, spec.theme_mode, spec.ribbon_collapsed, spec.english,
                       [true; 8], 0, 0, 0, 0, spec.ribbon_tab);
    if !spec.ribbon_collapsed {
        if spec.ribbon_tab == SHEET_TAB_HOME {
            let selected = xlsx::grid_alignment(model,model.active_sheet,spec.active_row,spec.active_col);
            let active_style = xlsx::grid_cell_style(model,model.active_sheet,spec.active_row,spec.active_col);
            draw_sheet_ribbon(c,lo.viewport.w,pal,spec.english,spec.ribbon_scroll,selected,spec.alignment_enabled,spec.format_focus,active_style);
        } else {
            draw_sheet_tab_tools(c, lo.viewport.w, pal, spec.english, spec.ribbon_tab, spec.crosshair_mode);
        }
    }
    if spec.show_table_tab && lo.viewport.w > 640 {
        raster::draw_text(c, 520, 10, if spec.english { "Table Design" } else { "表格设计" }, 13, pal.accent);
    }
    var address: u8[>..] = [];
    xlsx_ops::make_a1(spec.active_row, spec.active_col, address);
    let idx = formula::find_cell(calc, model.active_sheet, spec.active_row, spec.active_col);
    draw_sheet_formula(c, lo, pal, address[..], calc, idx,spec.input);
    draw_sheet_grid(c, lo, pal, spec, model, calc);
    let grid_top = grid_first_row(lo);
    let grid_bot = lo.status_bar.y - SHEET_BAR_HEIGHT;
    let grid_h = max(0, grid_bot - grid_top - 12);
    let grid_w = max(0, lo.viewport.w - GRID_LEFT - 12);
    let used_rows = max(40, spec.active_row + 30);
    let used_cols = max(16, spec.active_col + 10);
    let first_r = if spec.origin.row >= 0 { spec.origin.row } else { 0 };
    let first_c = if spec.origin.col >= 0 { spec.origin.col } else { 0 };
    let vis_rows = max(1, grid_h / max(1, (CELL_HEIGHT * spec.zoom_pct + 50) / 100));
    let vis_cols = max(1, grid_w / max(1, (CELL_WIDTH * spec.zoom_pct + 50) / 100));
    draw_v_scrollbar(c, lo.viewport.w - 11, grid_top, grid_h, vis_rows, max(used_rows, first_r + vis_rows + 10), first_r, pal);
    draw_h_scrollbar(c, GRID_LEFT, grid_bot - 11, grid_w, vis_cols, max(used_cols, first_c + vis_cols + 6), first_c, pal);
    draw_sheet_footer(c, lo, pal, spec, address[..], model, calc);
    return true;
}
