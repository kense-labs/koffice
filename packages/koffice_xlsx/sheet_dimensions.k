// Import view geometry without rewriting any worksheet metadata.
namespace xlsx_io;
import std;
import math;
import encoding.xml;
import koffice_opc;
import koffice_xml;
import koffice_docx;
import koffice_formula;
import .workbook;

fn width_px(width: f64, digit: f64) -> f64 {
    return floor((width + floor(128.0/digit+0.5)/256.0)*digit);
}

fn width_error(width: f64, digit: f64) -> f64 {
    let chars = floor((width_px(width,digit)-5.0)/digit*100.0+0.5)/100.0;
    let roundtrip = floor((chars*digit+5.0)/digit*256.0+0.5)/256.0;
    return abs(width-roundtrip);
}

// SheetJS estimates the maximum digit width using the first column's
// 1/256-character width. Integer widths normally keep the six-pixel default.
fn digit_width(width: f64) -> f64 {
    var best = 6.0;
    var error = width_error(width,best);
    if error <= 0.005 { return best; }
    for i in 1..15 {
        let candidate = i as f64;
        let diff = width_error(width,candidate);
        if diff <= error { error = diff; best = candidate; }
    }
    return best;
}

fn dimension_run(runs: xlsx::SheetDimension[>..]&, sheet: i64, first: i64, after: i64, pitch: i64) {
    if runs.len > 0 {
        let last = runs[runs.len-1];
        if last.sheet == sheet && last.after == first && last.pitch == pitch {
            runs[runs.len-1].after = after;
            return;
        }
    }
    runs.push(xlsx::SheetDimension { sheet:sheet,first:first,after:after,pitch:pitch });
}

// Resolve shared XFs once. Unsupported layout metadata must not prevent
// opening a worksheet that was previously readable.
fn read_alignments(styles: const u8[:], out: xlsx::GridAlignment[>..]&) {
    out.clear();
    if find(styles,"alignment") < 0 { return; }
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(styles,"cellXfs",2,spans) || spans.len != 1 { return; }
    let list = styles[spans[0].start..spans[0].end];
    if !xml_dom::find_spans_at_depth(list,"xf",2,spans) || spans.len > 65535 { return; }
    var children: xml_dom::Span[>..] = [];
    for span in spans {
        let xf = list[span.start..span.end];
        var item = xlsx::GridAlignment { .. };
        if xml_dom::find_spans_at_depth(xf,"alignment",2,children) && children.len == 1 {
            let apply = ooxml::element_attr(xf,"applyAlignment");
            if apply[..] != "0" && apply[..] != "false" {
                let alignment = xf[children[0].start..children[0].end];
                let h = ooxml::element_attr(alignment,"horizontal");
                let v = ooxml::element_attr(alignment,"vertical");
                let wt = ooxml::element_attr(alignment,"wrapText");
                let stf = ooxml::element_attr(alignment,"shrinkToFit");
                let ind_v, ind_ok = parse_int(trim(ooxml::element_attr(alignment,"indent")[..]));
                let rot_v, rot_ok = parse_int(trim(ooxml::element_attr(alignment,"textRotation")[..]));
                item.horizontal = if h[..] == "left" { 1 } else if h[..] == "center" { 2 } else if h[..] == "right" { 3 } else { 0 };
                item.vertical = if v[..] == "top" { 1 } else if v[..] == "center" { 2 } else if v[..] == "bottom" { 3 } else { 0 };
                item.wrap_text = wt[..] == "1" || wt[..] == "true";
                item.shrink_to_fit = stf[..] == "1" || stf[..] == "true";
                if ind_ok && ind_v > 0 { item.indent = clamp(ind_v, 0, 12); }
                if rot_ok && rot_v > 0 && rot_v <= 255 { item.text_rotation = rot_v; }
            }
        }
        out.push(item);
    }
}

// Keep workbook view geometry separate from transient desktop scrolling.
fn read_grid_pane(src: const u8[:]) -> xlsx::GridPane {
    var result = xlsx::GridPane { .. };
    if find(src,"pane") < 0 { return result; }
    var view = ooxml::SheetView { .. };
    var pane = ooxml::FrozenPane { .. };
    if ooxml::sheet_view(src,view).len != 0 || view.pane.end == 0 ||
       !ooxml::frozen_values(src,view,pane) { return result; }
    let row,col,valid = formula::parse_a1(pane.top[..]);
    if valid && row >= pane.rows && col >= pane.cols {
        result = xlsx::GridPane { rows:pane.rows, cols:pane.cols, first_row:row, first_col:col };
    }
    return result;
}

fn read_dimensions(src: const u8[:], model: xlsx::SpreadsheetModel&, sheet: i64,
    styles: const xlsx::GridAlignment[:]) -> bool {
    model.grid_panes.push(read_grid_pane(src));
    let start = model.aligned_cells.len;
    if styles.len > 0 { model.default_alignment = styles[0]; }
    if styles.len == 0 && find(src,"hidden") < 0 && find(src,"width") < 0 && find(src,"ht=") < 0 &&
       find(src,"ht ") < 0 && find(src,"ht\t") < 0 && find(src,"ht\n") < 0 && find(src,"ht\r") < 0 { return true; }
    var parser = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    var rows = false;
    var cols = false;
    var row = 0;
    var digit = 0.0;
    let col_start = model.column_dimensions.len;
    let row_start = model.row_dimensions.len;
    while true {
        let depth = nest.names.len;
        let tok = xml::next_token(parser);
        if !xml_dom::step_nest(nest,src,tok) { return false; }
        if tok.kind == xml::TOK_EOF { break; }
        if tok.kind != xml::TOK_START_ELEM && tok.kind != xml::TOK_SELF_CLOSE { continue; }
        if styles.len > 1 && rows && depth == 3 && xml_dom::local_name(src[tok.name_start..tok.name_start+tok.name_len]) == "c" {
            let attrs = src[tok.data_start..tok.data_start+tok.data_len];
            let index = ooxml::table_unsigned(attrs,"s",0);
            if index <= 0 || index >= styles.len { continue; }
            let style = styles[index];
            if style.horizontal == styles[0].horizontal && style.vertical == styles[0].vertical { continue; }
            let r,c,ok = formula::parse_a1(xml_dom::get_attr(attrs,"r")[..]);
            if ok && ooxml_edit::sheet_element(src,tok,nest.names[..3],"") {
                model.aligned_cells.push(xlsx::AlignedCell { key: formula::cell_hash_key(sheet,r,c), alignment: style });
            }
            continue;
        }
        if depth != 1 && depth != 2 { continue; }
        let name = xml_dom::local_name(src[tok.name_start..tok.name_start+tok.name_len]);
        if depth == 1 {
            rows = name == "sheetData" && ooxml_edit::sheet_element(src,tok,nest.names[..1],"");
            cols = name == "cols" && ooxml_edit::sheet_element(src,tok,nest.names[..1],"");
            continue;
        }
        if !(rows && name == "row" || cols && name == "col") ||
           !ooxml_edit::sheet_element(src,tok,nest.names[..2],"") { continue; }
        let attrs = src[tok.data_start..tok.data_start+tok.data_len];
        if rows {
            row = ooxml::table_unsigned(attrs,"r",row+1);
            if row < 1 || row > formula::MAX_ROWS { continue; }
        }
        let hidden = xml_dom::get_attr(attrs,"hidden");
        let skip = hidden[..] == "1" || hidden[..] == "true";
        let raw = xml_dom::get_attr(attrs,if rows { "ht" } else { "width" });
        let size,ok = formula::parse_f64_strict(raw[..]);
        // Saturate oversized metadata beyond a full viewport even at 25%.
        let custom = ok && size > 0.0;
        let logical = min(size,16384.0);
        if !skip && !custom { continue; }
        if rows {
            // The desktop importer uses the 96-PPI SheetJS hpx projection.
            let pitch = if skip { 0 } else { (floor(logical+0.5) as i64)+1 };
            dimension_run(model.row_dimensions,sheet,row-1,row,pitch);
        } else {
            let lo = ooxml::table_unsigned(attrs,"min",0);
            let hi = ooxml::table_unsigned(attrs,"max",0);
            if lo < 1 || hi < lo || hi > formula::MAX_COLS { continue; }
            if custom && digit == 0.0 { digit = digit_width(logical); }
            let pitch = if skip { 0 } else { (width_px(logical,digit) as i64)+1 };
            dimension_run(model.column_dimensions,sheet,lo-1,hi,pitch);
        }
    }
    sort(model.aligned_cells[start..]) { a,b => a.key < b.key }
    sort(model.column_dimensions[col_start..]) { a,b => a.first < b.first }
    sort(model.row_dimensions[row_start..]) { a,b => a.first < b.first }
    return true;
}

