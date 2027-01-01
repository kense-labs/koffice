// Pure K Spreadsheet Domain Model:
// Sparse grid, 1900/1904 date serials, number formatting, borders/fills/merges,
// structured tables, conditional formatting, data validation, auto-filter,
// multi-key sort, named ranges, pivot aggregation, print setup, CSV/TSV parser,
// and on_derived_change dirty-state isolation.
namespace xlsx;
import std;
import math;
import fmt;
import koffice_policy;
import koffice_formula;

const DATE_1900: i64 = 1900;
const DATE_1904: i64 = 1904;

const DV_LIST: i64 = 0;
const DV_WHOLE: i64 = 1;
const DV_DECIMAL: i64 = 2;
const DV_TEXT_LEN: i64 = 3;
const DV_CUSTOM: i64 = 4;

const CF_CELL_IS: i64 = 0;
const CF_CONTAINS_TEXT: i64 = 1;
const CF_TOP: i64 = 2;
const CF_DUPLICATE: i64 = 3;
const CF_DATA_BAR: i64 = 4;
const CF_COLOR_SCALE: i64 = 5;
const CF_ICON_SET: i64 = 6;

const PIVOT_SUM: i64 = 0;
const PIVOT_COUNT: i64 = 1;
const PIVOT_AVG: i64 = 2;
const PIVOT_MIN: i64 = 3;
const PIVOT_MAX: i64 = 4;

struct MergeRange {
    sheet: i64 = 0,
    r0: i64 = 0,
    c0: i64 = 0,
    r1: i64 = 0,
    c1: i64 = 0,
}

struct CellStyle {
    bold: bool = false,
    italic: bool = false,
    underline: bool = false,
    font_size_pt: i64 = 11,
    fill_rgb: u32 = 0xFFFFFF,
    text_rgb: u32 = 0x171717,
    border_mask: i64 = 0, // bit 0=top, 1=right, 2=bottom, 3=left
    align: i64 = 0,       // 0=general, 1=left, 2=center, 3=right
    wrap_text: bool = false,
    num_fmt: u8[..32] = "General",
}

struct DataValidation {
    sheet: i64 = 0,
    r0: i64 = 0,
    c0: i64 = 0,
    r1: i64 = 0,
    c1: i64 = 0,
    kind: i64 = DV_LIST,
    min_val: f64 = 0.0,
    max_val: f64 = 0.0,
    list_csv: u8[..256] = "", // comma-separated allowed items or INDIRECT ref
    allow_blank: bool = true,
}

struct CondFormatRule {
    sheet: i64 = 0,
    r0: i64 = 0,
    c0: i64 = 0,
    r1: i64 = 0,
    c1: i64 = 0,
    kind: i64 = CF_CELL_IS,
    threshold: f64 = 0.0,
    threshold2: f64 = 0.0,
    op: u8[..8] = "gt", // gt, lt, eq, gte, lte, neq, between, notBtw
    match_text: u8[..64] = "",
    fill_set: bool = true,
    fill_rgb: u32 = 0xFFF3CD,
    text_set: bool = false,
    text_rgb: u32 = 0xB91C1C,
    icon_style: i64 = 0, // 0=trafficLights, 1=arrows/triangles
}

struct AutoFilterRange {
    sheet: i64 = 0,
    r0: i64 = 0,
    c0: i64 = 0,
    r1: i64 = 0,
    c1: i64 = 0,
}

struct SheetChart {
    sheet: i64 = 0,
    kind: i64 = 0, // 0=bar, 1=line, 2=pie
    r0: i64 = 0,
    c0: i64 = 0,
    r1: i64 = 0,
    c1: i64 = 0,
    title: u8[..64] = "",
    val_start: i64 = 0,
    val_count: i64 = 0,
    cat_start: i64 = 0,
    cat_count: i64 = 0,
    show_values: bool = false,
    show_legend: bool = false,
    ser_name_start: i64 = 0,
    ser_name_count: i64 = 0,
    series_count: i64 = 0,
    series_starts: i64[8] = [0; 8],
    series_lens: i64[8] = [0; 8],
    series_rgb_set: bool[8] = [false; 8],
    series_rgb: u32[8] = [0; 8],
}

struct ChartCatLabel {
    text: u8[..32] = "",
}

struct NamedRange {
    name: u8[..64] = "",
    sheet_scope: i64 = -1, // -1 = workbook scope
    ref_expr: u8[..128] = "",
}

