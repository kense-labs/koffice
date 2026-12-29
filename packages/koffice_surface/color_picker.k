// Shared 10x5 WPS/Office theme color palette + 10 standard colors popover.
namespace koffice_surface;
import std;
import koffice_raster;
import kgpui;

const COLOR_PICKER_COLS: i64 = 10;
const COLOR_PICKER_ROWS: i64 = 6;
const COLOR_PICKER_COUNT: i64 = 60;
const COLOR_PICKER_W: i64 = 224;
const COLOR_PICKER_H: i64 = 204;
const COLOR_PICKER_NONE: i64 = -2;

const PALETTE_RGB: u32[60] = [
    // Row 0: Theme base colors
    0xFFFFFF, 0x000000, 0xE7E6E6, 0x44546A, 0x4472C4, 0xED7D31, 0xA5A5A5, 0xFFC000, 0x5B9BD5, 0x70AD47,
    // Row 1: Light 80%
    0xF2F2F2, 0x7F7F7F, 0xD0CECE, 0xD6DCE4, 0xD9E1F2, 0xFCE4D6, 0xEDEDED, 0xFFF2CC, 0xDDEBF7, 0xE2EFDA,
    // Row 2: Light 60%
    0xD9D9D9, 0x595959, 0xAEAAAA, 0xACB9CA, 0xB4C6E7, 0xF8CBAD, 0xDBDBDB, 0xFFE699, 0xBDD7EE, 0xC6E0B4,
    // Row 3: Light 40%
    0xBFBFBF, 0x3F3F3F, 0x757171, 0x8497B0, 0x8EA9DB, 0xF4B084, 0xC9C9C9, 0xFFD966, 0x9BC2E6, 0xA9D08E,
    // Row 4: Dark 25%
    0x808080, 0x262626, 0x3A3838, 0x333F4F, 0x305496, 0xC65911, 0x7B7B7B, 0xBF8F00, 0x2F75B5, 0x548235,
    // Row 5: Standard colors
    0xC00000, 0xFF0000, 0xFFC000, 0xFFFF00, 0x92D050, 0x00B050, 0x00B0F0, 0x0070C0, 0x002060, 0x7030A0,
];

const PALETTE_HEX: const u8[:][60] = [
    "FFFFFF", "000000", "E7E6E6", "44546A", "4472C4", "ED7D31", "A5A5A5", "FFC000", "5B9BD5", "70AD47",
    "F2F2F2", "7F7F7F", "D0CECE", "D6DCE4", "D9E1F2", "FCE4D6", "EDEDED", "FFF2CC", "DDEBF7", "E2EFDA",
    "D9D9D9", "595959", "AEAAAA", "ACB9CA", "B4C6E7", "F8CBAD", "DBDBDB", "FFE699", "BDD7EE", "C6E0B4",
    "BFBFBF", "3F3F3F", "757171", "8497B0", "8EA9DB", "F4B084", "C9C9C9", "FFD966", "9BC2E6", "A9D08E",
    "808080", "262626", "3A3838", "333F4F", "305496", "C65911", "7B7B7B", "BF8F00", "2F75B5", "548235",
    "C00000", "FF0000", "FFC000", "FFFF00", "92D050", "00B050", "00B0F0", "0070C0", "002060", "7030A0",
];

fn color_picker_col(gx: i64) -> i64
    requires valid: gx >= 0 && gx < 200
    ensures bounded: result >= 0 && result < 10
{
    if gx < 20 { return 0; }
    if gx < 40 { return 1; }
    if gx < 60 { return 2; }
    if gx < 80 { return 3; }
    if gx < 100 { return 4; }
    if gx < 120 { return 5; }
    if gx < 140 { return 6; }
    if gx < 160 { return 7; }
    if gx < 180 { return 8; }
    return 9;
}