fn hex_nibble(ch: u8) -> i64 {
    if ch >= '0' && ch <= '9' { return (ch - '0') as i64; }
    if ch >= 'a' && ch <= 'f' { return 10 + (ch - 'a') as i64; }
    if ch >= 'A' && ch <= 'F' { return 10 + (ch - 'A') as i64; }
    return -1;
}

fn parse_argb_rgb(s: const u8[:]) -> u32, bool {
    let n = s.len;
    if n != 6 && n != 8 { return 0, false; }
    let off = if n == 8 { 2 } else { 0 };
    var v: i64 = 0;
    for i in 6 {
        let d = hex_nibble(s[off + i]);
        if d < 0 { return 0, false; }
        v = (v << 4) | d;
    }
    return v as u32, true;
}

fn flag_enabled(elem: const u8[:]) -> bool {
    let val = ooxml::element_attr(elem, "val");
    return val[..] != "0" && val[..] != "false";
}

struct FontSpec {
    bold: bool = false,
    italic: bool = false,
    underline: bool = false,
    strike: bool = false,
    size_pt: i64 = 0,
    color_set: bool = false,
    color_rgb: u32 = 0,
}

struct FillSpec {
    solid: bool = false,
    rgb: u32 = 0xFFFFFF,
}

struct BorderSpec {
    mask: i64 = 0,
    rgb: u32 = 0xC8CDD0,
    style: i64 = 0,
}

struct CustomNumFmt {
    id: i64 = 0,
    mapped: i64 = 0,
    neg_red: bool = false,
}

fn classify_num_fmt_code(code: const u8[:]) -> i64 {
    if find(code, "E+") >= 0 || find(code, "e+") >= 0 { return 11; }
    if find(code, "¥") >= 0 || find(code, "￥") >= 0 { return 165; }
    if find(code, "€") >= 0 { return 166; }
    if find(code, "$") >= 0 {
        if find(code, ".00") >= 0 { return 7; }
        return 5;
    }
    if find(code, "%") >= 0 {
        if find(code, ".00") >= 0 { return 10; }
        return 9;
    }
    if find(code, "0.00") >= 0 {
        if find(code, ",") >= 0 { return 4; }
        return 2;
    }
    if find(code, "#,##0") >= 0 { return 3; }
    if find(code, "yyyy") >= 0 || find(code, "YYYY") >= 0 || find(code, "年") >= 0 { return 14; }
    return 0;
}

fn style_differs(a: xlsx::GridCellStyle, b: xlsx::GridCellStyle) -> bool {
    return a.fill_set != b.fill_set || a.fill_rgb != b.fill_rgb ||
           a.text_set != b.text_set || a.text_rgb != b.text_rgb ||
           a.bold != b.bold || a.italic != b.italic || a.underline != b.underline || a.strike != b.strike ||
           a.font_size_pt != b.font_size_pt || a.num_fmt_id != b.num_fmt_id || a.neg_red != b.neg_red ||
           a.border_mask != b.border_mask || a.border_rgb != b.border_rgb ||
           a.border_style != b.border_style;
}

fn elem_unsigned(elem: const u8[:], key: const u8[:], fallback: i64) -> i64 {
    let raw = ooxml::element_attr(elem, key);
    if raw.len == 0 { return fallback; }
    let n, ok = parse_int(trim(raw[..]));
    return if ok && n >= 0 { n } else { fallback };
}

fn default_xlsx_theme_palette() -> u32[10] {
    return [0xFFFFFF, 0x000000, 0xE7E6E6, 0x44546A, 0x4472C4, 0xED7D31, 0xA5A5A5, 0xFFC000, 0x5B9BD5, 0x70AD47];
}

fn read_xlsx_theme_palette(theme_xml: const u8[:], pal: u32[10]&) {
    if theme_xml.len == 0 || find(theme_xml, "clrScheme") < 0 { return; }
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(theme_xml, "clrScheme", 3, spans) || spans.len == 0 { return; }
    let cs = theme_xml[spans[0].start..spans[0].end];
    let tags: const u8[:][10] = ["lt1", "dk1", "lt2", "dk2", "accent1", "accent2", "accent3", "accent4", "accent5", "accent6"];
    var kids: xml_dom::Span[>..] = [];
    var sub: xml_dom::Span[>..] = [];
    for ti in 10 {
        if !xml_dom::find_spans_at_depth(cs, tags[ti], 2, kids) || kids.len == 0 { continue; }
        let slot = cs[kids[0].start..kids[0].end];
        if xml_dom::find_spans_at_depth(slot, "srgbClr", 2, sub) && sub.len > 0 {
            let v = ooxml::element_attr(slot[sub[0].start..sub[0].end], "val");
            let rgb, ok = parse_argb_rgb(v[..]);
            if ok { pal[ti] = rgb; }
        } else if xml_dom::find_spans_at_depth(slot, "sysClr", 2, sub) && sub.len > 0 {
            let v = ooxml::element_attr(slot[sub[0].start..sub[0].end], "lastClr");
            let rgb, ok = parse_argb_rgb(v[..]);
            if ok { pal[ti] = rgb; }
        }
    }
}

fn resolve_xlsx_color(color_el: const u8[:], theme_pal: const u32[10] = [0xFFFFFF, 0x000000, 0xE7E6E6, 0x44546A, 0x4472C4, 0xED7D31, 0xA5A5A5, 0xFFC000, 0x5B9BD5, 0x70AD47]) -> u32, bool {
    let cv = ooxml::element_attr(color_el, "rgb");
    let rgb, ok = parse_argb_rgb(cv[..]);
    if ok { return rgb, true; }
    let th_s = ooxml::element_attr(color_el, "theme");
    let th, th_ok = parse_int(trim(th_s[..]));
    if th_ok && th >= 0 && th <= 9 {
        let base = theme_pal[th];
        var cr = ((base >> 16) & 0xFF) as f64;
        var cg = ((base >> 8) & 0xFF) as f64;
        var cb = (base & 0xFF) as f64;
        let tint_s = ooxml::element_attr(color_el, "tint");
        if tint_s.len > 0 {
            let tv, tok = formula::parse_f64_strict(trim(tint_s[..]));
            if tok {
                let t = clamp(tv, -1.0, 1.0);
                if t > 0.0 {
                    cr = cr + (255.0 - cr) * t;
                    cg = cg + (255.0 - cg) * t;
                    cb = cb + (255.0 - cb) * t;
                } else if t < 0.0 {
                    cr = cr * (1.0 + t);
                    cg = cg * (1.0 + t);
                    cb = cb * (1.0 + t);
                }
            }
        }
        let ir = clamp(trunc(cr + 0.5) as i64, 0, 255);
        let ig = clamp(trunc(cg + 0.5) as i64, 0, 255);
        let ib = clamp(trunc(cb + 0.5) as i64, 0, 255);
        return ((ir << 16) | (ig << 8) | ib) as u32, true;
    }
    let idx_s = ooxml::element_attr(color_el, "indexed");
    let idx, idx_ok = parse_int(trim(idx_s[..]));
    if idx_ok && idx >= 0 && idx < 64 {
        let idx_pal: u32[64] = [
            0x000000, 0xFFFFFF, 0xFF0000, 0x00FF00, 0x0000FF, 0xFFFF00, 0xFF00FF, 0x00FFFF,
            0x000000, 0xFFFFFF, 0xFF0000, 0x00FF00, 0x0000FF, 0xFFFF00, 0xFF00FF, 0x00FFFF,
            0x800000, 0x008000, 0x000080, 0x808000, 0x800080, 0x008080, 0xC0C0C0, 0x808080,
            0x9999FF, 0x993366, 0xFFFFCC, 0xCCFFFF, 0x660066, 0xFF8080, 0x0066CC, 0xCCCCFF,
            0x000080, 0xFF00FF, 0xFFFF00, 0x00FFFF, 0x800080, 0x800000, 0x008080, 0x0000FF,
            0x00CCFF, 0xCCFFFF, 0xCCFFCC, 0xFFFF99, 0x99CCFF, 0xFF99CC, 0xCC99FF, 0xFFCC99,
            0x3366FF, 0x33CCCC, 0x99CC00, 0xFFCC00, 0xFF9900, 0xFF6600, 0x666699, 0x969696,
            0x003366, 0x339966, 0x003300, 0x333300, 0x993300, 0x993366, 0x333399, 0x333333
        ];
        return idx_pal[idx], true;
    }
    return 0, false;
}

