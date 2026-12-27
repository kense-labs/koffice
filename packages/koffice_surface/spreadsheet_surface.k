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
import .sheet_grid;
import .sheet_ribbon;

const GRID_LEFT: i64 = 42;
const GRID_HEADER: i64 = 22;
const GRID_MIN_COLS: i64 = 12;
const CELL_WIDTH: i64 = 97;
const CELL_HEIGHT: i64 = 25;
const SHEET_BAR_HEIGHT: i64 = 0;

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
    ribbon_scroll: i64 = 0,
    alignment_enabled: bool = true,
    format_focus: bool = false,
    active_row: i64 = 0,
    active_col: i64 = 0,
    range_row: i64 = -1,
    range_col: i64 = -1,
    show_table_tab: bool = false,
    english: bool = false,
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
    raster::draw_text_clipped(c,left,y,input.text[..],font,ink,x,y,end,bottom);
    if input.anchor != input.caret {
        let anchor = raster::measure_canvas_text(c,input.text[..input.anchor],font);
        let start = max(x,left+min(before,anchor));
        let limit = min(end,left+max(before,anchor));
        if limit > start {
            raster::fill_rect(c,start,y,limit-start,min(bottom-y,font+2),raster::hex(0x1764bc));
            raster::draw_text_clipped(c,left,y,input.text[..],font,raster::hex(0xffffff),start,y,limit,bottom);
        }
        return;
    }
    raster::fill_rect(c,max(x,left+before),y,1,min(bottom-y,font+2),ink);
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
    let left = max(3, (name_w - raster::measure_canvas_text(c, address, 12)) / 2);
    raster::draw_text_clipped(c, left + 1, y + 4, address, 12, pal.ink, 0, y, name_w - 2, y + h);
    raster::draw_text(c, name_w + 12, y + 7, "fx", 14, pal.ink);
    if input.active {
        draw_cell_entry(c,input,pal.ink,name_w+45,y+5,w-4,y+h,12);
        return;
    }
    if idx < 0 { return; }
    var text: u8[>..] = [];
    let cell = calc.cells[idx];
    if cell.has_formula {
        text.push('=');
        text.append(calc.formulas[cell.formula_off..cell.formula_off + cell.formula_len]);
    } else { formula::format_val(cell.cached, text); }
    raster::draw_text_clipped(c, name_w + 45, y + 5, text[..], 12, pal.ink, name_w + 43, y, w - 4, y + h);
}

fn draw_grid_value(c: raster::Canvas&, row: GridBand, col: GridBand, value: formula::Value,
    alignment: xlsx::GridAlignment, font: i64, bottom: i64, ink: raster::Rgba, text: u8[>..]&) {
    if row.size < 3 || col.size < 4 { return; }
    text.clear();
    formula::format_val(value,text);
    let inset = max(1,(font*4+7)/14);
    var x = col.pos+inset;
    if alignment.horizontal >= 2 {
        let slack = col.size-raster::measure_canvas_text(c,text[..],font);
        x = col.pos + (if alignment.horizontal == 2 { slack/2 } else { slack-inset });
    }
    var y = row.pos+max(1,row.size-font-(font*8+7)/14);
    if alignment.vertical == 1 { y = row.pos+1; }
    if alignment.vertical == 2 { y = row.pos+(row.size-font-3)/2; }
    if alignment.vertical == 3 { y = row.pos+row.size-font-4; }
    raster::draw_text_clipped(c,x,y,text[..],font,ink,
        col.pos+2,row.pos+1,col.pos+col.size-1,min(row.pos+row.size,bottom));
}