fn color_picker_row(gy: i64) -> i64
    requires valid: gy >= 0 && gy < 100
    ensures bounded: result >= 0 && result < 5
{
    if gy < 20 { return 0; }
    if gy < 40 { return 1; }
    if gy < 60 { return 2; }
    if gy < 80 { return 3; }
    return 4;
}

fn color_picker_index(row: i64, col: i64) -> i64
    requires valid: row >= 0 && row < 6 && col >= 0 && col < 10
    ensures bounded: result >= 0 && result < 60
    ensures exact: result == row * 10 + col
{
    return row * 10 + col;
}

// Return palette index [0..59] for a pointer click inside the popover, -2 for Auto/No Fill, or -1 if outside.
fn color_picker_cell(px: i64, py: i64, x: i64, y: i64) -> i64 {
    let gx = x - (px + 12);
    if gx < 0 || gx >= 200 { return -1; }
    // Top "Auto / No Fill" bar (py+168..py+196 kept at bottom so row/col swatch coordinates stay 100% compatible!)
    let gy_auto = y - (py + 170);
    if gy_auto >= 0 && gy_auto < 26 { return COLOR_PICKER_NONE; }
    let col = color_picker_col(gx);
    let gy_theme = y - (py + 28);
    if gy_theme >= 0 && gy_theme < 100 {
        return color_picker_index(color_picker_row(gy_theme), col);
    }
    let gy_std = y - (py + 138);
    if gy_std >= 0 && gy_std < 20 {
        return color_picker_index(5, col);
    }
    return -1;
}

fn color_picker_hex(idx: i64) -> const u8[:] {
    if idx == 57 { return "0070C0"; }
    if idx >= 0 && idx < COLOR_PICKER_COUNT { return PALETTE_HEX[idx]; }
    return "000000";
}

fn color_picker_rgb(idx: i64) -> u32 {
    if idx >= 0 && idx < COLOR_PICKER_COUNT { return PALETTE_RGB[idx]; }
    return 0x000000;
}

fn render_color_picker(c: raster::Canvas&, px: i64, py: i64, pal: kgpui_theme::Palette, english: bool) {
    raster::fill_rounded_rect(c, px, py, COLOR_PICKER_W, COLOR_PICKER_H, 6, pal.panel);
    raster::stroke_rect(c, px, py, COLOR_PICKER_W, COLOR_PICKER_H, 1, pal.line_strong);
    raster::draw_text(c, px + 12, py + 8, if english { "Theme Colors" } else { "主题颜色" }, 11, pal.muted);
    for r in 5 {
        for col in 10 {
            let sx = px + 12 + col * 20;
            let sy = py + 28 + r * 20 + (if r > 0 { 2 } else { 0 });
            let rgb = PALETTE_RGB[r * 10 + col];
            raster::fill_rect(c, sx + 1, sy + 1, 16, 15, raster::hex(rgb));
            raster::stroke_rect(c, sx + 1, sy + 1, 16, 15, 1, pal.line);
        }
    }
    raster::draw_text(c, px + 12, py + 126, if english { "Standard Colors" } else { "标准色" }, 10, pal.muted);
    for col in 10 {
        let sx = px + 12 + col * 20;
        let sy = py + 140;
        let rgb = PALETTE_RGB[50 + col];
        raster::fill_rect(c, sx + 1, sy + 1, 16, 15, raster::hex(rgb));
        raster::stroke_rect(c, sx + 1, sy + 1, 16, 15, 1, pal.line);
    }
    raster::fill_rect(c, px + 12, py + 164, 200, 1, pal.line);
    raster::fill_rounded_rect(c, px + 12, py + 170, 200, 24, 4, pal.panel_soft);
    raster::stroke_rect(c, px + 12, py + 170, 200, 24, 1, pal.line);
    let no_lbl = if english { "Automatic / No Fill" } else { "自动 / 无填充色" };
    let nlw = raster::measure_canvas_text(c, no_lbl, 11);
    raster::draw_text(c, px + 12 + (200 - nlw) / 2, py + 176, no_lbl, 11, pal.ink);
}