fn read_cell_styles(styles: const u8[:], out: xlsx::GridCellStyle[>..]&,
                    theme_pal: const u32[10] = [0xFFFFFF, 0x000000, 0xE7E6E6, 0x44546A, 0x4472C4, 0xED7D31, 0xA5A5A5, 0xFFC000, 0x5B9BD5, 0x70AD47]) {
    out.clear();
    if styles.len == 0 { return; }
    var spans: xml_dom::Span[>..] = [];
    var items: xml_dom::Span[>..] = [];
    var kids: xml_dom::Span[>..] = [];

    // 1. Custom number formats
    var custom_fmts: CustomNumFmt[>..] = [];
    if xml_dom::find_spans_at_depth(styles, "numFmts", 2, spans) && spans.len == 1 {
        let sec = styles[spans[0].start..spans[0].end];
        if xml_dom::find_spans_at_depth(sec, "numFmt", 2, items) {
            for sp in items {
                let elem = sec[sp.start..sp.end];
                let id = elem_unsigned(elem, "numFmtId", 0);
                let code = ooxml::element_attr(elem, "formatCode");
                let mapped = classify_num_fmt_code(code[..]);
                let nred = find(code[..], "[Red]") >= 0 || find(code[..], "[red]") >= 0;
                if id > 0 && (mapped > 0 || nred) {
                    custom_fmts.push(CustomNumFmt { id: id, mapped: mapped, neg_red: nred });
                }
            }
        }
    }

    // 2. Fonts
    var fonts: FontSpec[>..] = [];
    if xml_dom::find_spans_at_depth(styles, "fonts", 2, spans) && spans.len == 1 {
        let sec = styles[spans[0].start..spans[0].end];
        if xml_dom::find_spans_at_depth(sec, "font", 2, items) {
            for sp in items {
                let elem = sec[sp.start..sp.end];
                var fs = FontSpec { .. };
                if xml_dom::find_spans_at_depth(elem, "b", 2, kids) && kids.len > 0 {
                    fs.bold = flag_enabled(elem[kids[0].start..kids[0].end]);
                }
                if xml_dom::find_spans_at_depth(elem, "i", 2, kids) && kids.len > 0 {
                    fs.italic = flag_enabled(elem[kids[0].start..kids[0].end]);
                }
                if xml_dom::find_spans_at_depth(elem, "u", 2, kids) && kids.len > 0 {
                    let uv = ooxml::element_attr(elem[kids[0].start..kids[0].end], "val");
                    fs.underline = uv[..] != "none";
                }
                if xml_dom::find_spans_at_depth(elem, "strike", 2, kids) && kids.len > 0 {
                    fs.strike = flag_enabled(elem[kids[0].start..kids[0].end]);
                }
                if xml_dom::find_spans_at_depth(elem, "sz", 2, kids) && kids.len > 0 {
                    let sv = ooxml::element_attr(elem[kids[0].start..kids[0].end], "val");
                    let sz, ok = formula::parse_f64_strict(sv[..]);
                    if ok && sz >= 6.0 && sz <= 72.0 { fs.size_pt = floor(sz + 0.5) as i64; }
                }
                if xml_dom::find_spans_at_depth(elem, "color", 2, kids) && kids.len > 0 {
                    let rgb, ok = resolve_xlsx_color(elem[kids[0].start..kids[0].end], theme_pal);
                    if ok { fs.color_set = true; fs.color_rgb = rgb; }
                }
                fonts.push(fs);
            }
        }
    }

    // 3. Fills
    var fills: FillSpec[>..] = [];
    if xml_dom::find_spans_at_depth(styles, "fills", 2, spans) && spans.len == 1 {
        let sec = styles[spans[0].start..spans[0].end];
        if xml_dom::find_spans_at_depth(sec, "fill", 2, items) {
            for sp in items {
                let elem = sec[sp.start..sp.end];
                var fl = FillSpec { .. };
                if xml_dom::find_spans_at_depth(elem, "patternFill", 2, kids) && kids.len > 0 {
                    let pf = elem[kids[0].start..kids[0].end];
                    let pt = ooxml::element_attr(pf, "patternType");
                    if pt[..] == "solid" {
                        var fg: xml_dom::Span[>..] = [];
                        if xml_dom::find_spans_at_depth(pf, "fgColor", 2, fg) && fg.len > 0 {
                            let rgb, ok = resolve_xlsx_color(pf[fg[0].start..fg[0].end], theme_pal);
                            if ok { fl.solid = true; fl.rgb = rgb; }
                        }
                    } else if pt.len > 0 && pt[..] != "none" {
                        var c_sp: xml_dom::Span[>..] = [];
                        if xml_dom::find_spans_at_depth(pf, "bgColor", 2, c_sp) && c_sp.len > 0 {
                            let rgb, ok = resolve_xlsx_color(pf[c_sp[0].start..c_sp[0].end], theme_pal);
                            if ok { fl.solid = true; fl.rgb = rgb; }
                        }
                        if !fl.solid && xml_dom::find_spans_at_depth(pf, "fgColor", 2, c_sp) && c_sp.len > 0 {
                            let rgb, ok = resolve_xlsx_color(pf[c_sp[0].start..c_sp[0].end], theme_pal);
                            if ok { fl.solid = true; fl.rgb = rgb; }
                        }
                        if !fl.solid {
                            if pt[..] == "gray0625" { fl.solid = true; fl.rgb = 0xF8FAFC; }
                            else if pt[..] == "gray125" || pt[..] == "lightGray" { fl.solid = true; fl.rgb = 0xF1F5F9; }
                            else if pt[..] == "mediumGray" { fl.solid = true; fl.rgb = 0xE2E8F0; }
                            else if pt[..] == "darkGray" { fl.solid = true; fl.rgb = 0xCBD5E1; }
                        }
                    }
                } else if xml_dom::find_spans_at_depth(elem, "gradientFill", 2, kids) && kids.len > 0 {
                    let gf = elem[kids[0].start..kids[0].end];
                    var stops: xml_dom::Span[>..] = [];
                    if xml_dom::find_spans_at_depth(gf, "stop", 2, stops) {
                        var c_sp: xml_dom::Span[>..] = [];
                        for st_sp in stops {
                            let stop_el = gf[st_sp.start..st_sp.end];
                            if xml_dom::find_spans_at_depth(stop_el, "color", 2, c_sp) && c_sp.len > 0 {
                                let rgb, ok = resolve_xlsx_color(stop_el[c_sp[0].start..c_sp[0].end], theme_pal);
                                if ok { fl.solid = true; fl.rgb = rgb; break; }
                            }
                        }
                    }
                }
                fills.push(fl);
            }
        }
    }

    // 4. Borders
    var borders: BorderSpec[>..] = [];
    if xml_dom::find_spans_at_depth(styles, "borders", 2, spans) && spans.len == 1 {
        let sec = styles[spans[0].start..spans[0].end];
        if xml_dom::find_spans_at_depth(sec, "border", 2, items) {
            for sp in items {
                let elem = sec[sp.start..sp.end];
                var bd = BorderSpec { .. };
                let sides = ["top", "right", "bottom", "left"];
                for si in 4 {
                    if xml_dom::find_spans_at_depth(elem, sides[si], 2, kids) && kids.len > 0 {
                        let side = elem[kids[0].start..kids[0].end];
                        let st = ooxml::element_attr(side, "style");
                        if st.len > 0 && st[..] != "none" {
                            bd.mask = bd.mask | (1 << si);
                            if st[..] == "double" { bd.style = 2; }
                            else if (st[..] == "thick" || st[..] == "medium") && bd.style == 0 { bd.style = 1; }
                            else if (st[..] == "dashed" || st[..] == "dotted" || st[..] == "dashDot" || st[..] == "mediumDashed") && bd.style == 0 { bd.style = 3; }
                            var clr: xml_dom::Span[>..] = [];
                            if xml_dom::find_spans_at_depth(side, "color", 2, clr) && clr.len > 0 {
                                let rgb, ok = resolve_xlsx_color(side[clr[0].start..clr[0].end], theme_pal);
                                if ok { bd.rgb = rgb; }
                            }
                        }
                    }
                }
                let dup = ooxml::element_attr(elem, "diagonalUp");
                let ddn = ooxml::element_attr(elem, "diagonalDown");
                if (dup[..] == "1" || dup[..] == "true" || ddn[..] == "1" || ddn[..] == "true") &&
                    xml_dom::find_spans_at_depth(elem, "diagonal", 2, kids) && kids.len > 0 {
                    let diag = elem[kids[0].start..kids[0].end];
                    let dst = ooxml::element_attr(diag, "style");
                    if dst.len > 0 && dst[..] != "none" {
                        if dup[..] == "1" || dup[..] == "true" { bd.mask = bd.mask | 16; }
                        if ddn[..] == "1" || ddn[..] == "true" { bd.mask = bd.mask | 32; }
                    }
                }
                borders.push(bd);
            }
        }
    }

    // 5. cellXfs
    if !xml_dom::find_spans_at_depth(styles, "cellXfs", 2, spans) || spans.len != 1 { return; }
    let list = styles[spans[0].start..spans[0].end];
    if !xml_dom::find_spans_at_depth(list, "xf", 2, items) || items.len > 65535 { return; }
    for sp in items {
        let xf = list[sp.start..sp.end];
        var st = xlsx::GridCellStyle { .. };
        let nf = elem_unsigned(xf, "numFmtId", 0);
        let apply_nf = ooxml::element_attr(xf, "applyNumberFormat");
        if nf > 0 && apply_nf[..] != "0" && apply_nf[..] != "false" {
            var resolved = nf;
            for cf in custom_fmts {
                if cf.id == nf {
                    if cf.mapped > 0 { resolved = cf.mapped; }
                    if cf.neg_red { st.neg_red = true; }
                    break;
                }
            }
            st.num_fmt_id = resolved;
        }
        let fi = elem_unsigned(xf, "fontId", 0);
        let apply_f = ooxml::element_attr(xf, "applyFont");
        if fi >= 0 && fi < fonts.len && apply_f[..] != "0" && apply_f[..] != "false" {
            let f = fonts[fi];
            st.bold = f.bold;
            st.italic = f.italic;
            st.underline = f.underline;
            st.strike = f.strike;
            st.font_size_pt = f.size_pt;
            st.text_set = f.color_set;
            st.text_rgb = f.color_rgb;
        }
        let fli = elem_unsigned(xf, "fillId", 0);
        let apply_fl = ooxml::element_attr(xf, "applyFill");
        if fli >= 0 && fli < fills.len && apply_fl[..] != "0" && apply_fl[..] != "false" {
            let fl = fills[fli];
            if fl.solid {
                st.fill_set = true;
                st.fill_rgb = fl.rgb;
            }
        }
        let bi = elem_unsigned(xf, "borderId", 0);
        let apply_b = ooxml::element_attr(xf, "applyBorder");
        if bi >= 0 && bi < borders.len && apply_b[..] != "0" && apply_b[..] != "false" {
            st.border_mask = borders[bi].mask;
            st.border_rgb = borders[bi].rgb;
            st.border_style = borders[bi].style;
        }
        out.push(st);
    }
}