struct CellComment {
    sheet: i64 = 0,
    row: i64 = 0,
    col: i64 = 0,
    author: u8[..48] = "",
    text: u8[..256] = "",
}

struct SheetTabColor {
    sheet: i64 = 0,
    rgb: u32 = 0x107C41,
}

struct SheetPageBreak {
    sheet: i64 = 0,
    index: i64 = 0,
    is_col: bool = false,
}

struct SheetTableBand {
    sheet: i64 = 0,
    r0: i64 = 0,
    c0: i64 = 0,
    r1: i64 = 0,
    c1: i64 = 0,
    banded_rows: bool = true,
    totals_row: bool = false,
}

struct SheetSparkline {
    sheet: i64 = 0,
    row: i64 = 0,
    col: i64 = 0,
    r0: i64 = 0,
    c0: i64 = 0,
    r1: i64 = 0,
    c1: i64 = 0,
    is_bar: bool = false,
    rgb: u32 = 0x2563EB,
}

struct PrintSetup {
    landscape: bool = false,
    fit_to_width: i64 = 1,
    fit_to_height: i64 = 0,
    repeat_rows_top: i64 = 0,
    gridlines: bool = true,
}

struct PivotRow {
    key: u8[..formula::MAX_TEXT_BYTES] = "",
    value: f64 = 0.0,
    count: i64 = 0,
}

// Half-open sheet coordinates. A hidden run has zero pitch and is
// skipped as one interval even when it spans thousands of hidden columns.
struct SheetDimension {
    sheet: i64,
    first: i64,
    after: i64,
    pitch: i64,
}

// Direct SpreadsheetML alignment is independent of values. A formatted
// blank has no formula-engine entry but retains its style on later input.
struct GridAlignment {
    horizontal: i64 = 0, // unspecified, left, center, right
    vertical: i64 = 0,   // unspecified, top, center, bottom
    wrap_text: bool = false,
    indent: i64 = 0,
    shrink_to_fit: bool = false,
    text_rotation: i64 = 0,
}

struct AlignedCell {
    key: i64,
    alignment: GridAlignment,
}

struct GridCellStyle {
    fill_set: bool = false,
    fill_rgb: u32 = 0xFFFFFF,
    text_set: bool = false,
    text_rgb: u32 = 0x000000,
    bold: bool = false,
    italic: bool = false,
    underline: bool = false,
    strike: bool = false,
    font_size_pt: i64 = 0,
    num_fmt_id: i64 = 0,
    neg_red: bool = false,
    border_mask: i64 = 0, // bit 0=top, 1=right, 2=bottom, 3=left, 4=diagUp, 5=diagDown
    border_rgb: u32 = 0xC8CDD0,
    border_style: i64 = 0, // 0=thin, 1=medium/thick, 2=double, 3=dashed/dotted
}

struct StyledCell {
    key: i64,
    style: GridCellStyle,
}

struct GridPane {
    rows: i64 = 0,
    cols: i64 = 0,
    first_row: i64 = 0,
    first_col: i64 = 0,
}

root struct SpreadsheetModel {
    grid_panes: GridPane[>..] = [],
    default_alignment: GridAlignment = GridAlignment { .. },
    aligned_cells: AlignedCell[>..] = [],
    default_style: GridCellStyle = GridCellStyle { .. },
    styled_cells: StyledCell[>..] = [],
    date_system: i64 = DATE_1900,
    dirty: bool = false,
    has_defined_names: bool = false,
    active_sheet: i64 = 0,
    sheet_count: i64 = 1,
    active_row: i64 = 0,
    active_col: i64 = 0,
    row_dimensions: SheetDimension[>..] = [],
    column_dimensions: SheetDimension[>..] = [],
    used_columns: i64[>..] = [],
    measured_cells: i64 = 0,
    merges: MergeRange[>..] = [],
    validations: DataValidation[>..] = [],
    cond_formats: CondFormatRule[>..] = [],
    auto_filters: AutoFilterRange[>..] = [],
    charts: SheetChart[>..] = [],
    chart_vals: f64[>..] = [],
    chart_cats: ChartCatLabel[>..] = [],
    chart_ser_names: ChartCatLabel[>..] = [],
    named_ranges: NamedRange[>..] = [],
    comments: CellComment[>..] = [],
    tab_colors: SheetTabColor[>..] = [],
    page_breaks: SheetPageBreak[>..] = [],
    table_bands: SheetTableBand[>..] = [],
    sparklines: SheetSparkline[>..] = [],
    hide_gridlines: i64[>..] = [],
    print_setup: PrintSetup = PrintSetup { .. },
}