fn draw_sheet_grid(c: raster::Canvas&, lo: kgpui_layout::ChromeLayout, pal: kgpui_theme::Palette,
    spec: SpreadsheetSurfaceSpec, model: const xlsx::SpreadsheetModel&, calc: const formula::Workbook&) {
    let top = lo.workspace.y + kgpui_theme::FORMULA_BAR_HEIGHT;
    let first = grid_first_row(lo);
    let bottom = lo.status_bar.y;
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
    let shade = if pal.dark { raster::hex(0x1d3b2f) } else { raster::hex(0xcee4d9) };
    let target_col = if spec.input.active || spec.range_col < 0 { spec.active_col } else { spec.range_col };
    let target_row = if spec.input.active || spec.range_row < 0 { spec.active_row } else { spec.range_row };
    let left = min(spec.active_col,target_col);
    let right = max(spec.active_col,target_col);
    let upper = min(spec.active_row,target_row);
    let lower = max(spec.active_row,target_row);
    let ax,sw = grid_span(cols[..],left,right,GRID_LEFT);
    let ay,sh = grid_span(rows[..],upper,lower,first);
    let visible = sw > 0 && sh > 0;
    if visible {
        raster::fill_rect(c, ax + 1, ay + 1, sw - 1, sh - 1, pal.page_sheet);
        raster::fill_rect(c, ax + 2, ay + 2, sw - 3, sh - 3, shade);
    }

    raster::fill_rect(c, 0, first, end + 1, 1, line);
    raster::fill_rect(c, GRID_LEFT, top, 1, bottom - top, line);
    var text: u8[>..] = [];
    for col in cols {
        let x = col.pos;
        raster::fill_rect(c, x + col.size, top, 1, bottom - top, line);
        if col.index >= left && col.index <= right { raster::fill_rect(c, x + 1, top, col.size - 1, GRID_HEADER, header); }
        text.clear();
        xlsx_ops::col_to_letters(col.index, text);
        let tx = x + (col.size - raster::measure_canvas_text(c, text[..], 15)) / 2 + 2;
        raster::draw_text_clipped(c, tx, top + 1, text[..], 15, ink, x+1, top, x+col.size, first);
    }
    let font = max(6,(14*spec.zoom_pct+50)/100);
    for row in rows {
        let y = row.pos;
        if row.index >= upper && row.index <= lower { raster::fill_rect(c, 0, y + 1, GRID_LEFT, row.size - 1, header); }
        raster::fill_rect(c, 0, y + row.size, end + 1, 1, line);
        text.clear();
        format(text, row.index + 1);
        let tx = (GRID_LEFT - raster::measure_canvas_text(c, text[..], 15)) / 2 + 2;
        raster::draw_text_clipped(c, tx, y + (row.size-19)/2, text[..], 15, ink, 0, y+1, GRID_LEFT, min(y+row.size,bottom));
    }
    // Use the cheaper traversal for sparse sheets or very narrow rows and
    // columns. Large documents only probe cells inside the visible bands.
    if calc.cells.len < rows.len*cols.len {
        for cell in calc.cells {
            if cell.sheet != model.active_sheet { continue; }
            let r = grid_band_at(rows[..],cell.row);
            let k = grid_band_at(cols[..],cell.col);
            if r >= rows.len || k >= cols.len || rows[r].index != cell.row || cols[k].index != cell.col { continue; }
            let alignment = xlsx::grid_alignment(model,model.active_sheet,cell.row,cell.col);
            draw_grid_value(c,rows[r],cols[k],cell.cached,alignment,font,bottom,ink,text);
        }
    } else {
        for row in rows {
            for col in cols {
                let n = formula::find_cell(calc, model.active_sheet, row.index, col.index);
                if n >= 0 {
                    let alignment = xlsx::grid_alignment(model,model.active_sheet,row.index,col.index);
                    draw_grid_value(c,row,col,calc.cells[n].cached,alignment,font,bottom,ink,text);
                }
            }
        }
    }
    raster::stroke_rect(c, 0, top, w, bottom - top, 1, if pal.dark { raster::rgba(60, 207, 145, 60) } else { raster::rgba(16, 124, 65, 60) });
    raster::fill_rect(c, 0, top, GRID_LEFT, GRID_HEADER - 1, if pal.dark { raster::hex(0x181c22) } else { raster::hex(0xfafcfb) });
    let grip = raster::hex(0xdddddd);
    raster::fill_rect(c, GRID_LEFT + 1, top, 3, GRID_HEADER, grip);
    raster::fill_rect(c, 0, first - 1, GRID_LEFT + 1, 3, grip);
    if visible {
        if spec.input.active && sw > 3 && sh > 3 {
            raster::fill_rect(c,ax+1,ay+1,sw-1,sh-1,pal.page_sheet);
            draw_cell_entry(c,spec.input,ink,ax+4,ay+max(2,(sh-font)/2),min(w,ax+sw-2),min(bottom,ay+sh-1),font);
        }
        raster::stroke_rect(c, ax, ay, sw + 1, sh + 1, 1, pal.accent);
        let far_edge = if pal.dark { raster::hex(0x3fcf92) } else { raster::hex(0x137e43) };
        raster::fill_rect(c, ax + 1, ay + sh, sw - 2, 1, far_edge);
        raster::fill_rect(c, ax + sw, ay + 1, 1, sh - 2, far_edge);
        raster::fill_rect(c, ax + sw - 1, ay + sh - 1, 6, 6, pal.page_sheet);
        raster::fill_rect(c, ax + sw, ay + sh, 4, 4, pal.accent);
    }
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

fn draw_sheet_footer(c: raster::Canvas&, lo: kgpui_layout::ChromeLayout, pal: kgpui_theme::Palette,
    english: bool, zoom: i64, address: const u8[:], model: const xlsx::SpreadsheetModel&, calc: const formula::Workbook&) {
    let w = lo.viewport.w;
    let y = lo.status_bar.y;
    let h = lo.status_bar.h;
    let mid = y + h / 2 + 1;
    let edge = if pal.dark { raster::hex(0x3a414a) } else { raster::hex(0xe5e9e7) };
    let dim = if pal.dark { pal.body } else { raster::hex(0xd5d5d5) };
    raster::fill_rect(c, 0, y, w, h, if pal.dark { raster::hex(0x181c22) } else { raster::hex(0xfafcfb) });
    raster::fill_rect(c, 0, y, w, 1, edge);
    // Sheet navigation, worksheet list and add-sheet affordances.
    let compact = w <= 700;
    let shift = if compact { 46 } else { 0 };
    if !compact {
        raster::draw_line(c, 17, mid - 4, 13, mid, dim);
        raster::draw_line(c, 13, mid, 17, mid + 4, dim);
        raster::draw_line(c, 37, mid - 4, 41, mid, dim);
        raster::draw_line(c, 41, mid, 37, mid + 4, dim);
    }
    raster::draw_line(c, 56 - shift, mid - 3, 62 - shift, mid - 6, pal.muted);
    raster::draw_line(c, 62 - shift, mid - 6, 68 - shift, mid - 3, pal.muted);
    for offset in 2 {
        let base = mid - 3 + offset * 5;
        raster::draw_line(c, 56 - shift, base, 62 - shift, base + 3, pal.muted);
        raster::draw_line(c, 62 - shift, base + 3, 68 - shift, base, pal.muted);
    }
    raster::fill_rect(c, 87 - shift, mid - 5, 1, 10, pal.accent);
    raster::fill_rect(c, 82 - shift, mid, 11, 1, pal.accent);
    let left, right, slot_w, first = sheet_tab_layout(w, model.active_sheet, model.sheet_count);
    let status_w = w - right;
    var tab_x = left;
    var si = 0;
    var start = 0;
    for pos in calc.sheet_names.len + 1 {
        if tab_x >= right || si >= model.sheet_count { break; }
        if pos < calc.sheet_names.len && calc.sheet_names[pos] != '\n' { continue; }
        if si < first { si++; start = pos + 1; continue; }
        let name = calc.sheet_names[start..pos];
        let active = si == model.active_sheet;
        let tab_w = min(right - tab_x, slot_w);
        if active {
            raster::fill_rect(c, tab_x, y + 1, tab_w, h - 1, if pal.dark { raster::hex(0x181f25) } else { raster::hex(0xf5faf7) });
            raster::fill_rect(c, tab_x + 9, y + h - 2, tab_w - 17, 2, pal.accent);
        }
        raster::fill_rect(c, tab_x, y + 1, 1, h - 1, edge);
        raster::draw_text_clipped(c, tab_x + 16, mid - 7, name, 11, if active { pal.accent } else { pal.ink },
            tab_x + 4, y + 1, tab_x + tab_w - (if compact { 18 } else { 5 }), y + h);
        if compact && tab_w >= 64 {
            raster::draw_line(c, tab_x + tab_w - 15, mid - 2, tab_x + tab_w - 11, mid + 1, pal.muted);
            raster::draw_line(c, tab_x + tab_w - 11, mid + 1, tab_x + tab_w - 7, mid - 2, pal.muted);
        }
        tab_x += tab_w;
        start = pos + 1;
        si++;
    }
    raster::fill_rect(c, tab_x, y + 1, 1, h - 1, edge);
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
        raster::fill_rounded_rect(c, zx, mid - 11, 22, 22, 4, if pal.dark { raster::hex(0x1b2c2c) } else { raster::hex(0xe5f1ea) });
        raster::stroke_rect(c, zx + 6, mid - 6, 11, 11, 1, pal.accent);
        for i in 2 {
            raster::fill_rect(c, zx + 9 + 4 * i, mid - 6, 1, 11, pal.accent);
            raster::fill_rect(c, zx + 6, mid - 3 + 4 * i, 11, 1, pal.accent);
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
    draw_office_ribbon(c, lo.viewport.w, surface, spec.theme_mode, spec.ribbon_collapsed, spec.english);
    if !spec.ribbon_collapsed {
        let selected = xlsx::grid_alignment(model,model.active_sheet,spec.active_row,spec.active_col);
        draw_sheet_ribbon(c,lo.viewport.w,pal,spec.english,spec.ribbon_scroll,selected,spec.alignment_enabled,spec.format_focus);
    }
    if spec.show_table_tab && lo.viewport.w > 640 {
        raster::draw_text(c, 520, 10, if spec.english { "Table Design" } else { "表格设计" }, 13, pal.accent);
    }
    var address: u8[>..] = [];
    xlsx_ops::make_a1(spec.active_row, spec.active_col, address);
    let idx = formula::find_cell(calc, model.active_sheet, spec.active_row, spec.active_col);
    draw_sheet_formula(c, lo, pal, address[..], calc, idx,spec.input);
    draw_sheet_grid(c, lo, pal, spec, model, calc);
    draw_sheet_footer(c, lo, pal, spec.english, spec.zoom_pct, address[..], model, calc);
    return true;
}