fn read_sheet_visuals(src: const u8[:], model: xlsx::SpreadsheetModel&, sheet: i64,
    styles: const xlsx::GridCellStyle[:],
    theme_pal: const u32[10] = [0xFFFFFF, 0x000000, 0xE7E6E6, 0x44546A, 0x4472C4, 0xED7D31, 0xA5A5A5, 0xFFC000, 0x5B9BD5, 0x70AD47]) -> bool {
    if styles.len > 0 { model.default_style = styles[0]; }
    // Parse <sheetPr><tabColor rgb|theme|indexed="..."/></sheetPr> for WPS/Excel colored sheet tabs
    if find(src, "tabColor") >= 0 {
        var spsp: xml_dom::Span[>..] = [];
        if xml_dom::find_spans_at_depth(src, "sheetPr", 2, spsp) && spsp.len > 0 {
            let spr = src[spsp[0].start..spsp[0].end];
            var tcsp: xml_dom::Span[>..] = [];
            if xml_dom::find_spans_at_depth(spr, "tabColor", 2, tcsp) && tcsp.len > 0 {
                let trgb, tok = resolve_xlsx_color(spr[tcsp[0].start..tcsp[0].end], theme_pal);
                if tok {
                    model.tab_colors.push(xlsx::SheetTabColor { sheet: sheet, rgb: trgb });
                }
            }
        }
    }
    // Parse <mergeCells><mergeCell ref="A1:G1"/></mergeCells>
    if find(src, "mergeCell") >= 0 {
        var mspans: xml_dom::Span[>..] = [];
        if xml_dom::find_spans_at_depth(src, "mergeCells", 2, mspans) && mspans.len == 1 {
            let mlist = src[mspans[0].start..mspans[0].end];
            var cells: xml_dom::Span[>..] = [];
            if xml_dom::find_spans_at_depth(mlist, "mergeCell", 2, cells) {
                for sp in cells {
                    let ref_str = ooxml::element_attr(mlist[sp.start..sp.end], "ref");
                    let colon = find(ref_str[..], ":");
                    if colon > 0 && colon + 1 < ref_str.len {
                        let r0, c0, ok0 = formula::parse_a1(ref_str[..colon]);
                        let r1, c1, ok1 = formula::parse_a1(ref_str[colon + 1..]);
                        if ok0 && ok1 {
                            model.merges.push(xlsx::MergeRange {
                                sheet: sheet,
                                r0: min(r0, r1), c0: min(c0, c1),
                                r1: max(r0, r1), c1: max(c0, c1),
                            });
                        }
                    }
                }
            }
        }
    }
    if styles.len <= 1 { return true; }
    let start = model.styled_cells.len;
    var parser = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    var rows = false;
    while true {
        let depth = nest.names.len;
        let tok = xml::next_token(parser);
        if !xml_dom::step_nest(nest, src, tok) { return false; }
        if tok.kind == xml::TOK_EOF { break; }
        if tok.kind != xml::TOK_START_ELEM && tok.kind != xml::TOK_SELF_CLOSE { continue; }
        if depth == 1 {
            let name = xml_dom::local_name(src[tok.name_start..tok.name_start + tok.name_len]);
            rows = name == "sheetData" && ooxml_edit::sheet_element(src, tok, nest.names[..1], "");
            continue;
        }
        if rows && depth == 3 && xml_dom::local_name(src[tok.name_start..tok.name_start + tok.name_len]) == "c" {
            let attrs = src[tok.data_start..tok.data_start + tok.data_len];
            let index = ooxml::table_unsigned(attrs, "s", 0);
            if index <= 0 || index >= styles.len { continue; }
            let st = styles[index];
            if !style_differs(st, styles[0]) { continue; }
            let r, c, ok = formula::parse_a1(xml_dom::get_attr(attrs, "r")[..]);
            if ok && ooxml_edit::sheet_element(src, tok, nest.names[..3], "") {
                model.styled_cells.push(xlsx::StyledCell { key: formula::cell_hash_key(sheet, r, c), style: st });
            }
        }
    }
    sort(model.styled_cells[start..]) { a, b => a.key < b.key }
    return true;
}