fn sheet_shows_gridlines(m: const SpreadsheetModel&, sheet: i64) -> bool {
    for s in m.hide_gridlines {
        if s == sheet { return false; }
    }
    return true;
}

fn grid_alignment(m: const SpreadsheetModel&, sheet: i64, row: i64, col: i64) -> GridAlignment {
    let key = formula::cell_hash_key(sheet,row,col);
    var lo = 0;
    var hi = m.aligned_cells.len;
    while lo < hi {
        let mid = (lo + hi) / 2;
        let cell = m.aligned_cells[mid];
        if cell.key == key { return cell.alignment; }
        if cell.key < key { lo = mid+1; } else { hi = mid; }
    }
    return m.default_alignment;
}

fn selection_aligned(m: const SpreadsheetModel&, top: i64, left: i64, bottom: i64, right: i64, command: i64) -> bool {
    for row in top..bottom+1 {
        for col in left..right+1 {
            let cell = grid_alignment(m,m.active_sheet,row,col);
            if command <= 3 && cell.horizontal != command { return false; }
            if command > 3 && cell.vertical != command-3 { return false; }
        }
    }
    return true;
}

fn grid_cell_style(m: const SpreadsheetModel&, sheet: i64, row: i64, col: i64) -> GridCellStyle {
    let key = formula::cell_hash_key(sheet, row, col);
    var lo = 0;
    var hi = m.styled_cells.len;
    while lo < hi {
        let mid = (lo + hi) / 2;
        let cell = m.styled_cells[mid];
        if cell.key == key { return cell.style; }
        if cell.key < key { lo = mid + 1; } else { hi = mid; }
    }
    return m.default_style;
}

fn set_grid_cell_style(m: SpreadsheetModel&, sheet: i64, row: i64, col: i64, st: GridCellStyle) {
    let key = formula::cell_hash_key(sheet, row, col);
    var lo = 0;
    var hi = m.styled_cells.len;
    while lo < hi {
        let mid = (lo + hi) / 2;
        let cell = m.styled_cells[mid];
        if cell.key == key {
            m.styled_cells[mid].style = st;
            return;
        }
        if cell.key < key { lo = mid + 1; } else { hi = mid; }
    }
    let entry = StyledCell { key: key, style: st };
    m.styled_cells.push(entry);
    var i = m.styled_cells.len - 1;
    while i > lo {
        m.styled_cells[i] = m.styled_cells[i - 1];
        i--;
    }
    m.styled_cells[lo] = entry;
}

fn set_band_pitch(dims: SheetDimension[>..]&, sheet: i64, index: i64, pitch: i64) {
    let clamped = clamp(pitch, 16, 480);
    for i in dims.len {
        if dims[i].sheet == sheet && dims[i].first == index && dims[i].after == index + 1 {
            dims[i].pitch = clamped;
            return;
        }
    }
    let item = SheetDimension { sheet: sheet, first: index, after: index + 1, pitch: clamped };
    var pos = dims.len;
    for i in dims.len {
        if dims[i].sheet > sheet || (dims[i].sheet == sheet && dims[i].first > index) {
            pos = i;
            break;
        }
    }
    dims.push(item);
    var j = dims.len - 1;
    while j > pos {
        dims[j] = dims[j - 1];
        j--;
    }
    dims[pos] = item;
}

fn find_merge(m: const SpreadsheetModel&, sheet: i64, row: i64, col: i64) -> i64 {
    for i in m.merges.len {
        let mr = m.merges[i];
        if mr.sheet == sheet && row >= mr.r0 && row <= mr.r1 && col >= mr.c0 && col <= mr.c1 {
            return i;
        }
    }
    return -1;
}

fn model_init(m: SpreadsheetModel&, calc: formula::Workbook&) {
    m.default_alignment = GridAlignment { .. };
    m.aligned_cells.clear();
    m.default_style = GridCellStyle { .. };
    m.styled_cells.clear();
    m.date_system = DATE_1900;
    m.dirty = false;
    m.has_defined_names = false;
    m.active_sheet = 0;
    m.sheet_count = 1;
    m.active_row = 0;
    m.active_col = 0;
    calc.sheet_names.clear();
    calc.sheet_count = 0;
    calc.cells.clear();
    calc.formulas.clear();
    calc.tables.clear();
    calc.table_cols.clear();
    calc.recalc_count = 0;
    m.grid_panes.clear();
    m.row_dimensions.clear();
    m.column_dimensions.clear();
    m.used_columns.clear();
    m.measured_cells = 0;
    m.merges.clear();
    m.validations.clear();
    m.cond_formats.clear();
    m.auto_filters.clear();
    m.charts.clear();
    m.chart_vals.clear();
    m.chart_cats.clear();
    m.chart_ser_names.clear();
    m.named_ranges.clear();
    formula::add_sheet(calc, "Sheet1");
}

// Validate worksheet name per OOXML/Excel specification (1..31 chars, no : \ / ? * [ ]).
fn is_valid_sheet_name(name: const u8[:]) -> bool {
    if !policy::xlsx_sheet_name_len_ok(name.len) { return false; }
    for ch in name {
        if ch == ':' || ch == '\\' || ch == '/' || ch == '?' || ch == '*' || ch == '[' || ch == ']' {
            return false;
        }
    }
    return true;
}

// User edit marks workbook dirty; derived recalculation NEVER flips clean -> dirty.
fn user_set_number(m: SpreadsheetModel&, calc: formula::Workbook&, sheet: i64, row: i64, col: i64, v: f64) -> bool {
    if !policy::spreadsheet_coord_ok(row, col) { return false; }
    formula::set_cell_value(calc, sheet, row, col, formula::val_num(v));
    m.dirty = policy::dirty_after_change(m.dirty, true);
    return true;
}

fn user_set_text(m: SpreadsheetModel&, calc: formula::Workbook&, sheet: i64, row: i64, col: i64, s: const u8[:]) -> bool {
    if !policy::spreadsheet_coord_ok(row, col) { return false; }
    formula::set_cell_value(calc, sheet, row, col, formula::val_text(s));
    m.dirty = policy::dirty_after_change(m.dirty, true);
    return true;
}

fn user_set_formula(m: SpreadsheetModel&, calc: formula::Workbook&, sheet: i64, row: i64, col: i64, expr: const u8[:]) -> bool {
    if !policy::spreadsheet_coord_ok(row, col) { return false; }
    formula::set_cell_formula(calc, sheet, row, col, expr);
    m.dirty = policy::dirty_after_change(m.dirty, true);
    return true;
}

// Derived recalculation strictly preserves m.dirty via Z3-proved policy::dirty_after_change.
fn on_derived_recalculate(m: SpreadsheetModel&, calc: formula::Workbook&) -> i64 {
    let n = formula::recalculate_all(calc);
    m.dirty = policy::dirty_after_change(m.dirty, false);
    return n;
}

// Add merged range, rejecting overlapping merges on the same sheet.
fn add_merge(m: SpreadsheetModel&, sheet: i64, r0: i64, c0: i64, r1: i64, c1: i64) -> bool {
    let ra = min(r0, r1); let rb = max(r0, r1);
    let ca = min(c0, c1); let cb = max(c0, c1);
    if !policy::spreadsheet_coord_ok(ra, ca) || !policy::spreadsheet_coord_ok(rb, cb) { return false; }
    for ex in m.merges {
        if ex.sheet != sheet { continue; }
        if !(rb < ex.r0 || ra > ex.r1 || cb < ex.c0 || ca > ex.c1) { return false; }
    }
    m.merges.push(MergeRange { sheet: sheet, r0: ra, c0: ca, r1: rb, c1: cb });
    m.dirty = policy::dirty_after_change(m.dirty, true);
    return true;
}

// Validate a candidate cell value against a DataValidation rule.
fn check_validation(dv: DataValidation, val_text: const u8[:], num_val: f64, is_num: bool) -> bool {
    if val_text.len == 0 && !is_num { return dv.allow_blank; }
    if dv.kind == DV_LIST {
        var pos = 0;
        let csv = dv.list_csv[..];
        while pos <= csv.len {
            var e = pos;
            while e < csv.len && csv[e] != ',' { e++; }
            if trim(csv[pos..e]) == trim(val_text) { return true; }
            if e >= csv.len { break; }
            pos = e + 1;
        }
        return false;
    }
    if dv.kind == DV_WHOLE || dv.kind == DV_DECIMAL {
        if !is_num { return false; }
        if dv.kind == DV_WHOLE && num_val != floor(num_val) { return false; }
        return num_val >= dv.min_val && num_val <= dv.max_val;
    }
    if dv.kind == DV_TEXT_LEN {
        let ln = val_text.len as f64;
        return ln >= dv.min_val && ln <= dv.max_val;
    }
    return true;
}