struct DxfStyle {
    fill_set: bool = false,
    fill_rgb: u32 = 0xFEE2E2,
    text_set: bool = false,
    text_rgb: u32 = 0xB91C1C,
}

fn read_dxf_styles(styles: const u8[:], out: DxfStyle[>..]&) {
    out.clear();
    if styles.len == 0 || find(styles, "dxfs") < 0 { return; }
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(styles, "dxfs", 2, spans) || spans.len != 1 { return; }
    let sec = styles[spans[0].start..spans[0].end];
    var items: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(sec, "dxf", 2, items) { return; }
    var kids: xml_dom::Span[>..] = [];
    var sub: xml_dom::Span[>..] = [];
    var sub2: xml_dom::Span[>..] = [];
    for sp in items {
        let dxf = sec[sp.start..sp.end];
        var d = DxfStyle { .. };
        if xml_dom::find_spans_at_depth(dxf, "fill", 2, kids) && kids.len > 0 {
            let fl = dxf[kids[0].start..kids[0].end];
            if xml_dom::find_spans_at_depth(fl, "patternFill", 2, sub) && sub.len > 0 {
                let pf = fl[sub[0].start..sub[0].end];
                if xml_dom::find_spans_at_depth(pf, "bgColor", 2, sub2) && sub2.len > 0 {
                    let rgb, ok = parse_argb_rgb(ooxml::element_attr(pf[sub2[0].start..sub2[0].end], "rgb")[..]);
                    if ok { d.fill_set = true; d.fill_rgb = rgb; }
                }
                if !d.fill_set && xml_dom::find_spans_at_depth(pf, "fgColor", 2, sub2) && sub2.len > 0 {
                    let rgb, ok = parse_argb_rgb(ooxml::element_attr(pf[sub2[0].start..sub2[0].end], "rgb")[..]);
                    if ok { d.fill_set = true; d.fill_rgb = rgb; }
                }
            }
        }
        if xml_dom::find_spans_at_depth(dxf, "font", 2, kids) && kids.len > 0 {
            let fn_el = dxf[kids[0].start..kids[0].end];
            if xml_dom::find_spans_at_depth(fn_el, "color", 2, sub) && sub.len > 0 {
                let rgb, ok = parse_argb_rgb(ooxml::element_attr(fn_el[sub[0].start..sub[0].end], "rgb")[..]);
                if ok { d.text_set = true; d.text_rgb = rgb; }
            }
        }
        out.push(d);
    }
}

fn resolve_opc_rel(book: const opc::Book&, owner_part: const u8[:], rid: const u8[:]) -> u8[>..] {
    if rid.len == 0 { return []; }
    let slash = rfind(owner_part, "/");
    if slash < 0 { return []; }
    let rel_key = str(owner_part[..slash + 1], "_rels/", owner_part[slash + 1..], ".rels");
    let rels = opc::read(book, rel_key[..]);
    if rels.len == 0 { return []; }
    var p = xml::parser_new(rels);
    loop {
        let tok = xml::next_token(p);
        if tok.kind == xml::TOK_ERR || tok.kind == xml::TOK_EOF { return []; }
        if tok.kind != xml::TOK_START_ELEM && tok.kind != xml::TOK_SELF_CLOSE { continue; }
        if xml_dom::local_name(rels[tok.name_start..tok.name_start + tok.name_len]) != "Relationship" { continue; }
        let attrs = rels[tok.data_start..tok.data_start + tok.data_len];
        if xml_dom::get_attr(attrs, "Id")[..] != rid { continue; }
        if xml_dom::get_attr(attrs, "TargetMode")[..] == "External" { return []; }
        let target = xml_dom::get_attr(attrs, "Target");
        if target.len == 0 || contains(target[..], ':') || contains(target[..], '\\') { return []; }
        if target[0] == '/' { return str(target[1..]); }
        var end = slash + 1;
        var at = 0;
        while starts_with(target[at..], "../") {
            if end == 0 { return []; }
            end = rfind(owner_part[..end - 1], "/") + 1;
            at += 3;
        }
        if starts_with(target[at..], "./") { at += 2; }
        return str(owner_part[..end], target[at..]);
    }
}

fn elem_inner_text(src: const u8[:], out: u8[>..]&) {
    out.clear();
    var p = xml::parser_new(src);
    loop {
        let t = xml::next_token(p);
        if t.kind == xml::TOK_ERR || t.kind == xml::TOK_EOF { break; }
        if t.kind == xml::TOK_TEXT {
            let _ = xml::unescape(src[t.data_start..t.data_start + t.data_len], out);
        }
    }
}

fn attr_local(elem: const u8[:], local: const u8[:]) -> u8[>..] {
    var p = xml::parser_new(elem);
    let t = xml::next_token(p);
    if t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE { return []; }
    let attrs = elem[t.data_start..t.data_start + t.data_len];
    var pos = 0;
    var k: u8[>..] = [];
    var v: u8[>..] = [];
    while xml::next_attr(attrs, pos, k, v) {
        if xml_dom::local_name(k[..]) == local { return v; }
    }
    return [];
}

fn parse_a1_range(ref_str: const u8[:]) -> i64, i64, i64, i64, bool {
    let colon = find(ref_str, ":");
    if colon > 0 && colon + 1 < ref_str.len {
        let r0, c0, ok0 = formula::parse_a1(ref_str[..colon]);
        let r1, c1, ok1 = formula::parse_a1(ref_str[colon + 1..]);
        if ok0 && ok1 { return min(r0, r1), min(c0, c1), max(r0, r1), max(c0, c1), true; }
        return 0, 0, 0, 0, false;
    }
    let r, c, ok = formula::parse_a1(ref_str);
    return r, c, r, c, ok;
}

fn parse_chart_xml(chart_xml: const u8[:], model: xlsx::SpreadsheetModel&, ch: xlsx::SheetChart&) -> bool {
    if chart_xml.len == 0 { return false; }
    let has_bar = find(chart_xml, "barChart") >= 0;
    let has_line = find(chart_xml, "lineChart") >= 0;
    if has_bar && has_line { ch.kind = 7; }
    else if find(chart_xml, "doughnutChart") >= 0 { ch.kind = 6; }
    else if find(chart_xml, "radarChart") >= 0 { ch.kind = 8; }
    else if find(chart_xml, "scatterChart") >= 0 { ch.kind = 5; }
    else if find(chart_xml, "areaChart") >= 0 { ch.kind = 4; }
    else if find(chart_xml, "pieChart") >= 0 { ch.kind = 2; }
    else if has_line { ch.kind = 1; }
    else if has_bar && (find(chart_xml, "val=\"stacked\"") >= 0 || find(chart_xml, "val=\"percentStacked\"") >= 0) { ch.kind = 3; }
    else { ch.kind = 0; }
    var txt: u8[>..] = [];
    // Extract chart title from <c:title>
    var t_spans: xml_dom::Span[>..] = [];
    if xml_dom::find_spans_at_depth(chart_xml, "title", 3, t_spans) && t_spans.len > 0 {
        let _ = xml_dom::extract_t_text(chart_xml[t_spans[0].start..t_spans[0].end], txt);
        if txt.len > 0 { ch.title.append(txt[..min(txt.len, 64)]); }
    }
    // Extract series names (<c:ser><c:tx>), series colors (<c:ser><c:spPr>), category labels, and up to 8 numeric series
    var p = xml::parser_new(chart_xml);
    var in_ser = false;
    var in_tx = false;
    var in_sp_pr = false;
    var in_str_cache = false;
    var in_num_cache = false;
    var in_v = false;
    var ser_idx = 0;
    var cur_ser_start = 0;
    var cur_ser_len = 0;
    var cur_v: u8[>..] = [];
    ch.cat_start = model.chart_cats.len;
    ch.val_start = model.chart_vals.len;
    ch.ser_name_start = model.chart_ser_names.len;
    loop {
        let tok = xml::next_token(p);
        if tok.kind == xml::TOK_ERR || tok.kind == xml::TOK_EOF { break; }
        let tag = xml_dom::local_name(chart_xml[tok.name_start..tok.name_start + tok.name_len]);
        if tok.kind == xml::TOK_START_ELEM || tok.kind == xml::TOK_SELF_CLOSE {
            if tok.kind == xml::TOK_START_ELEM && tag == "ser" { in_ser = true; }
            else if tok.kind == xml::TOK_START_ELEM && tag == "tx" && in_ser { in_tx = true; }
            else if tok.kind == xml::TOK_START_ELEM && tag == "spPr" && in_ser { in_sp_pr = true; }
            else if in_sp_pr && ser_idx < 8 && !ch.series_rgb_set[ser_idx] && (tag == "srgbClr" || tag == "schemeClr") {
                let cattrs = chart_xml[tok.data_start..tok.data_start + tok.data_len];
                let cv = xml_dom::get_attr(cattrs, "val");
                if tag == "srgbClr" && cv.len == 6 {
                    let argb = str("FF", cv[..]);
                    let srgb, sok = parse_argb_rgb(argb[..]);
                    if sok {
                        ch.series_rgb_set[ser_idx] = true;
                        ch.series_rgb[ser_idx] = srgb;
                    }
                } else if tag == "schemeClr" {
                    let pal = default_xlsx_theme_palette();
                    var srgb: u32 = 0;
                    var sok = false;
                    if cv[..] == "accent1" { srgb = pal[4]; sok = true; }
                    else if cv[..] == "accent2" { srgb = pal[5]; sok = true; }
                    else if cv[..] == "accent3" { srgb = pal[6]; sok = true; }
                    else if cv[..] == "accent4" { srgb = pal[7]; sok = true; }
                    else if cv[..] == "accent5" { srgb = pal[8]; sok = true; }
                    else if cv[..] == "accent6" { srgb = pal[9]; sok = true; }
                    if sok {
                        ch.series_rgb_set[ser_idx] = true;
                        ch.series_rgb[ser_idx] = srgb;
                    }
                }
            }
            else if tok.kind == xml::TOK_START_ELEM && tag == "strCache" && !in_tx && ch.cat_count == 0 { in_str_cache = true; }
            else if tok.kind == xml::TOK_START_ELEM && tag == "numCache" && ch.series_count < 8 {
                in_num_cache = true;
                cur_ser_start = model.chart_vals.len;
                cur_ser_len = 0;
            }
            else if tok.kind == xml::TOK_START_ELEM && tag == "v" && (in_tx || in_str_cache || in_num_cache) { in_v = true; cur_v.clear(); }
        } else if tok.kind == xml::TOK_END_ELEM {
            if tag == "v" && in_v {
                in_v = false;
                if in_tx && ch.ser_name_count < 8 && cur_v.len > 0 {
                    var slbl = xlsx::ChartCatLabel { .. };
                    slbl.text.append(cur_v[..min(cur_v.len, 32)]);
                    model.chart_ser_names.push(slbl);
                    ch.ser_name_count++;
                } else if in_str_cache {
                    var lbl = xlsx::ChartCatLabel { .. };
                    lbl.text.append(cur_v[..min(cur_v.len, 32)]);
                    model.chart_cats.push(lbl);
                    ch.cat_count++;
                } else if in_num_cache {
                    let nv, ok = formula::parse_f64_strict(trim(cur_v[..]));
                    if ok {
                        model.chart_vals.push(nv);
                        cur_ser_len++;
                    }
                }
            } else if tag == "ser" { in_ser = false; in_tx = false; in_sp_pr = false; ser_idx++; }
            else if tag == "tx" { in_tx = false; }
            else if tag == "spPr" { in_sp_pr = false; }
            else if tag == "strCache" { in_str_cache = false; }
            else if tag == "numCache" && in_num_cache {
                in_num_cache = false;
                if cur_ser_len > 0 && ch.series_count < 8 {
                    if ch.series_count == 0 {
                        ch.val_start = cur_ser_start;
                        ch.val_count = cur_ser_len;
                    }
                    ch.series_starts[ch.series_count] = cur_ser_start;
                    ch.series_lens[ch.series_count] = cur_ser_len;
                    ch.series_count++;
                }
            }
        } else if tok.kind == xml::TOK_TEXT && in_v {
            let _ = xml::unescape(chart_xml[tok.data_start..tok.data_start + tok.data_len], cur_v);
        }
    }
    if find(chart_xml, "showVal") >= 0 && find(chart_xml, "showVal val=\"0\"") < 0 {
        ch.show_values = true;
    }
    if find(chart_xml, "<c:legend") >= 0 || find(chart_xml, "<legend") >= 0 {
        ch.show_legend = true;
    }
    return ch.val_count > 0;
}