// Evaluate Conditional Formatting rule against a numeric or text value.
fn eval_cond_format(cf: CondFormatRule, num_val: f64, is_num: bool, txt: const u8[:]) -> bool {
    if cf.kind == CF_CELL_IS && is_num {
        if cf.op[..] == "gt" { return num_val > cf.threshold; }
        if cf.op[..] == "gte" { return num_val >= cf.threshold; }
        if cf.op[..] == "lt" { return num_val < cf.threshold; }
        if cf.op[..] == "lte" { return num_val <= cf.threshold; }
        if cf.op[..] == "eq" { return num_val == cf.threshold; }
        if cf.op[..] == "neq" { return num_val != cf.threshold; }
        if cf.op[..] == "between" {
            let lo = min(cf.threshold, cf.threshold2);
            let hi = max(cf.threshold, cf.threshold2);
            return num_val >= lo && num_val <= hi;
        }
        if cf.op[..] == "notBtw" {
            let lo = min(cf.threshold, cf.threshold2);
            let hi = max(cf.threshold, cf.threshold2);
            return num_val < lo || num_val > hi;
        }
    }
    if cf.kind == CF_CONTAINS_TEXT {
        return find(txt, cf.match_text[..]) >= 0;
    }
    return false;
}

// 1900 / 1904 Excel date serial helpers (Howard Hinnant civil-from-days algorithm).
fn days_from_civil(y: i64, m: i64, d: i64) -> i64 {
    var yr = y;
    if m <= 2 { yr -= 1; }
    let era = if yr >= 0 { yr / 400 } else { (yr - 399) / 400 };
    let yoe = yr - era * 400;
    let mp = if m > 2 { m - 3 } else { m + 9 };
    let doy = (153 * mp + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    return era * 146097 + doe - 719468; // days since 1970-01-01
}

fn civil_from_days(z_in: i64) -> i64, i64, i64 {
    let z = z_in + 719468;
    let era = if z >= 0 { z / 146097 } else { (z - 146096) / 146097 };
    let doe = z - era * 146097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    var y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    if m <= 2 { y += 1; }
    return y, m, d;
}

fn ymd_to_serial(y: i64, m: i64, d: i64, date_system: i64) -> i64 {
    if !policy::xlsx_date_system_ok(date_system) { return 0; }
    let days = days_from_civil(y, m, d);
    if date_system == DATE_1904 {
        return days - days_from_civil(1904, 1, 1);
    }
    // 1900 date system: serial 1 = 1900-01-01, serial 60 = phantom 1900-02-29
    let base = days_from_civil(1899, 12, 31);
    var ser = days - base;
    if ser >= 60 { ser += 1; }
    return ser;
}

fn serial_to_ymd(serial: i64, date_system: i64) -> i64, i64, i64 {
    if date_system == DATE_1904 {
        return civil_from_days(days_from_civil(1904, 1, 1) + serial);
    }
    if serial == 60 { return 1900, 2, 29; }
    let adj = if serial > 60 { serial - 1 } else { serial };
    return civil_from_days(days_from_civil(1899, 12, 31) + adj);
}

fn append_int_grouped(val: i64, out: u8[>..]&) {
    var digits: u8[>..] = [];
    let neg = val < 0;
    var av = if neg { -val } else { val };
    if av == 0 {
        out.push('0');
        return;
    }
    while av > 0 {
        digits.push(('0' as i64 + (av % 10)) as u8);
        av /= 10;
    }
    if neg { out.push('-'); }
    var i = digits.len - 1;
    while i >= 0 {
        out.push(digits[i]);
        if i > 0 && i % 3 == 0 { out.push(','); }
        i--;
    }
}

fn format_grid_number(val: f64, num_fmt_id: i64, date_system: i64, out: u8[>..]&) -> bool {
    if num_fmt_id <= 0 { return false; }
    if num_fmt_id == 9 {
        out.clear();
        let pct = floor(val * 100.0 + (if val < 0.0 { -0.5 } else { 0.5 })) as i64;
        format(out, pct);
        out.push('%');
        return true;
    }
    if num_fmt_id == 10 {
        out.clear();
        let neg = val < 0.0;
        let av = if neg { -val } else { val };
        if neg { out.push('-'); }
        let scaled = floor(av * 10000.0 + 0.5) as i64;
        format(out, scaled / 100);
        out.push('.');
        let frac = scaled % 100;
        if frac < 10 { out.push('0'); }
        format(out, frac);
        out.push('%');
        return true;
    }
    if num_fmt_id == 1 || num_fmt_id == 3 {
        out.clear();
        let rounded = floor(val + (if val < 0.0 { -0.5 } else { 0.5 })) as i64;
        if num_fmt_id == 3 { append_int_grouped(rounded, out); } else { format(out, rounded); }
        return true;
    }
    if num_fmt_id == 2 || num_fmt_id == 4 {
        out.clear();
        let neg = val < 0.0;
        let av = if neg { -val } else { val };
        if neg { out.push('-'); }
        let cents = floor(av * 100.0 + 0.5) as i64;
        let whole = cents / 100;
        let frac = cents % 100;
        if num_fmt_id == 4 { append_int_grouped(whole, out); } else { format(out, whole); }
        out.push('.');
        if frac < 10 { out.push('0'); }
        format(out, frac);
        return true;
    }
    if num_fmt_id == 11 {
        out.clear();
        if val == 0.0 {
            out.append("0.00E+00");
            return true;
        }
        let neg = val < 0.0;
        var av = if neg { -val } else { val };
        if neg { out.push('-'); }
        var exp = 0;
        var steps = 0;
        while av >= 10.0 && steps < 310 { av /= 10.0; exp++; steps++; }
        while av < 1.0 && av > 0.0 && steps < 310 { av *= 10.0; exp--; steps++; }
        var scaled = floor(av * 100.0 + 0.5) as i64;
        if scaled >= 1000 { scaled = 100; exp++; }
        format(out, scaled / 100);
        out.push('.');
        let frac = scaled % 100;
        if frac < 10 { out.push('0'); }
        format(out, frac);
        out.push('E');
        if exp < 0 { out.push('-'); exp = -exp; } else { out.push('+'); }
        if exp < 10 { out.push('0'); }
        format(out, exp);
        return true;
    }
    if num_fmt_id == 38 || num_fmt_id == 40 {
        out.clear();
        let neg = val < 0.0;
        let av = if neg { -val } else { val };
        if neg { out.push('('); }
        if num_fmt_id == 38 {
            append_int_grouped(floor(av + 0.5) as i64, out);
        } else {
            let cents = floor(av * 100.0 + 0.5) as i64;
            append_int_grouped(cents / 100, out);
            out.push('.');
            let frac = cents % 100;
            if frac < 10 { out.push('0'); }
            format(out, frac);
        }
        if neg { out.push(')'); }
        return true;
    }
    if num_fmt_id == 5 || num_fmt_id == 6 || num_fmt_id == 7 || num_fmt_id == 8 || num_fmt_id == 44 || num_fmt_id == 165 || num_fmt_id == 166 {
        out.clear();
        let neg = val < 0.0;
        let av = if neg { -val } else { val };
        let use_parens = neg && (num_fmt_id == 6 || num_fmt_id == 8 || num_fmt_id == 44);
        if use_parens { out.push('('); }
        else if neg { out.push('-'); }
        if num_fmt_id == 165 { out.append("¥"); }
        else if num_fmt_id == 166 { out.append("€"); }
        else { out.push('$'); }
        if num_fmt_id == 5 || num_fmt_id == 6 {
            let rounded = floor(av + 0.5) as i64;
            append_int_grouped(rounded, out);
        } else {
            let cents = floor(av * 100.0 + 0.5) as i64;
            append_int_grouped(cents / 100, out);
            out.push('.');
            let frac = cents % 100;
            if frac < 10 { out.push('0'); }
            format(out, frac);
        }
        if use_parens { out.push(')'); }
        return true;
    }
    if (num_fmt_id >= 14 && num_fmt_id <= 17) || num_fmt_id == 22 {
        format_number(val, "YYYY-MM-DD", date_system, out);
        return true;
    }
    return false;
}

// Number formatter supporting General, percent, currency, fixed decimals, and ISO dates.
fn format_number(val: f64, fmt_code: const u8[:], date_system: i64, out: u8[>..]&) {
    out.clear();
    if fmt_code == "0.0%" || fmt_code == "0%" {
        let pct = val * 100.0;
        let scaled = floor(pct * 10.0 + 0.5) as i64;
        if fmt_code == "0%" {
            format(out, floor(pct + 0.5) as i64);
        } else {
            format(out, scaled / 10);
            out.push('.');
            format(out, abs(scaled % 10));
        }
        out.push('%');
        return;
    }
    if fmt_code == "YYYY-MM-DD" {
        let y, mo, dy = serial_to_ymd(floor(val) as i64, date_system);
        format(out, y); out.push('-');
        if mo < 10 { out.push('0'); } format(out, mo); out.push('-');
        if dy < 10 { out.push('0'); } format(out, dy);
        return;
    }
    if fmt_code == "$#,##0.00" || fmt_code == "0.00" {
        if fmt_code[0] == '$' { out.push('$'); }
        let neg = val < 0.0;
        let av = if neg { -val } else { val };
        if neg { out.push('-'); }
        let cents = floor(av * 100.0 + 0.5) as i64;
        let whole = cents / 100;
        let frac = cents % 100;
        format(out, whole);
        out.push('.');
        if frac < 10 { out.push('0'); }
        format(out, frac);
        return;
    }
    if val == floor(val) && val >= -9e15 && val <= 9e15 {
        format(out, val as i64);
    } else {
        format(out, val);
    }
}

// Pivot Table grouping & aggregation (SUM/COUNT/AVG/MIN/MAX) over (key_col, val_col) in a sheet.
fn compute_pivot(
    calc: const formula::Workbook&,
    sheet: i64,
    r0: i64,
    r1: i64,
    key_col: i64,
    val_col: i64,
    agg: i64,
    out: PivotRow[>..]&
) {
    out.clear();
    var r = r0;
    while r <= r1 {
        let ki = formula::find_cell(calc, sheet, r, key_col);
        let vi = formula::find_cell(calc, sheet, r, val_col);
        if ki >= 0 && vi >= 0 {
            let kv = calc.cells[ki].cached;
            let vv = calc.cells[vi].cached;
            if kv.kind == formula::VAL_TEXT && vv.kind == formula::VAL_NUMBER {
                var found = -1;
                for i in out.len {
                    if out[i].key[..] == kv.text[..] { found = i; break; }
                }
                if found < 0 {
                    var pr = PivotRow { value: vv.num, count: 1, .. };
                    pr.key.append(kv.text[..]);
                    out.push(pr);
                } else {
                    var pr = out[found];
                    pr.count++;
                    if agg == PIVOT_SUM || agg == PIVOT_AVG { pr.value += vv.num; }
                    else if agg == PIVOT_MIN && vv.num < pr.value { pr.value = vv.num; }
                    else if agg == PIVOT_MAX && vv.num > pr.value { pr.value = vv.num; }
                    out[found] = pr;
                }
            }
        }
        r++;
    }
    for i in out.len {
        var pr = out[i];
        if agg == PIVOT_COUNT { pr.value = pr.count; }
        else if agg == PIVOT_AVG && pr.count > 0 { pr.value = pr.value / pr.count; }
        out[i] = pr;
    }
}

// Parse one RFC-4180 CSV or TSV line into cell slices (stored in flat pool + offsets).
struct ParsedField {
    off: i64 = 0,
    len: i64 = 0,
}

fn parse_delimited_line(line: const u8[:], delim: u8, pool: u8[>..]&, fields: ParsedField[>..]&) {
    fields.clear();
    var i = 0;
    while i <= line.len {
        let off = pool.len;
        if i < line.len && line[i] == '"' {
            i++;
            while i < line.len {
                if line[i] == '"' {
                    if i + 1 < line.len && line[i + 1] == '"' {
                        pool.push('"');
                        i += 2;
                    } else {
                        i++;
                        break;
                    }
                } else {
                    pool.push(line[i]);
                    i++;
                }
            }
            while i < line.len && line[i] != delim { i++; }
        } else {
            while i < line.len && line[i] != delim {
                pool.push(line[i]);
                i++;
            }
        }
        fields.push(ParsedField { off: off, len: pool.len - off });
        if i < line.len && line[i] == delim { i++; } else { break; }
    }
}