fn read_sheet_extras(book: const opc::Book&, sheet_part: const u8[:], src: const u8[:],
    model: xlsx::SpreadsheetModel&, sheet: i64, dxfs: const DxfStyle[:]) {
    var spans: xml_dom::Span[>..] = [];
    var kids: xml_dom::Span[>..] = [];
    var fms: xml_dom::Span[>..] = [];
    // 0. Sheet view gridlines (<sheetView showGridLines="0"/>)
    if find(src, "showGridLines=\"0\"") >= 0 || find(src, "showGridLines=\"false\"") >= 0 {
        model.hide_gridlines.push(sheet);
    }
    // 1. AutoFilter (<autoFilter ref="A3:E7"/>)
    if find(src, "autoFilter") >= 0 && xml_dom::find_spans_at_depth(src, "autoFilter", 2, spans) {
        for sp in spans {
            let ref_s = ooxml::element_attr(src[sp.start..sp.end], "ref");
            let r0, c0, r1, c1, ok = parse_a1_range(ref_s[..]);
            if ok {
                model.auto_filters.push(xlsx::AutoFilterRange { sheet: sheet, r0: r0, c0: c0, r1: r1, c1: c1 });
            }
        }
    }
    // 2. Conditional Formatting (<conditionalFormatting sqref="E4:E6"><cfRule ...><formula>0.5</formula>)
    if find(src, "conditionalFormatting") >= 0 && xml_dom::find_spans_at_depth(src, "conditionalFormatting", 2, spans) {
        var ftxt: u8[>..] = [];
        for sp in spans {
            let cf_el = src[sp.start..sp.end];
            let sqref = ooxml::element_attr(cf_el, "sqref");
            let r0, c0, r1, c1, ok = parse_a1_range(trim(sqref[..]));
            if !ok { continue; }
            if !xml_dom::find_spans_at_depth(cf_el, "cfRule", 2, kids) { continue; }
            for ksp in kids {
                let rule = cf_el[ksp.start..ksp.end];
                let rtype = ooxml::element_attr(rule, "type");
                if rtype[..] == "dataBar" || rtype[..] == "colorScale" || rtype[..] == "iconSet" {
                    var cfr = xlsx::CondFormatRule {
                        sheet: sheet, r0: r0, c0: c0, r1: r1, c1: c1,
                        kind: if rtype[..] == "dataBar" { xlsx::CF_DATA_BAR }
                              else if rtype[..] == "colorScale" { xlsx::CF_COLOR_SCALE }
                              else { xlsx::CF_ICON_SET },
                        threshold: 100.0,
                        fill_set: true,
                        fill_rgb: if rtype[..] == "dataBar" { 0x638EC6 } else { 0x22C55E }, ..
                    };
                    var cp = xml::parser_new(rule);
                    loop {
                        let ct = xml::next_token(cp);
                        if ct.kind == xml::TOK_ERR || ct.kind == xml::TOK_EOF { break; }
                        if (ct.kind == xml::TOK_START_ELEM || ct.kind == xml::TOK_SELF_CLOSE) {
                            let ctag = xml_dom::local_name(rule[ct.name_start..ct.name_start + ct.name_len]);
                            if ctag == "color" {
                                let cattrs = rule[ct.data_start..ct.data_start + ct.data_len];
                                var cpos = 0; var ck: u8[>..] = []; var cv: u8[>..] = [];
                                while xml::next_attr(cattrs, cpos, ck, cv) {
                                    if xml_dom::local_name(ck[..]) == "rgb" {
                                        let crgb, cok = parse_argb_rgb(cv[..]);
                                        if cok { cfr.fill_rgb = crgb; }
                                        break;
                                    }
                                }
                            } else if ctag == "iconSet" {
                                let cattrs = rule[ct.data_start..ct.data_start + ct.data_len];
                                let is_val = xml_dom::get_attr(cattrs, "iconSet");
                                if find(is_val[..], "Arrow") >= 0 || find(is_val[..], "Triangle") >= 0 {
                                    cfr.icon_style = 1;
                                }
                            }
                        }
                    }
                    model.cond_formats.push(cfr);
                    continue;
                }
                if rtype[..] == "containsText" {
                    let tmatch = ooxml::element_attr(rule, "text");
                    if tmatch.len == 0 { continue; }
                    let dxf_id = elem_unsigned(rule, "dxfId", -1);
                    var cfr = xlsx::CondFormatRule {
                        sheet: sheet, r0: r0, c0: c0, r1: r1, c1: c1,
                        kind: xlsx::CF_CONTAINS_TEXT, ..
                    };
                    cfr.match_text.clear();
                    cfr.match_text.append(tmatch[..min(tmatch.len, 64)]);
                    if dxf_id >= 0 && dxf_id < dxfs.len {
                        cfr.fill_set = dxfs[dxf_id].fill_set;
                        cfr.fill_rgb = dxfs[dxf_id].fill_rgb;
                        cfr.text_set = dxfs[dxf_id].text_set;
                        cfr.text_rgb = dxfs[dxf_id].text_rgb;
                    }
                    model.cond_formats.push(cfr);
                    continue;
                }
                if rtype[..] != "cellIs" { continue; }
                let op_s = ooxml::element_attr(rule, "operator");
                var op_code: const u8[:] = "";
                if op_s[..] == "lessThan" { op_code = "lt"; }
                else if op_s[..] == "lessThanOrEqual" { op_code = "lte"; }
                else if op_s[..] == "greaterThan" { op_code = "gt"; }
                else if op_s[..] == "greaterThanOrEqual" { op_code = "gte"; }
                else if op_s[..] == "equal" { op_code = "eq"; }
                else if op_s[..] == "notEqual" { op_code = "neq"; }
                else if op_s[..] == "between" { op_code = "between"; }
                else if op_s[..] == "notBetween" { op_code = "notBtw"; }
                if op_code.len == 0 { continue; }
                if !xml_dom::find_spans_at_depth(rule, "formula", 2, fms) || fms.len == 0 { continue; }
                elem_inner_text(rule[fms[0].start..fms[0].end], ftxt);
                let thresh, tok = formula::parse_f64_strict(trim(ftxt[..]));
                if !tok { continue; }
                var thresh2 = 0.0;
                if op_code == "between" || op_code == "notBtw" {
                    if fms.len < 2 { continue; }
                    elem_inner_text(rule[fms[1].start..fms[1].end], ftxt);
                    let t2, t2ok = formula::parse_f64_strict(trim(ftxt[..]));
                    if !t2ok { continue; }
                    thresh2 = t2;
                }
                let dxf_id = elem_unsigned(rule, "dxfId", -1);
                var cfr = xlsx::CondFormatRule {
                    sheet: sheet, r0: r0, c0: c0, r1: r1, c1: c1,
                    kind: xlsx::CF_CELL_IS, threshold: thresh, threshold2: thresh2, ..
                };
                cfr.op.clear();
                cfr.op.append(op_code);
                if dxf_id >= 0 && dxf_id < dxfs.len {
                    cfr.fill_set = dxfs[dxf_id].fill_set;
                    cfr.fill_rgb = dxfs[dxf_id].fill_rgb;
                    cfr.text_set = dxfs[dxf_id].text_set;
                    cfr.text_rgb = dxfs[dxf_id].text_rgb;
                }
                model.cond_formats.push(cfr);
            }
        }
    }
    // 3. Embedded Drawings -> Charts (<drawing r:id="rId1"/> -> xl/drawings/drawing1.xml -> xl/charts/chart1.xml)
    if find(src, "drawing") >= 0 && xml_dom::find_spans_at_depth(src, "drawing", 2, spans) {
        for sp in spans {
            let rid = attr_local(src[sp.start..sp.end], "id");
            let draw_part = resolve_opc_rel(book, sheet_part, rid[..]);
            if draw_part.len == 0 { continue; }
            let draw_xml = opc::read(book, draw_part[..]);
            if draw_xml.len == 0 { continue; }
            var anchors: xml_dom::Span[>..] = [];
            if !xml_dom::find_spans_at_depth(draw_xml, "twoCellAnchor", 2, anchors) { continue; }
            var tmp: u8[>..] = [];
            for asp in anchors {
                let anc = draw_xml[asp.start..asp.end];
                var from_sp: xml_dom::Span[>..] = [];
                var to_sp: xml_dom::Span[>..] = [];
                var ch_sp: xml_dom::Span[>..] = [];
                if !xml_dom::find_spans_at_depth(anc, "from", 2, from_sp) || from_sp.len == 0 { continue; }
                if !xml_dom::find_spans_at_depth(anc, "to", 2, to_sp) || to_sp.len == 0 { continue; }
                // Locate <c:chart r:id="..."/> inside anchor
                var crid: u8[>..] = [];
                var cp = xml::parser_new(anc);
                loop {
                    let ct = xml::next_token(cp);
                    if ct.kind == xml::TOK_ERR || ct.kind == xml::TOK_EOF { break; }
                    if (ct.kind == xml::TOK_START_ELEM || ct.kind == xml::TOK_SELF_CLOSE) &&
                       xml_dom::local_name(anc[ct.name_start..ct.name_start + ct.name_len]) == "chart" {
                        let cattrs = anc[ct.data_start..ct.data_start + ct.data_len];
                        var pos = 0;
                        var k: u8[>..] = [];
                        var v: u8[>..] = [];
                        while xml::next_attr(cattrs, pos, k, v) {
                            if xml_dom::local_name(k[..]) == "id" { crid.append(v[..]); break; }
                        }
                        break;
                    }
                }
                if crid.len == 0 { continue; }
                let fr = anc[from_sp[0].start..from_sp[0].end];
                let to = anc[to_sp[0].start..to_sp[0].end];
                var r0 = 0; var c0 = 0; var r1 = 12; var c1 = 5;
                if xml_dom::find_spans_at_depth(fr, "row", 2, ch_sp) && ch_sp.len > 0 {
                    elem_inner_text(fr[ch_sp[0].start..ch_sp[0].end], tmp);
                    let v, ok = parse_int(trim(tmp[..])); if ok { r0 = v; }
                }
                if xml_dom::find_spans_at_depth(fr, "col", 2, ch_sp) && ch_sp.len > 0 {
                    elem_inner_text(fr[ch_sp[0].start..ch_sp[0].end], tmp);
                    let v, ok = parse_int(trim(tmp[..])); if ok { c0 = v; }
                }
                if xml_dom::find_spans_at_depth(to, "row", 2, ch_sp) && ch_sp.len > 0 {
                    elem_inner_text(to[ch_sp[0].start..ch_sp[0].end], tmp);
                    let v, ok = parse_int(trim(tmp[..]));
                    var roff = 0;
                    var ro_sp: xml_dom::Span[>..] = [];
                    if xml_dom::find_spans_at_depth(to, "rowOff", 2, ro_sp) && ro_sp.len > 0 {
                        elem_inner_text(to[ro_sp[0].start..ro_sp[0].end], tmp);
                        let rv, rok = parse_int(trim(tmp[..])); if rok { roff = rv; }
                    }
                    if ok { r1 = max(r0 + 2, if roff == 0 && v > r0 { v - 1 } else { v }); }
                }
                if xml_dom::find_spans_at_depth(to, "col", 2, ch_sp) && ch_sp.len > 0 {
                    elem_inner_text(to[ch_sp[0].start..ch_sp[0].end], tmp);
                    let v, ok = parse_int(trim(tmp[..]));
                    var coff = 0;
                    var co_sp: xml_dom::Span[>..] = [];
                    if xml_dom::find_spans_at_depth(to, "colOff", 2, co_sp) && co_sp.len > 0 {
                        elem_inner_text(to[co_sp[0].start..co_sp[0].end], tmp);
                        let cv, cok = parse_int(trim(tmp[..])); if cok { coff = cv; }
                    }
                    if ok { c1 = max(c0 + 1, if coff == 0 && v > c0 { v - 1 } else { v }); }
                }
                let chart_part = resolve_opc_rel(book, draw_part[..], crid[..]);
                if chart_part.len == 0 { continue; }
                let chart_xml = opc::read(book, chart_part[..]);
                var ch = xlsx::SheetChart { sheet: sheet, r0: r0, c0: c0, r1: r1, c1: c1, .. };
                if parse_chart_xml(chart_xml, model, ch) {
                    model.charts.push(ch);
                }
            }
        }
    }
    // 4. Cell Comments (xl/comments<N>.xml -> red corner triangle + hover popover card)
    let cm_part = str("xl/comments", sheet + 1, ".xml");
    if opc::index(book, cm_part[..]) >= 0 {
        let cm_xml = opc::read(book, cm_part[..]);
        if cm_xml.len > 0 {
            var authors: u8[..48][>..] = [];
            var aspans: xml_dom::Span[>..] = [];
            var tmp_c: u8[>..] = [];
            if xml_dom::find_spans_at_depth(cm_xml, "authors", 2, aspans) && aspans.len == 1 {
                let asec = cm_xml[aspans[0].start..aspans[0].end];
                var aitems: xml_dom::Span[>..] = [];
                if xml_dom::find_spans_at_depth(asec, "author", 2, aitems) {
                    for ai in aitems {
                        elem_inner_text(asec[ai.start..ai.end], tmp_c);
                        var abuf: u8[..48] = "";
                        let alen = min(48, tmp_c.len);
                        abuf.append(tmp_c[..alen]);
                        authors.push(abuf);
                    }
                }
            }
            var clspans: xml_dom::Span[>..] = [];
            if xml_dom::find_spans_at_depth(cm_xml, "commentList", 2, clspans) && clspans.len == 1 {
                let csec = cm_xml[clspans[0].start..clspans[0].end];
                var citems: xml_dom::Span[>..] = [];
                if xml_dom::find_spans_at_depth(csec, "comment", 2, citems) {
                    for ci in citems {
                        let ce = csec[ci.start..ci.end];
                        let ref_s = ooxml::element_attr(ce, "ref");
                        let cr, cc, cok = formula::parse_a1(ref_s[..]);
                        if !cok { continue; }
                        let aid = elem_unsigned(ce, "authorId", 0);
                        var ctxt: u8[>..] = [];
                        var tsp: xml_dom::Span[>..] = [];
                        if xml_dom::find_spans_at_depth(ce, "text", 2, tsp) && tsp.len > 0 {
                            elem_inner_text(ce[tsp[0].start..tsp[0].end], ctxt);
                        }
                        var cm = xlsx::CellComment { sheet: sheet, row: cr, col: cc, .. };
                        if aid >= 0 && aid < authors.len { cm.author = authors[aid]; }
                        let tlen = min(256, ctxt.len);
                        cm.text.append(ctxt[..tlen]);
                        model.comments.push(cm);
                    }
                }
            }
        }
    }
    // 5. Print Page Breaks (<rowBreaks><brk id="..."/> & <colBreaks><brk id="..."/>)
    if find(src, "rowBreaks") >= 0 && xml_dom::find_spans_at_depth(src, "rowBreaks", 2, spans) && spans.len > 0 {
        let rb_sec = src[spans[0].start..spans[0].end];
        if xml_dom::find_spans_at_depth(rb_sec, "brk", 2, kids) {
            for bk in kids {
                let bid = elem_unsigned(rb_sec[bk.start..bk.end], "id", 0);
                if bid > 0 { model.page_breaks.push(xlsx::SheetPageBreak { sheet: sheet, index: bid, is_col: false }); }
            }
        }
    }
    if find(src, "colBreaks") >= 0 && xml_dom::find_spans_at_depth(src, "colBreaks", 2, spans) && spans.len > 0 {
        let cb_sec = src[spans[0].start..spans[0].end];
        if xml_dom::find_spans_at_depth(cb_sec, "brk", 2, kids) {
            for bk in kids {
                let bid = elem_unsigned(cb_sec[bk.start..bk.end], "id", 0);
                if bid > 0 { model.page_breaks.push(xlsx::SheetPageBreak { sheet: sheet, index: bid, is_col: true }); }
            }
        }
    }
    // 6. Excel Structured Tables (<tableParts><tablePart r:id="..."/> -> xl/tables/table*.xml)
    if find(src, "tableParts") >= 0 && xml_dom::find_spans_at_depth(src, "tableParts", 2, spans) && spans.len > 0 {
        let tp_sec = src[spans[0].start..spans[0].end];
        if xml_dom::find_spans_at_depth(tp_sec, "tablePart", 2, kids) {
            for tk in kids {
                let trid = attr_local(tp_sec[tk.start..tk.end], "id");
                let tpart = resolve_opc_rel(book, sheet_part, trid[..]);
                if tpart.len == 0 { continue; }
                let txml = opc::read(book, tpart[..]);
                if txml.len == 0 { continue; }
                let tref = ooxml::element_attr(txml, "ref");
                let tr0, tc0, tr1, tc1, tok = parse_a1_range(tref[..]);
                if !tok { continue; }
                let tot_s = ooxml::element_attr(txml, "totalsRowShown");
                let tot = tot_s[..] == "1" || tot_s[..] == "true";
                var banded = true;
                var stsp: xml_dom::Span[>..] = [];
                if xml_dom::find_spans_at_depth(txml, "tableStyleInfo", 2, stsp) && stsp.len > 0 {
                    let sr = ooxml::element_attr(txml[stsp[0].start..stsp[0].end], "showRowStripes");
                    if sr[..] == "0" || sr[..] == "false" { banded = false; }
                }
                model.table_bands.push(xlsx::SheetTableBand {
                    sheet: sheet, r0: tr0, c0: tc0, r1: tr1, c1: tc1,
                    banded_rows: banded, totals_row: tot,
                });
            }
        }
    }
    // 7. In-cell Sparklines (<x14:sparklineGroups>)
    if find(src, "sparkline") >= 0 {
        let is_bar = find(src, "type=\"column\"") >= 0;
        var p_sp = xml::parser_new(src);
        var in_sp = false;
        var in_f = false;
        var in_sq = false;
        var sp_f: u8[>..] = [];
        var sp_sq: u8[>..] = [];
        loop {
            let tok = xml::next_token(p_sp);
            if tok.kind == xml::TOK_ERR || tok.kind == xml::TOK_EOF { break; }
            if tok.kind == xml::TOK_START_ELEM {
                let tag = xml_dom::local_name(src[tok.name_start..tok.name_start + tok.name_len]);
                if tag == "sparkline" { in_sp = true; sp_f.clear(); sp_sq.clear(); }
                else if in_sp && tag == "f" { in_f = true; }
                else if in_sp && tag == "sqref" { in_sq = true; }
            } else if tok.kind == xml::TOK_END_ELEM {
                let tag = xml_dom::local_name(src[tok.name_start..tok.name_start + tok.name_len]);
                if tag == "f" { in_f = false; }
                else if tag == "sqref" { in_sq = false; }
                else if tag == "sparkline" && in_sp {
                    in_sp = false;
                    let bang = find(sp_f[..], "!");
                    let rng = if bang >= 0 && bang + 1 < sp_f.len { sp_f[bang + 1..] } else { sp_f[..] };
                    let sr0, sc0, sr1, sc1, rok = parse_a1_range(trim(rng));
                    let dr, dc, dok = formula::parse_a1(trim(sp_sq[..]));
                    if rok && dok {
                        model.sparklines.push(xlsx::SheetSparkline {
                            sheet: sheet, row: dr, col: dc,
                            r0: sr0, c0: sc0, r1: sr1, c1: sc1,
                            is_bar: is_bar, ..
                        });
                    }
                }
            } else if tok.kind == xml::TOK_TEXT {
                if in_f { let _ = xml::unescape(src[tok.data_start..tok.data_start + tok.data_len], sp_f); }
                else if in_sq { let _ = xml::unescape(src[tok.data_start..tok.data_start + tok.data_len], sp_sq); }
            }
        }
    }
}
