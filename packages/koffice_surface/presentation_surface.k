namespace koffice_surface;
import std;
import math;
import koffice_raster;
import koffice_raster.shadow;
import kgpui;
import koffice_pptx;
import koffice_grapheme;
import .office_ribbon;
import .slide_ribbon;
import .scrollbar;
import .slide_rail;
import .slide_sorter;

const PRES_RAIL_THUMBS: i64 = 0;
const PRES_RAIL_OUTLINE: i64 = 1;

struct PresentationSurfaceSpec {
    width: i64 = 1280,
    height: i64 = 800,
    theme_mode: i64 = kgpui_theme::THEME_LIGHT,
    ribbon_collapsed: bool = false,
    show_notes: bool = true,
    notes_focused: bool = false,
    rail_mode: i64 = 0,
    selected_element: i64 = -1,
    first_slide: i64 = 0,
    drop_slot: i64 = -1,
    can_undo: bool = false,
    can_redo: bool = false,
    local: bool = true,
    has_copy: bool = false,
    english: bool = false,
    zoom_pct: i64 = 90,
    dirty: bool = false,
    ribbon_tab: i64 = 0,
}

fn slide_card(c: raster::Canvas&, deck: const pptx::PresentationDeck&, idx: i64,
    x: i64, y: i64, w: i64, h: i64, pal: kgpui_theme::Palette) {
    let use_slide_bg = idx >= 0 && idx < deck.slides.len && deck.slides[idx].bg_override;
    let bg = if use_slide_bg {
        raster::hex(deck.slides[idx].bg_rgb)
    } else if deck.master.bg_rgb != 0xFFFFFF {
        raster::hex(deck.master.bg_rgb)
    } else {
        pal.page_sheet
    };
    let use_grad = if use_slide_bg { deck.slides[idx].bg_gradient } else { deck.master.bg_gradient };
    if use_grad {
        let bg2 = raster::hex(if use_slide_bg { deck.slides[idx].bg_rgb2 } else { deck.master.bg_rgb2 });
        raster::fill_rect_gradient(c, x, y, w, h, bg, bg2, true);
    } else {
        raster::fill_rect(c, x, y, w, h, bg);
    }
    let in_show = (deck.view_mode == pptx::VIEW_SLIDESHOW || deck.view_mode == pptx::VIEW_PRESENTER) && idx == deck.active_slide;
    for el in deck.elements {
        if el.slide_index != idx { continue; }
        if in_show && deck.animations.len > 0 {
            var click_step = 0;
            var hidden = false;
            for an in deck.animations {
                if an.slide_index != idx { continue; }
                if an.trigger == pptx::TRIG_ON_CLICK { click_step++; }
                if an.element_id == el.id && (an.effect == pptx::ANIM_ENTRANCE_FADE || an.effect == pptx::ANIM_ENTRANCE_FLY) {
                    if click_step > deck.anim_step { hidden = true; }
                    break;
                }
            }
            if hidden { continue; }
        }
        let ex = x + trunc((el.x * w) / deck.stage_w) as i64;
        let ey = y + trunc((el.y * h) / deck.stage_h) as i64;
        let ew = max(8, trunc((el.w * w) / deck.stage_w) as i64);
        let eh = max(6, trunc((el.h * h) / deck.stage_h) as i64);
        let bw = min(ew, x + w - ex);
        let bh = min(eh, y + h - ey);
        if el.kind == pptx::ELEM_IMAGE && el.media_len > 0 && bw > 0 && bh > 0 && ex >= x && ey >= y {
            let raw = deck.media_pool[el.media_off..el.media_off + el.media_len];
            var decoded = raster::Image { .. };
            if raster::decode_png(raw, decoded) || raster::decode_bmp(raw, decoded) || raster::decode_jpeg(raw, decoded) {
                if el.crop_l > 0 || el.crop_t > 0 || el.crop_r > 0 || el.crop_b > 0 {
                    raster::crop_image(decoded, el.crop_l, el.crop_t, el.crop_r, el.crop_b);
                }
                if el.shape_geom == 1 || el.shape_geom == 2 {
                    raster::mask_image_shape(decoded, el.shape_geom);
                }
                let _ = raster::blit_image_scaled(c, decoded, ex, ey, bw, bh);
                continue;
            }
        }
        if el.kind == pptx::ELEM_CHART && bw > 0 && bh > 0 && ex >= x && ey >= y {
            raster::fill_rect(c,ex,ey,bw,bh,raster::hex(0xFFFFFF));
            let n = el.chart_end-el.chart_start;
            if n < 1 || el.chart_end > deck.points.len {
                if bw > 75 && bh > 24 { raster::button_text(c,ex,ey,bw,bh,"Chart",12,raster::hex(0x475569)); }
                continue;
            }
            let points = deck.points[el.chart_start..el.chart_end];
            if el.chart_kind != 0 && bw >= 60 && bh >= 48 {
                let has_title = el.text.len > 0 && bw >= 120 && bh >= 90;
                let top_pad = if has_title { 24 } else { 4 };
                if has_title {
                    raster::button_text(c, ex, ey + 2, bw, 22, el.text[..], 13, raster::hex(0x1E293B));
                }
                var cspec = raster::ChartSpec {
                    kind: el.chart_kind,
                    x: ex + 4, y: ey + top_pad, width: max(16, bw - 8), height: max(16, bh - top_pad - 4),
                    bg: raster::hex(0xFFFFFF),
                    border: raster::hex(0xE2E8F0),
                    show_values: bw >= 140 && bh >= 100, ..
                };
                var cvals: f64[>..] = [];
                for pt in points { cvals.push(pt.value); }
                raster::chart_add_series(cspec, raster::hex(deck.master.clr_scheme[0]), cvals[..]);
                let _ = raster::render_chart(c, cspec);
                if bw >= 80 && bh >= 60 {
                    raster::stroke_rounded_rect(c, ex, ey, bw, bh, 4, 1, raster::hex(0xE2E8F0));
                }
                continue;
            }
            var low = 0.0;
            var high = 0.0;
            for pt in points { low = min(low,pt.value); high = max(high,pt.value); }
            let nice_hi, gsteps = raster::nice_chart_scale(high);
            if high > 0.0 { high = nice_hi; }
            if high == low { high = 1.0; }
            let labels = bh >= 90 && bw >= n*38;
            let inset = if labels { 20 } else { 0 };
            let top = ey+inset*2;
            let plot = bh-inset*3;
            let zero = top + trunc(high/(high-low)*plot) as i64;
            let ink = raster::hex(0x1E293B);
            if labels { raster::button_text(c,ex,ey,bw,24,el.text[..],13,ink); }
            // Crisp horizontal plot gridlines matching Calc charts
            for gi in gsteps {
                let gy = top + (plot * gi) / gsteps;
                raster::fill_rect(c, ex + 4, gy, max(0, bw - 8), 1, raster::hex(0xE2E8F0));
            }
            for pt,j in points {
                let left = ex+bw*j/n;
                let slot = ex+bw*(j+1)/n-left;
                if slot < 1 { continue; }
                let v = top+trunc((high-pt.value)/(high-low)*plot) as i64;
                let edge = slot/5;
                let bar_w = max(1, slot - edge * 2);
                let bar_h = abs(v - zero);
                if v != zero {
                    let bar_clr = raster::hex(deck.master.clr_scheme[0]);
                    if bar_w >= 6 && bar_h >= 6 {
                        raster::fill_rounded_rect(c, left + edge, min(v, zero), bar_w, bar_h, 3, bar_clr);
                    } else {
                        raster::fill_rect(c, left + edge, min(v, zero), bar_w, bar_h, bar_clr);
                    }
                }
                if labels {
                    raster::button_text(c,left,ey+bh-inset,slot,inset,pt.category[..],11,ink);
                    raster::button_text(c,left,if v > zero { v-17 } else { v-18 },slot,17,pt.label[..],10,
                        if v > zero && v-zero >= 17 { raster::hex(0xFFFFFF) } else { ink });
                }
            }
            raster::fill_rect(c,ex,min(ey+bh-1,zero),bw,1,raster::hex(0x94A3B8));
            if bw >= 80 && bh >= 60 {
                raster::stroke_rounded_rect(c, ex, ey, bw, bh, 4, 1, raster::hex(0xE2E8F0));
            }
            continue;
        }
        if el.kind == pptx::ELEM_TABLE && bw > 8 && bh > 8 && ex >= x && ey >= y &&
            (el.tbl_cell_end > el.tbl_cell_start || el.text.len > 0) {
            let hdr_c = raster::hex(deck.master.clr_scheme[0]);
            let hdr_dark = ((hdr_c.r as i64) * 299 + (hdr_c.g as i64) * 587 + (hdr_c.b as i64) * 114) / 1000 < 140;
            let fsz = slide_font_px(14.0, w);
            if el.tbl_cell_end > el.tbl_cell_start && el.tbl_rows > 0 && el.tbl_cols > 0 {
                let rows_n = el.tbl_rows;
                let cols_n = el.tbl_cols;
                let row_h = max(8, bh / rows_n);
                let cw = max(1, bw / cols_n);
                var col_x: i64[13] = [0; 13];
                col_x[0] = ex;
                var acc_x = ex;
                for ci in min(cols_n, 12) {
                    let w_ci = if el.tbl_col_sum > 0 && el.tbl_col_weights[ci] > 0 {
                        max(1, (bw * el.tbl_col_weights[ci] + el.tbl_col_sum / 2) / el.tbl_col_sum)
                    } else { cw };
                    acc_x += w_ci;
                    col_x[ci + 1] = min(ex + bw, acc_x);
                }
                for ti in el.tbl_cell_start..el.tbl_cell_end {
                    let cell = deck.table_cells[ti];
                    if cell.h_merge || cell.v_merge { continue; }
                    let ry = ey + cell.row * row_h;
                    let end_r = min(rows_n, cell.row + max(1, cell.row_span));
                    let rh = if end_r == rows_n { max(1, ey + bh - ry) } else { max(1, (end_r - cell.row) * row_h) };
                    let cx = if cell.col < 12 { col_x[cell.col] } else { ex + cell.col * cw };
                    let end_c = min(cols_n, cell.col + max(1, cell.col_span));
                    let cell_w = if end_c == cols_n { max(1, ex + bw - cx) }
                                 else if end_c <= 12 { max(1, col_x[end_c] - cx) }
                                 else { max(1, (end_c - cell.col) * cw) };
                    let bg_c = if cell.fill_set { raster::hex(cell.fill_rgb) }
                               else if cell.row == 0 { hdr_c }
                               else if cell.row % 2 == 0 { raster::hex(0xF1F5F9) }
                               else { raster::hex(0xFFFFFF) };
                    raster::fill_rect(c, cx, ry, cell_w, rh, bg_c);
                    raster::stroke_rect(c, cx, ry, cell_w, rh, 1, raster::hex(0xCBD5E1));
                    let cell_dark = ((bg_c.r as i64) * 299 + (bg_c.g as i64) * 587 + (bg_c.b as i64) * 114) / 1000 < 140;
                    let ink = if cell.text_set { raster::hex(cell.text_rgb) }
                              else if cell_dark { raster::hex(0xFFFFFF) }
                              else { raster::hex(0x1E293B) };
                    let cell_s = cell.text[..];
                    var tx_t = cx + 4;
                    if cell.align == 1 || cell.align == 2 {
                        let tw_t = raster::measure_canvas_text(c, cell_s, fsz);
                        let avail_t = max(0, cell_w - 8);
                        tx_t = cx + 4 + (if cell.align == 1 { max(0, (avail_t - tw_t) / 2) } else { max(0, avail_t - tw_t) });
                    }
                    raster::draw_text_clipped(c, tx_t, ry + max(1, (rh - fsz) / 2), cell_s,
                        fsz, ink, cx + 2, ry + 1, cx + cell_w - 2, ry + rh - 1, cell.bold || cell.row == 0, false);
                }
                continue;
            }
            let txt = el.text[..];
            var rows_n = 1;
            for ch in txt { if ch == '\n' { rows_n++; } }
            let row_h = max(8, bh / rows_n);
            var r_i = 0;
            var r_start = 0;
            for pos in txt.len + 1 {
                if pos < txt.len && txt[pos] != '\n' { continue; }
                let row_s = txt[r_start..pos];
                let ry = ey + r_i * row_h;
                let rh = if r_i + 1 == rows_n { max(1, ey + bh - ry) } else { row_h };
                if r_i == 0 { raster::fill_rect(c, ex, ry, bw, rh, hdr_c); }
                else if r_i % 2 == 0 { raster::fill_rect(c, ex, ry, bw, rh, raster::hex(0xF1F5F9)); }
                else { raster::fill_rect(c, ex, ry, bw, rh, raster::hex(0xFFFFFF)); }
                var cols_n = 1;
                for ch in row_s { if ch == '\t' { cols_n++; } }
                let cw = max(1, bw / cols_n);
                var col_x: i64[13] = [0; 13];
                col_x[0] = ex;
                var acc_x = ex;
                for ci in min(cols_n, 12) {
                    let w_ci = if el.tbl_col_sum > 0 && el.tbl_col_weights[ci] > 0 {
                        max(1, (bw * el.tbl_col_weights[ci] + el.tbl_col_sum / 2) / el.tbl_col_sum)
                    } else { cw };
                    acc_x += w_ci;
                    col_x[ci + 1] = min(ex + bw, acc_x);
                }
                var c_i = 0;
                var c_start = 0;
                for cp in row_s.len + 1 {
                    if cp < row_s.len && row_s[cp] != '\t' { continue; }
                    let cx = if c_i < 12 { col_x[c_i] } else { ex + c_i * cw };
                    let cell_w = if c_i + 1 == cols_n { max(1, ex + bw - cx) }
                                 else if c_i < 12 { max(1, col_x[c_i + 1] - cx) }
                                 else { cw };
                    raster::stroke_rect(c, cx, ry, cell_w, rh, 1, raster::hex(0xCBD5E1));
                    let ink = if r_i == 0 { if hdr_dark { raster::hex(0xFFFFFF) } else { raster::hex(0x1E293B) } } else { raster::hex(0x1E293B) };
                    let cell_s = row_s[c_start..cp];
                    let col_al = if c_i < 12 { el.tbl_col_align[c_i] } else { 0 };
                    var tx_t = cx + 4;
                    if col_al == 1 || col_al == 2 {
                        let tw_t = raster::measure_canvas_text(c, cell_s, fsz);
                        let avail_t = max(0, cell_w - 8);
                        tx_t = cx + 4 + (if col_al == 1 { max(0, (avail_t - tw_t) / 2) } else { max(0, avail_t - tw_t) });
                    }
                    raster::draw_text_clipped(c, tx_t, ry + max(1, (rh - fsz) / 2), cell_s,
                        fsz, ink, cx + 2, ry + 1, cx + cell_w - 2, ry + rh - 1, r_i == 0, false);
                    c_i++;
                    c_start = cp + 1;
                }
                r_i++;
                r_start = pos + 1;
            }
            continue;
        }
        if el.kind == pptx::ELEM_LINE && ex >= x && ey >= y {
            var lp = raster::Path2D { .. };
            let lc = if el.stroke_set { raster::hex(el.stroke_rgb) } else { raster::hex(el.fill_rgb) };
            let x0 = (if el.flip_h { ex + bw } else { ex }) as f64;
            let y0 = (if el.flip_v { ey + bh } else { ey }) as f64;
            let x1 = (if el.flip_h { ex } else { ex + bw }) as f64;
            let y1 = (if el.flip_v { ey } else { ey + bh }) as f64;
            let base_sw = if el.stroke_w_px > 0.0 { el.stroke_w_px * (w as f64) / max(1.0, deck.stage_w) } else { (w as f64) / 480.0 };
            let sw_l = max(1.5, base_sw);
            let d_on = if el.shape_geom == 3 { 6.0 } else { 0.0 };
            let d_off = if el.shape_geom == 3 { 4.0 } else { 0.0 };
            raster::path_move_to(lp, x0, y0);
            raster::path_line_to(lp, x1, y1);
            raster::stroke_path_styled(c, lp, sw_l, lc, raster::CAP_ROUND, raster::JOIN_ROUND, d_on, d_off);
            let dx = x1 - x0;
            let dy = y1 - y0;
            let seg_len = sqrt(dx * dx + dy * dy);
            if (el.shape_geom == 1 || el.shape_geom == 2) && seg_len > 6.0 {
                let ux = dx / seg_len;
                let uy = dy / seg_len;
                let head = max(5.0, min(14.0, sw_l * 4.5));
                let wing = head * 0.45;
                var ah = raster::Path2D { .. };
                raster::path_move_to(ah, x1, y1);
                raster::path_line_to(ah, x1 - ux * head - uy * wing, y1 - uy * head + ux * wing);
                raster::path_line_to(ah, x1 - ux * head + uy * wing, y1 - uy * head - ux * wing);
                raster::path_close(ah);
                raster::fill_path(c, ah, lc, raster::FILL_NONZERO);
                if el.shape_geom == 2 {
                    var ah2 = raster::Path2D { .. };
                    raster::path_move_to(ah2, x0, y0);
                    raster::path_line_to(ah2, x0 + ux * head - uy * wing, y0 + uy * head + ux * wing);
                    raster::path_line_to(ah2, x0 + ux * head + uy * wing, y0 + uy * head - ux * wing);
                    raster::path_close(ah2);
                    raster::fill_path(c, ah2, lc, raster::FILL_NONZERO);
                }
            }
            continue;
        }
        if el.kind != pptx::ELEM_TEXT && ex >= x && ey >= y {
            let raw_fc = raster::hex(el.fill_rgb);
            let draw_fill = el.fill_alpha > 0;
            let fill_c = raster::rgba(raw_fc.r, raw_fc.g, raw_fc.b, clamp(el.fill_alpha, 0, 255) as! u8);
            let do_stroke = el.stroke_set && w >= 240;
            let sc_rgb = raster::hex(el.stroke_rgb);
            let sw_s = max(1.0, if el.stroke_w_px > 0.0 { el.stroke_w_px * (w as f64) / max(1.0, deck.stage_w) } else { (w as f64) / 720.0 });
            let sw_i = max(1, trunc(sw_s + 0.5) as i64);
            let d_on_s = if el.stroke_dashed { 6.0 } else { 0.0 };
            let d_off_s = if el.stroke_dashed { 4.0 } else { 0.0 };
            let rcx = (ex as f64) + (bw as f64) * 0.5;
            let rcy = (ey as f64) + (bh as f64) * 0.5;
            let rot_d = el.rotation_deg % 360;
            if el.shape_geom == 1 {
                let rr_rad = max(3, min(bw, bh) / 5);
                if rot_d != 0 {
                    var rp = raster::Path2D { .. };
                    raster::path_rounded_rect(rp, ex as f64, ey as f64, bw as f64, bh as f64, rr_rad as f64);
                    raster::path_rotate(rp, rcx, rcy, rot_d);
                    if draw_fill { raster::fill_path(c, rp, fill_c, raster::FILL_NONZERO); }
                    if do_stroke { raster::stroke_path_styled(c, rp, sw_s, sc_rgb, raster::CAP_ROUND, raster::JOIN_ROUND, d_on_s, d_off_s); }
                } else {
                    if draw_fill && w >= 300 {
                        raster::box_shadow_clipped(c, ex, ey, bw, bh, 0, 3, 10, raster::rgba(15, 23, 42, if el.has_shadow { 42 } else { 24 }), x, y, x + w, y + h);
                    }
                    if draw_fill { raster::fill_rounded_rect(c, ex, ey, bw, bh, rr_rad, fill_c); }
                    if do_stroke {
                        if el.stroke_dashed {
                            var rp = raster::Path2D { .. };
                            raster::path_rounded_rect(rp, ex as f64, ey as f64, bw as f64, bh as f64, rr_rad as f64);
                            raster::stroke_path_styled(c, rp, sw_s, sc_rgb, raster::CAP_ROUND, raster::JOIN_ROUND, d_on_s, d_off_s);
                        } else {
                            raster::stroke_rounded_rect(c, ex, ey, bw, bh, rr_rad, sw_i, sc_rgb);
                        }
                    }
                }
            } else if el.shape_geom == 2 && bw >= 8 && bh >= 8 {
                var ep = raster::Path2D { .. };
                let rx = (bw as f64) * 0.5;
                let ry = (bh as f64) * 0.5;
                raster::path_ellipse(ep, rcx, rcy, rx, ry, 12);
                if rot_d != 0 { raster::path_rotate(ep, rcx, rcy, rot_d); }
                if draw_fill { raster::fill_path(c, ep, fill_c, raster::FILL_NONZERO); }
                if do_stroke { raster::stroke_path_styled(c, ep, sw_s, sc_rgb, raster::CAP_ROUND, raster::JOIN_ROUND, d_on_s, d_off_s); }
            } else if el.shape_geom == 3 && bw >= 12 && bh >= 8 {
                var ap = raster::Path2D { .. };
                let x0 = ex as f64;
                let y0 = ey as f64;
                let w_f = bw as f64;
                let h_f = bh as f64;
                raster::path_move_to(ap, x0, y0 + h_f * 0.28);
                raster::path_line_to(ap, x0 + w_f * 0.62, y0 + h_f * 0.28);
                raster::path_line_to(ap, x0 + w_f * 0.62, y0);
                raster::path_line_to(ap, x0 + w_f, y0 + h_f * 0.5);
                raster::path_line_to(ap, x0 + w_f * 0.62, y0 + h_f);
                raster::path_line_to(ap, x0 + w_f * 0.62, y0 + h_f * 0.72);
                raster::path_line_to(ap, x0, y0 + h_f * 0.72);
                raster::path_close(ap);
                if rot_d != 0 { raster::path_rotate(ap, rcx, rcy, rot_d); }
                if draw_fill { raster::fill_path(c, ap, fill_c, raster::FILL_NONZERO); }
                if do_stroke { raster::stroke_path_styled(c, ap, sw_s, sc_rgb, raster::CAP_ROUND, raster::JOIN_ROUND, d_on_s, d_off_s); }
            } else if el.shape_geom == 4 && bw >= 8 && bh >= 8 {
                var dp = raster::Path2D { .. };
                let x0 = ex as f64; let y0 = ey as f64;
                let w_f = bw as f64; let h_f = bh as f64;
                raster::path_move_to(dp, x0 + w_f * 0.5, y0);
                raster::path_line_to(dp, x0 + w_f, y0 + h_f * 0.5);
                raster::path_line_to(dp, x0 + w_f * 0.5, y0 + h_f);
                raster::path_line_to(dp, x0, y0 + h_f * 0.5);
                raster::path_close(dp);
                if rot_d != 0 { raster::path_rotate(dp, rcx, rcy, rot_d); }
                if draw_fill { raster::fill_path(c, dp, fill_c, raster::FILL_NONZERO); }
                if do_stroke { raster::stroke_path_styled(c, dp, sw_s, sc_rgb, raster::CAP_ROUND, raster::JOIN_ROUND, d_on_s, d_off_s); }
            } else if el.shape_geom == 5 && bw >= 8 && bh >= 8 {
                var tp = raster::Path2D { .. };
                let x0 = ex as f64; let y0 = ey as f64;
                let w_f = bw as f64; let h_f = bh as f64;
                raster::path_move_to(tp, x0 + w_f * 0.5, y0);
                raster::path_line_to(tp, x0 + w_f, y0 + h_f);
                raster::path_line_to(tp, x0, y0 + h_f);
                raster::path_close(tp);
                if rot_d != 0 { raster::path_rotate(tp, rcx, rcy, rot_d); }
                if draw_fill { raster::fill_path(c, tp, fill_c, raster::FILL_NONZERO); }
                if do_stroke { raster::stroke_path_styled(c, tp, sw_s, sc_rgb, raster::CAP_ROUND, raster::JOIN_ROUND, d_on_s, d_off_s); }
            } else if el.shape_geom == 6 && bw >= 12 && bh >= 12 {
                // OOXML star5 (5-point star)
                var sp = raster::Path2D { .. };
                let rx = (bw as f64) * 0.5;
                let ry = (bh as f64) * 0.5;
                for si in 10 {
                    let ang = -1.57079632679 + (si as f64) * 0.62831853071;
                    let rr = if (si % 2) == 0 { 1.0 } else { 0.42 };
                    let sx = rcx + cos(ang) * rx * rr;
                    let sy = rcy + sin(ang) * ry * rr;
                    if si == 0 { raster::path_move_to(sp, sx, sy); }
                    else { raster::path_line_to(sp, sx, sy); }
                }
                raster::path_close(sp);
                if rot_d != 0 { raster::path_rotate(sp, rcx, rcy, rot_d); }
                if draw_fill { raster::fill_path(c, sp, fill_c, raster::FILL_NONZERO); }
                if do_stroke { raster::stroke_path_styled(c, sp, sw_s, sc_rgb, raster::CAP_ROUND, raster::JOIN_ROUND, d_on_s, d_off_s); }
            } else if el.shape_geom == 7 && bw >= 12 && bh >= 8 {
                // OOXML homePlate / Pentagon banner
                var hp = raster::Path2D { .. };
                let x0 = ex as f64; let y0 = ey as f64;
                let w_f = bw as f64; let h_f = bh as f64;
                raster::path_move_to(hp, x0, y0);
                raster::path_line_to(hp, x0 + w_f * 0.78, y0);
                raster::path_line_to(hp, x0 + w_f, y0 + h_f * 0.5);
                raster::path_line_to(hp, x0 + w_f * 0.78, y0 + h_f);
                raster::path_line_to(hp, x0, y0 + h_f);
                raster::path_close(hp);
                if rot_d != 0 { raster::path_rotate(hp, rcx, rcy, rot_d); }
                if draw_fill { raster::fill_path(c, hp, fill_c, raster::FILL_NONZERO); }
                if do_stroke { raster::stroke_path_styled(c, hp, sw_s, sc_rgb, raster::CAP_ROUND, raster::JOIN_ROUND, d_on_s, d_off_s); }
            } else if el.shape_geom == 8 && bw >= 16 && bh >= 16 {
                // OOXML wedgeRoundRectCallout (speech bubble + tail)
                let body_h = max(8, (bh * 78) / 100);
                let cr = max(3, min(bw, body_h) / 6);
                raster::fill_rounded_rect(c, ex, ey, bw, body_h, cr, fill_c);
                if do_stroke { raster::stroke_rounded_rect(c, ex, ey, bw, body_h, cr, 1, sc_rgb); }
                var tail = raster::Path2D { .. };
                let x0 = ex as f64; let y0 = ey as f64;
                let w_f = bw as f64; let bh_f = body_h as f64;
                raster::path_move_to(tail, x0 + w_f * 0.22, y0 + bh_f - 1.0);
                raster::path_line_to(tail, x0 + w_f * 0.36, y0 + bh_f - 1.0);
                raster::path_line_to(tail, x0 + w_f * 0.14, y0 + (bh as f64));
                raster::path_close(tail);
                if draw_fill { raster::fill_path(c, tail, fill_c, raster::FILL_NONZERO); }
            } else if el.shape_geom == 9 && bw >= 12 && bh >= 8 {
                var ap = raster::Path2D { .. };
                let x0 = ex as f64; let y0 = ey as f64;
                let w_f = bw as f64; let h_f = bh as f64;
                raster::path_move_to(ap, x0, y0 + h_f * 0.5);
                raster::path_line_to(ap, x0 + w_f * 0.38, y0);
                raster::path_line_to(ap, x0 + w_f * 0.38, y0 + h_f * 0.28);
                raster::path_line_to(ap, x0 + w_f, y0 + h_f * 0.28);
                raster::path_line_to(ap, x0 + w_f, y0 + h_f * 0.72);
                raster::path_line_to(ap, x0 + w_f * 0.38, y0 + h_f * 0.72);
                raster::path_line_to(ap, x0 + w_f * 0.38, y0 + h_f);
                raster::path_close(ap);
                if rot_d != 0 { raster::path_rotate(ap, rcx, rcy, rot_d); }
                if draw_fill { raster::fill_path(c, ap, fill_c, raster::FILL_NONZERO); }
                if do_stroke { raster::stroke_path_styled(c, ap, sw_s, sc_rgb, raster::CAP_ROUND, raster::JOIN_ROUND, d_on_s, d_off_s); }
            } else if el.shape_geom == 10 && bw >= 8 && bh >= 12 {
                var ap = raster::Path2D { .. };
                let x0 = ex as f64; let y0 = ey as f64;
                let w_f = bw as f64; let h_f = bh as f64;
                raster::path_move_to(ap, x0 + w_f * 0.5, y0);
                raster::path_line_to(ap, x0 + w_f, y0 + h_f * 0.38);
                raster::path_line_to(ap, x0 + w_f * 0.72, y0 + h_f * 0.38);
                raster::path_line_to(ap, x0 + w_f * 0.72, y0 + h_f);
                raster::path_line_to(ap, x0 + w_f * 0.28, y0 + h_f);
                raster::path_line_to(ap, x0 + w_f * 0.28, y0 + h_f * 0.38);
                raster::path_line_to(ap, x0, y0 + h_f * 0.38);
                raster::path_close(ap);
                if rot_d != 0 { raster::path_rotate(ap, rcx, rcy, rot_d); }
                if draw_fill { raster::fill_path(c, ap, fill_c, raster::FILL_NONZERO); }
                if do_stroke { raster::stroke_path_styled(c, ap, sw_s, sc_rgb, raster::CAP_ROUND, raster::JOIN_ROUND, d_on_s, d_off_s); }
            } else if el.shape_geom == 11 && bw >= 8 && bh >= 12 {
                var ap = raster::Path2D { .. };
                let x0 = ex as f64; let y0 = ey as f64;
                let w_f = bw as f64; let h_f = bh as f64;
                raster::path_move_to(ap, x0 + w_f * 0.28, y0);
                raster::path_line_to(ap, x0 + w_f * 0.72, y0);
                raster::path_line_to(ap, x0 + w_f * 0.72, y0 + h_f * 0.62);
                raster::path_line_to(ap, x0 + w_f, y0 + h_f * 0.62);
                raster::path_line_to(ap, x0 + w_f * 0.5, y0 + h_f);
                raster::path_line_to(ap, x0, y0 + h_f * 0.62);
                raster::path_line_to(ap, x0 + w_f * 0.28, y0 + h_f * 0.62);
                raster::path_close(ap);
                if rot_d != 0 { raster::path_rotate(ap, rcx, rcy, rot_d); }
                if draw_fill { raster::fill_path(c, ap, fill_c, raster::FILL_NONZERO); }
                if do_stroke { raster::stroke_path_styled(c, ap, sw_s, sc_rgb, raster::CAP_ROUND, raster::JOIN_ROUND, d_on_s, d_off_s); }
            } else if el.shape_geom == 12 && bw >= 12 && bh >= 10 {
                var hp = raster::Path2D { .. };
                let x0 = ex as f64; let y0 = ey as f64;
                let w_f = bw as f64; let h_f = bh as f64;
                raster::path_move_to(hp, x0 + w_f * 0.25, y0);
                raster::path_line_to(hp, x0 + w_f * 0.75, y0);
                raster::path_line_to(hp, x0 + w_f, y0 + h_f * 0.5);
                raster::path_line_to(hp, x0 + w_f * 0.75, y0 + h_f);
                raster::path_line_to(hp, x0 + w_f * 0.25, y0 + h_f);
                raster::path_line_to(hp, x0, y0 + h_f * 0.5);
                raster::path_close(hp);
                if rot_d != 0 { raster::path_rotate(hp, rcx, rcy, rot_d); }
                if draw_fill { raster::fill_path(c, hp, fill_c, raster::FILL_NONZERO); }
                if do_stroke { raster::stroke_path_styled(c, hp, sw_s, sc_rgb, raster::CAP_ROUND, raster::JOIN_ROUND, d_on_s, d_off_s); }
            } else if el.shape_geom == 13 && bw >= 12 && bh >= 8 {
                var pp = raster::Path2D { .. };
                let x0 = ex as f64; let y0 = ey as f64;
                let w_f = bw as f64; let h_f = bh as f64;
                raster::path_move_to(pp, x0 + w_f * 0.2, y0);
                raster::path_line_to(pp, x0 + w_f, y0);
                raster::path_line_to(pp, x0 + w_f * 0.8, y0 + h_f);
                raster::path_line_to(pp, x0, y0 + h_f);
                raster::path_close(pp);
                if rot_d != 0 { raster::path_rotate(pp, rcx, rcy, rot_d); }
                if draw_fill { raster::fill_path(c, pp, fill_c, raster::FILL_NONZERO); }
                if do_stroke { raster::stroke_path_styled(c, pp, sw_s, sc_rgb, raster::CAP_ROUND, raster::JOIN_ROUND, d_on_s, d_off_s); }
            } else if rot_d != 0 {
                var rp = raster::Path2D { .. };
                raster::path_rounded_rect(rp, ex as f64, ey as f64, bw as f64, bh as f64, 0.0);
                raster::path_rotate(rp, rcx, rcy, rot_d);
                if draw_fill { raster::fill_path(c, rp, fill_c, raster::FILL_NONZERO); }
                if do_stroke { raster::stroke_path_styled(c, rp, sw_s, sc_rgb, raster::CAP_BUTT, raster::JOIN_MITER, d_on_s, d_off_s); }
            } else if el.fill_gradient {
                if el.has_shadow && w >= 300 {
                    raster::box_shadow_clipped(c, ex, ey, bw, bh, 0, 4, 12, raster::rgba(15, 23, 42, 40), x, y, x + w, y + h);
                }
                raster::fill_rect_gradient(c, ex, ey, bw, bh, fill_c, raster::hex(el.fill_rgb2), !el.fill_grad_horiz);
                if do_stroke { raster::stroke_rect(c, ex, ey, bw, bh, sw_i, sc_rgb); }
            } else {
                if draw_fill && el.has_shadow && w >= 300 {
                    raster::box_shadow_clipped(c, ex, ey, bw, bh, 0, 4, 12, raster::rgba(15, 23, 42, 40), x, y, x + w, y + h);
                }
                if draw_fill { raster::fill_rect(c, ex, ey, bw, bh, fill_c); }
                if do_stroke {
                    if el.stroke_dashed {
                        var rp = raster::Path2D { .. };
                        raster::path_rounded_rect(rp, ex as f64, ey as f64, bw as f64, bh as f64, 0.0);
                        raster::stroke_path_styled(c, rp, sw_s, sc_rgb, raster::CAP_BUTT, raster::JOIN_MITER, d_on_s, d_off_s);
                    } else {
                        raster::stroke_rect(c, ex, ey, bw, bh, sw_i, sc_rgb);
                    }
                } else if draw_fill && w >= 300 && el.fill_rgb == 0xFFFFFF && bw >= 12 && bh >= 12 {
                    raster::stroke_rect(c, ex, ey, bw, bh, 1, raster::hex(0xCBD5E1));
                }
            }
        }
        if el.text.len > 0 {
            let left = max(x,ex);
            let top = max(y,ey);
            let right = min(x+w,ex+ew);
            let bottom = min(y+h,ey+eh);
            let bg_ref = if el.kind == pptx::ELEM_TEXT || el.fill_alpha == 0 { bg } else { raster::hex(el.fill_rgb) };
            let dark_bg = ((bg_ref.r as i64) * 3 + (bg_ref.g as i64) * 6 + (bg_ref.b as i64)) < 1150;
            if left < right && top < bottom {
                let sc_w = max(1.0, deck.stage_w);
                let pl = if el.pad_l >= 0 { trunc((el.pad_l as f64) * (w as f64) / sc_w + 0.5) as i64 } else { -1 };
                let pr = if el.pad_r >= 0 { trunc((el.pad_r as f64) * (w as f64) / sc_w + 0.5) as i64 } else { -1 };
                let pt = if el.pad_t >= 0 { trunc((el.pad_t as f64) * (w as f64) / sc_w + 0.5) as i64 } else { -1 };
                let pb = if el.pad_b >= 0 { trunc((el.pad_b as f64) * (w as f64) / sc_w + 0.5) as i64 } else { -1 };
                let pgap = if el.para_gap_px > 0 { trunc((el.para_gap_px as f64) * (w as f64) / sc_w + 0.5) as i64 } else { 0 };
                slide_text(c,el.text[..],deck.text_runs[el.run_start..el.run_end],w,
                    ex,ey,ew,eh,left,top,right,bottom,el.align,dark_bg,el.v_align,pl,pr,pt,pb,el.line_spacing_pct,pgap);
            }
        }
    }
    if deck.slides.len > 1 && w >= 300 && h >= 160 && idx >= 0 {
        let dark_slide = ((bg.r as i64) * 299 + (bg.g as i64) * 587 + (bg.b as i64) * 114) / 1000 < 128;
        let num_c = if dark_slide { raster::rgba(241, 245, 249, 150) } else { raster::rgba(100, 116, 139, 180) };
        let pg_s = str(idx + 1);
        let pg_w = raster::measure_canvas_text(c, pg_s[..], 11);
        raster::draw_text_clipped(c, x + w - pg_w - 14, y + h - 20, pg_s[..], 11, num_c, x, y, x + w - 4, y + h - 2);
    }
}

fn slide_font_px(size: f64, page_width: i64) -> i64 {
    // Scale proportionally against a 1000px stage; allow smaller floor on thumbnails to prevent premature line wrap.
    let floor_px = if page_width < 220 { 4 } else { 6 };
    return clamp(trunc(size * min(page_width,1000) / 1000.0 + 0.5) as i64, floor_px, 144);
}

struct SlideCluster {
    start: i64,
    end: i64,
    width: i64,
    size: i64,
    style: pptx::SlideTextRun,
}

struct SlideLine {
    first: i64,
    end: i64,
    size: i64,
    para_break: bool = false,
}

fn slide_text(c: raster::Canvas&, text: const u8[:], runs: const pptx::SlideTextRun[:], page_width: i64,
    x: i64, y: i64, width: i64, height: i64, left: i64, top: i64, right: i64, bottom: i64, align: i64 = 0, dark_bg: bool = false, v_align: i64 = 1,
    pad_l: i64 = -1, pad_r: i64 = -1, pad_t: i64 = -1, pad_b: i64 = -1, line_spacing_pct: i64 = 120, para_gap_px: i64 = 0) {
    let def_inset = (width*3 + 50)/100;
    let in_l = if pad_l >= 0 { min(pad_l, width / 3) } else { def_inset };
    let in_r = if pad_r >= 0 { min(pad_r, width / 3) } else { def_inset };
    let available = max(1, width - in_l - in_r);
    var offsets: i64[>..] = [];
    grapheme::offsets(text,offsets);
    var glyphs: SlideCluster[>..] = [];
    var lines: SlideLine[>..] = [];
    var style = pptx::SlideTextRun { .. };
    var run = 0;
    var first = 0;
    var advance = 0;
    var largest = 0;
    var prev = 0;
    for end in offsets {
        if end == 0 { continue; }
        while run < runs.len && prev >= runs[run].end { run++; }
        if run < runs.len { style = runs[run]; }
        let base_fs = slide_font_px(style.font_px,page_width);
        let fs = if style.baseline != 0 { max(6, (base_fs * 7 + 5) / 10) } else { base_fs };
        let cluster = text[prev..end];
        let newline = cluster == "\n" || cluster == "\r" || cluster == "\r\n";
        let dx = if newline { 0 } else { raster::measure_canvas_text(c,cluster,fs) };
        if newline || (advance > 0 && advance + dx > available) {
            lines.push(SlideLine { first: first, end: glyphs.len, size: if largest > 0 { largest } else { fs }, para_break: newline });
            first = glyphs.len;
            advance = 0;
            largest = 0;
        }
        if !newline {
            glyphs.push(SlideCluster { start: prev, end: end, width: dx, size: fs, style: style });
            advance += dx;
            largest = max(largest,fs);
        }
        prev = end;
    }
    if first < glyphs.len { lines.push(SlideLine { first: first, end: glyphs.len, size: largest }); }
    let ls_pct = clamp(line_spacing_pct, 90, 250);
    var total = 0;
    for line in lines {
        total += max(line.size + 1, (line.size * ls_pct + 50) / 100);
        if line.para_break { total += para_gap_px; }
    }
    let v_pad_t = if pad_t >= 0 { min(pad_t, height / 3) } else { max(2, def_inset / 2) };
    let v_pad_b = if pad_b >= 0 { min(pad_b, height / 3) } else { max(2, def_inset / 2) };
    var ty = if v_align == 0 { y + v_pad_t }
             else if v_align == 2 { y + max(v_pad_t, height - total - v_pad_b) }
             else { y + v_pad_t + max(0, (height - v_pad_t - v_pad_b - total) / 2) };
    for line in lines {
        if ty >= bottom { break; }
        var line_w = 0;
        for k in line.first..line.end { line_w += glyphs[k].width; }
        var tx = x + in_l;
        if align == 1 { tx = x + in_l + max(0, (available - line_w) / 2); }
        else if align == 2 { tx = x + in_l + max(0, available - line_w); }
        var i = line.first;
        while i < line.end && tx < right {
            let g = glyphs[i];
            let base_ink = raster::hex(g.style.rgb);
            let ink = if dark_bg && ((base_ink.r as i64) * 3 + (base_ink.g as i64) * 6 + (base_ink.b as i64)) < 640 {
                raster::rgb(248, 250, 252)
            } else { base_ink };
            let y_off = if g.style.baseline > 0 { -(line.size / 3) }
                        else if g.style.baseline < 0 { line.size / 5 }
                        else { 0 };
            let gy = ty + line.size - g.size + y_off;
            raster::draw_text_clipped(c,tx,gy,text[g.start..g.end],g.size,
                ink,left,top,right,bottom,g.style.bold,g.style.italic);
            if g.style.underline && g.width > 0 && ty + line.size + 1 < bottom {
                raster::fill_rect(c, tx, ty + line.size + 1, min(g.width, max(0, right - tx)), 1, ink);
            }
            if g.style.strike && g.width > 0 && ty + line.size - g.size / 2 < bottom {
                raster::fill_rect(c, tx, ty + line.size - g.size / 2, min(g.width, max(0, right - tx)), 1, ink);
            }
            tx += g.width;
            i++;
        }
        ty += max(line.size + 1, (line.size * ls_pct + 50) / 100);
        if line.para_break { ty += para_gap_px; }
    }
}

struct SlideGeometry {
    gutter: i64,
    left: i64,
    outline: i64,
    width: i64,
    top: i64,
    page_width: i64,
    page_height: i64,
    notes_left: i64,
    notes_top: i64,
    notes_width: i64,
    notes_height: i64,
    notes_visible: bool,
}

fn slide_rail_toggle_hit(rail_w: i64, status_y: i64, workspace_y: i64, x: i64, y: i64) -> i64 {
    if rail_w <= 0 || status_y - workspace_y < 140 { return -1; }
    let ty = status_y - 28;
    if y < ty || y >= status_y - 2 || x < 8 || x >= rail_w - 9 { return -1; }
    let mid = rail_w / 2;
    return if x < mid { PRES_RAIL_THUMBS } else { PRES_RAIL_OUTLINE };
}

fn slide_notes_compact(spec: PresentationSurfaceSpec, deck: const pptx::PresentationDeck&) -> bool {
    let active = deck.active_slide;
    let has_notes = active >= 0 && active < deck.slides.len && deck.slides[active].notes.len > 0;
    return !spec.notes_focused && !has_notes;
}

// Active page, outline and notes share a logical coordinate system. Keep
// hit testing independent of the pixel density of the attached canvas.
fn slide_geometry(spec: PresentationSurfaceSpec, deck: const pptx::PresentationDeck&) -> SlideGeometry {
    let lo = office_layout(spec.width,spec.height,spec.ribbon_collapsed,kgpui_theme::SURFACE_PRESENTATION);
    let rail = slide_rail_width(spec.width);
    let gutter = if spec.width > 1120 { 28 } else if rail > 0 { 22 } else { 14 };
    // WPS-aligned single left rail (Slides/Outline toggle) reclaims 180px for the 16:9 stage.
    let outline = 0;
    let left = rail + gutter;
    let visible = spec.show_notes && lo.workspace.h > 260 && deck.view_mode != pptx::VIEW_SORTER;
    let compact_notes = slide_notes_compact(spec, deck);
    let available = max(1,lo.workspace.h - (if visible { if compact_notes { 112 } else { 177 } } else { 74 }));
    let width = max(1,spec.width - gutter - left - outline);
    let aspect = if deck.stage_h > 0 && deck.stage_w > 0 { clamp(deck.stage_w / deck.stage_h,0.1,10.0) } else { 16.0/9.0 };
    let cw = max(1,min(width,min(trunc(available * aspect + 0.5) as i64,(960 * spec.zoom_pct) / 100)));
    let page_h = cw / aspect;
    // The editor stacks a footer (22px) between two 13px gaps. In the
    // notes panel the 9px title inherits line-height 1.6. Round absolute
    // edges together so the fractional line does not shift the shadow.
    let footer_h = 13+22+13;
    let notes_h = if compact_notes { 28.0 } else { 2+8+9*1.6+5+44+10 };
    let notes_w = max(1,min(1050,spec.width-gutter-left));
    let nx = left+max(0,(spec.width-gutter-left-notes_w)/2);
    var ch = max(1,trunc(page_h+0.5) as i64);
    var y = lo.workspace.y+26+(available-ch)/2;
    var ny = 0;
    var nh = 0;
    if visible {
        let top_pad = if rail == 0 { 50 } else { 20 };
        let bottom_pad = if rail == 0 { 12 } else { 14 };
        if compact_notes {
            ny = lo.status_bar.y - 36;
            nh = 28;
            let stage_room = max(1.0, (ny - lo.workspace.y - top_pad - footer_h) - page_h);
            let top = lo.workspace.y + top_pad + stage_room / 2.0;
            y = max(lo.workspace.y + 18, trunc(top + 0.5) as i64);
            ch = max(1, (trunc(top + page_h + 0.5) as i64) - y);
        } else {
            let room = lo.workspace.h-top_pad-bottom_pad-page_h-footer_h-notes_h;
            let top = lo.workspace.y+top_pad + (if rail == 0 { room } else { room/2.0 });
            let notes_y = top+page_h+footer_h;
            y = max(lo.workspace.y+18,trunc(top+0.5) as i64);
            ch = max(1,(trunc(top+page_h+0.5) as i64)-y);
            ny = trunc(notes_y+0.5) as i64;
            nh = (trunc(notes_y+notes_h+0.5) as i64)-ny;
        }
    }
    return SlideGeometry { gutter: gutter, left: left, outline: outline, width: width, top: y,
        page_width: cw, page_height: ch, notes_left: nx, notes_width: notes_w,
        notes_top: ny, notes_height: nh, notes_visible: visible };
}

fn notes_hit(spec: PresentationSurfaceSpec, deck: const pptx::PresentationDeck&, x: i64, y: i64) -> bool {
    let g = slide_geometry(spec,deck);
    return g.notes_visible && x >= g.notes_left && x < g.notes_left+g.notes_width &&
           y >= g.notes_top && y < g.notes_top+g.notes_height;
}

fn slide_panel(c: raster::Canvas&, x: i64, y: i64, w: i64, h: i64, radius: i64,
               line: raster::Rgba, background: raster::Rgba) {
    raster::fill_rounded_rect(c,x,y,w,h,radius,line);
    if w > 2 && h > 2 { raster::fill_rounded_rect(c,x+1,y+1,w-2,h-2,radius-1,background); }
}

fn draw_notes(c: raster::Canvas&, txt: const u8[:], g: SlideGeometry, spec: PresentationSurfaceSpec, pal: kgpui_theme::Palette) {
    let left = g.notes_left+11;
    let top = g.notes_top + 33;
    let right = g.notes_left+g.notes_width-11;
    if txt.len == 0 && !spec.notes_focused {
        raster::draw_text_clipped(c,left,top,if spec.english { "Add speaker notes" } else { "添加演讲者备注" },10,pal.muted,
            left,top,right,top+18);
        return;
    }
    var ends: i64[>..] = [];
    grapheme::offsets(txt,ends);
    var lines: i64[>..] = [];
    lines.push(0);
    var size = 0;
    var prev = 0;
    for end in ends {
        if end == 0 { continue; }
        let cluster = txt[prev..end];
        if cluster == "\n" {
            lines.push(end);
            size = 0;
        } else {
            let advance = raster::measure_canvas_text(c,cluster,12);
            if size > 0 && size+advance >= right-left {
                lines.push(prev);
                size = 0;
            }
            size += advance;
        }
        prev = end;
    }
    let first = if spec.notes_focused { max(0,lines.len-3) } else { 0 };
    let visible = if g.notes_height > 120 { max(3,(g.notes_height-38)/15) } else { 3 };
    for i in min(visible,lines.len-first) {
        let start = lines[first+i];
        var end = if first+i+1 == lines.len { txt.len } else { lines[first+i+1] };
        if end > start && txt[end-1] == '\n' { end--; }
        raster::draw_text_clipped(c,left,top+i*15,txt[start..end],12,pal.ink,left,top,right,top+visible*15+1);
    }
    if spec.notes_focused { raster::fill_rect(c,min(right,left+size),top+15*(lines.len-first-1),1,14,pal.accent); }
}

fn slide_stage_rect(spec: PresentationSurfaceSpec, deck: const pptx::PresentationDeck&) -> i64, i64, i64, i64 {
    let g = slide_geometry(spec, deck);
    let slide_x = g.left + g.outline + (g.width - g.page_width) / 2;
    return slide_x, g.top, g.page_width, g.page_height;
}

fn slide_element_screen_rect(sx: i64, sy: i64, sw: i64, sh: i64, deck: const pptx::PresentationDeck&, idx: i64) -> i64, i64, i64, i64 {
    let el = deck.elements[idx];
    let ex = sx + trunc((el.x * sw) / deck.stage_w) as i64;
    let ey = sy + trunc((el.y * sh) / deck.stage_h) as i64;
    let ew = max(12, trunc((el.w * sw) / deck.stage_w) as i64);
    let eh = max(12, trunc((el.h * sh) / deck.stage_h) as i64);
    return ex, ey, ew, eh;
}

fn slide_stage_element_hit(spec: PresentationSurfaceSpec, deck: const pptx::PresentationDeck&, x: i64, y: i64) -> i64 {
    if deck.stage_w <= 0 || deck.stage_h <= 0 { return -1; }
    let sx, sy, sw, sh = slide_stage_rect(spec, deck);
    if x < sx || x >= sx + sw || y < sy || y >= sy + sh { return -1; }
    var hit = -1;
    for el, idx in deck.elements {
        if el.slide_index != deck.active_slide { continue; }
        let ex, ey, ew, eh = slide_element_screen_rect(sx, sy, sw, sh, deck, idx);
        if x >= ex - 4 && x < ex + ew + 4 && y >= ey - 4 && y < ey + eh + 4 { hit = idx; }
    }
    return hit;
}

// Returns 0..7 for 8-point resize handles (NW,N,NE,E,SE,S,SW,W), 8 for body move, -1 for miss.
fn slide_handle_hit(spec: PresentationSurfaceSpec, deck: const pptx::PresentationDeck&, el_idx: i64, x: i64, y: i64) -> i64 {
    if el_idx < 0 || el_idx >= deck.elements.len || deck.stage_w <= 0 || deck.stage_h <= 0 { return -1; }
    if deck.elements[el_idx].slide_index != deck.active_slide { return -1; }
    let sx, sy, sw, sh = slide_stage_rect(spec, deck);
    let ex, ey, ew, eh = slide_element_screen_rect(sx, sy, sw, sh, deck, el_idx);
    let hx: i64[8] = [ex, ex + ew / 2, ex + ew, ex + ew, ex + ew, ex + ew / 2, ex, ex];
    let hy: i64[8] = [ey, ey, ey, ey + eh / 2, ey + eh, ey + eh, ey + eh, ey + eh / 2];
    for i in 8 {
        if abs(x - hx[i]) <= 6 && abs(y - hy[i]) <= 6 { return i; }
    }
    if x >= ex && x < ex + ew && y >= ey && y < ey + eh { return 8; }
    return -1;
}

fn draw_snap_guide(c: raster::Canvas&, x0: i64, y0: i64, x1: i64, y1: i64) {
    var gp = raster::Path2D { .. };
    raster::path_move_to(gp, x0 as f64, y0 as f64);
    raster::path_line_to(gp, x1 as f64, y1 as f64);
    raster::stroke_path_styled(c, gp, 1.0, raster::rgba(210, 71, 38, 170), raster::CAP_BUTT, raster::JOIN_MITER, 4.0, 3.0);
}

fn draw_element_handles(c: raster::Canvas&, sx: i64, sy: i64, sw: i64, sh: i64,
                        deck: const pptx::PresentationDeck&, el_idx: i64, pal: kgpui_theme::Palette) {
    if el_idx < 0 || el_idx >= deck.elements.len { return; }
    if deck.elements[el_idx].slide_index != deck.active_slide { return; }
    let ex, ey, ew, eh = slide_element_screen_rect(sx, sy, sw, sh, deck, el_idx);
    raster::stroke_rect(c, ex - 1, ey - 1, ew + 2, eh + 2, 1, pal.accent);
    // Smart Alignment Snap Guides (dashed crimson lines vs stage center & sibling elements).
    let cx = ex + ew / 2;
    let cy = ey + eh / 2;
    let stage_cx = sx + sw / 2;
    let stage_cy = sy + sh / 2;
    if abs(cx - stage_cx) <= 4 { draw_snap_guide(c, stage_cx, sy, stage_cx, sy + sh); }
    if abs(cy - stage_cy) <= 4 { draw_snap_guide(c, sx, stage_cy, sx + sw, stage_cy); }
    for oi in deck.elements.len {
        if oi == el_idx || deck.elements[oi].slide_index != deck.active_slide { continue; }
        let ox, oy, ow, oh = slide_element_screen_rect(sx, sy, sw, sh, deck, oi);
        let ocx = ox + ow / 2;
        let ocy = oy + oh / 2;
        if abs(ex - ox) <= 3 { draw_snap_guide(c, ox, min(ey, oy), ox, max(ey + eh, oy + oh)); }
        else if abs(cx - ocx) <= 3 { draw_snap_guide(c, ocx, min(ey, oy), ocx, max(ey + eh, oy + oh)); }
        if abs(ey - oy) <= 3 { draw_snap_guide(c, min(ex, ox), oy, max(ex + ew, ox + ow), oy); }
        else if abs(cy - ocy) <= 3 { draw_snap_guide(c, min(ex, ox), ocy, max(ex + ew, ox + ow), ocy); }
    }
    // Top rotation handle (stem + circular grip 16px above top-center)
    if ey > sy + 18 {
        raster::fill_rect(c, ex + ew / 2, ey - 14, 1, 14, pal.accent);
        raster::fill_rounded_rect(c, ex + ew / 2 - 4, ey - 20, 9, 9, 4, raster::rgb(255, 255, 255));
        raster::stroke_rounded_rect(c, ex + ew / 2 - 4, ey - 20, 9, 9, 4, 1, pal.accent);
    }
    // WPS-style anti-aliased circular 8-point resize handles
    let hx: i64[8] = [ex, ex + ew / 2, ex + ew, ex + ew, ex + ew, ex + ew / 2, ex, ex];
    let hy: i64[8] = [ey, ey, ey, ey + eh / 2, ey + eh, ey + eh, ey + eh, ey + eh / 2];
    for i in 8 {
        raster::fill_rounded_rect(c, hx[i] - 4, hy[i] - 4, 9, 9, 4, raster::rgb(255, 255, 255));
        raster::stroke_rounded_rect(c, hx[i] - 4, hy[i] - 4, 9, 9, 4, 1, pal.accent);
    }
}

fn render_presentation_surface(c: raster::Canvas&, spec: PresentationSurfaceSpec, deck: const pptx::PresentationDeck&) -> bool {
    let pal = kgpui_theme::palette(spec.theme_mode, kgpui_theme::SURFACE_PRESENTATION);
    if deck.stage_w <= 0 || deck.stage_h <= 0 { return false; }
    let active = deck.active_slide;
    // Full-screen WPS Slideshow playback mode (VIEW_SLIDESHOW).
    if deck.view_mode == pptx::VIEW_SLIDESHOW || deck.view_mode == pptx::VIEW_PRESENTER {
        if !raster::init(c, spec.width, spec.height, raster::rgb(12, 14, 18)) { return false; }
        let aspect = clamp(deck.stage_w / deck.stage_h, 0.1, 10.0);
        let presenter = deck.view_mode == pptx::VIEW_PRESENTER;
        let stage = if presenter { spec.width * 2 / 3 } else { spec.width };
        var sw = stage;
        var sh = max(1, trunc(sw / aspect + 0.5) as i64);
        if sh > spec.height {
            sh = spec.height;
            sw = max(1, trunc(sh * aspect + 0.5) as i64);
        }
        let sx = (stage - sw) / 2;
        let sy = (spec.height - sh) / 2;
        let progress = clamp(deck.play_progress,0,100);
        let effect = if active >= 0 && active < deck.slides.len { deck.slides[active].transition } else { pptx::TRANS_NONE };
        let dx = if effect == pptx::TRANS_PUSH { sw * (100-progress) / 100 } else { 0 };
        if effect == pptx::TRANS_ZOOM && progress < 100 {
            let z_pct = max(20, progress);
            let zw = max(16, (sw * z_pct) / 100);
            let zh = max(12, (sh * z_pct) / 100);
            slide_card(c, deck, active, sx + (sw - zw) / 2, sy + (sh - zh) / 2, zw, zh, pal);
        } else {
            slide_card(c, deck, active, sx+dx, sy, sw, sh, pal);
            if effect == pptx::TRANS_WIPE && progress < 100 {
                let reveal_w = (sw * progress) / 100;
                if reveal_w < sw {
                    raster::fill_rect(c, sx + reveal_w, sy, sw - reveal_w, sh, raster::rgb(12, 14, 18));
                }
            } else if effect == pptx::TRANS_FADE && progress < 100 {
                raster::fill_rect(c,sx,sy,sw,sh,raster::rgba(0,0,0,((100-progress)*255/100) as u8));
            }
        }
        if presenter && active >= 0 && active < deck.slides.len {
            let w = spec.width-stage;
            raster::fill_rect(c,stage,0,w,spec.height,pal.panel);
            raster::fill_rect(c,stage,0,1,spec.height,pal.line);
            let pw = min(w-24,max(1,trunc((spec.height/3)*aspect) as i64));
            let ph = min(spec.height/3,max(1,trunc(pw/aspect) as i64));
            if active+1 < deck.slides.len {
                raster::draw_text(c,stage+12,14,if spec.english { "Next" } else { "下一页" },13,pal.ink);
                raster::box_shadow_clipped(c,stage+12,40,pw,ph,0,4,12,raster::rgba(15,23,42,36),stage,0,spec.width,spec.height);
                slide_card(c,deck,active+1,stage+12,40,pw,ph,pal);
                raster::stroke_rect(c,stage+11,39,pw+2,ph+2,1,pal.line_strong);
            } else {
                raster::draw_text(c,stage+12,14,if spec.english { "Last slide" } else { "最后一页" },13,pal.ink);
            }
            raster::draw_text(c,stage+12,ph+58,if spec.english { "Notes" } else { "演讲者备注" },13,pal.accent);
            let g = SlideGeometry { notes_left: stage, notes_top: ph+52, notes_width: w, notes_height: spec.height-ph-52, .. };
            draw_notes(c,deck.slides[active].notes[..],g,spec,pal);
            // Presenter slide progress indicator along bottom edge
            let prog_w = max(4, (w * (active + 1)) / max(1, deck.slides.len));
            raster::fill_rect(c, stage, spec.height - 3, w, 3, pal.line);
            raster::fill_rect(c, stage, spec.height - 3, prog_w, 3, pal.accent);
        }
        // Translucent bottom-left floating slideshow control bar
        let pill_w = 216;
        let pill_h = 30;
        let px = 18;
        let py = max(8, spec.height - 44);
        raster::fill_rounded_rect(c, px, py, pill_w, pill_h, 15, raster::rgba(20, 24, 32, 190));
        raster::stroke_rounded_rect(c, px, py, pill_w, pill_h, 15, 1, raster::rgba(255, 255, 255, 42));

        let info = str("◀   ", min(active + 1, deck.slides.len), " / ", deck.slides.len,
                       if spec.english { "   ▶   Esc Exit" } else { "   ▶   Esc 退出" });
        raster::button_text(c,px,py,pill_w,pill_h,info[..],12,raster::rgb(241,245,249));
        return true;
    }
    let lo = office_layout(spec.width, spec.height, spec.ribbon_collapsed, kgpui_theme::SURFACE_PRESENTATION);
    if !raster::init(c, spec.width, spec.height, if pal.dark { raster::hex(0x1A1C24) } else { raster::hex(0xEBEBEC) }) { return false; }
    let wy = lo.workspace.y;
    let wh = lo.workspace.h;
    let sy = lo.status_bar.y;
    let active = deck.active_slide;
    let label = str(if spec.english { "Slide " } else { "幻灯片 " }, min(active + 1, deck.slides.len), " / ", deck.slides.len);
    if deck.view_mode == pptx::VIEW_SORTER {
        let grid = slide_sorter(spec.width,spec.height,spec.ribbon_collapsed,spec.zoom_pct,deck.slides.len,spec.first_slide);
        draw_slide_sorter(c,grid,deck,spec.drop_slot,pal);
    } else {
        let rows = slide_rail(spec.width,spec.height,spec.ribbon_collapsed,deck.slides.len,spec.first_slide);
        let rail = rows.width;
        if rail > 0 {
            let rail_bg = if pal.dark { raster::hex(0x1B1D25) } else { raster::hex(0xF9F9F9) };
            raster::fill_rect(c, 0, wy, rail - 1, wh, rail_bg);
            raster::fill_rect(c, rail-1, wy, 1, wh, pal.line);
            let inset = rows.inset;
            let outer = rail-inset*2-1;
            let rail_bottom = if sy - wy >= 140 { sy - 30 } else { sy };
            if spec.rail_mode == PRES_RAIL_OUTLINE {
                var oy = wy + 12;
                for si in rows.start..deck.slides.len {
                    if oy + 26 > rail_bottom { break; }
                    let is_act = si == active;
                    if is_act {
                        raster::fill_rounded_rect(c, inset, oy - 3, outer - 8, 22, 5, pal.panel_strong);
                        raster::fill_rect(c, inset, oy - 1, 3, 18, pal.accent);
                    }
                    let num = str(si + 1);
                    raster::draw_text(c, inset + 8, oy + 1, num[..], 11, if is_act { pal.accent } else { pal.muted });
                    var shown_title = false;
                    for el in deck.elements {
                        if el.slide_index != si { continue; }
                        if !shown_title && el.text.len > 0 {
                            raster::draw_text_clipped(c, inset + 26, oy + 1, el.text[..], 11,
                                if is_act { pal.ink } else { pal.body }, inset + 24, oy - 2, rail - 14, oy + 18, is_act, false);
                            shown_title = true;
                            oy += 24;
                        } else if oy + 18 <= rail_bottom {
                            let tag = if el.kind == pptx::ELEM_IMAGE { "IMG" } else if el.kind == pptx::ELEM_TABLE { "TBL" } else { "TXT" };
                            raster::draw_text(c, inset + 26, oy, tag, 9, pal.muted);
                            let snippet = if el.text.len > 0 { el.text[..] } else if el.kind == pptx::ELEM_IMAGE {
                                if spec.english { "Image" } else { "图片" }
                            } else { "" };
                            raster::draw_text_clipped(c, inset + 52, oy - 1, snippet, 10, pal.body, inset + 50, oy - 2, rail - 14, oy + 15);
                            oy += 18;
                        }
                    }
                    if !shown_title {
                        let fallback = str(if spec.english { "Slide " } else { "幻灯片 " }, si + 1);
                        raster::draw_text_clipped(c, inset + 26, oy + 1, fallback[..], 11, pal.muted, inset + 24, oy - 2, rail - 14, oy + 18);
                        oy += 24;
                    }
                    oy += 4;
                }
            } else {
                let ax = inset+30;
                let tw = if rail == 160 { 110 } else { 128 };
                let th = (tw+2)*9/16-2;
                var ty = rows.top;
                for n in (rows.end-rows.start) {
                    let si = rows.start+n;
                    if si == active {
                        raster::fill_rounded_rect(c,inset,ty,outer,rows.stride-2,8,pal.panel_strong);
                    }
                    ribbon_caption(c,inset+15,ty+12,str(si+1),12,if si == active { pal.accent } else { pal.muted });
                    raster::box_shadow_clipped(c,ax,ty+10,tw+2,th+2,0,3,9,raster::rgba(25,31,45,24),0,wy,rail-1,rail_bottom);
                    if si == active {
                        raster::fill_rounded_rect(c,ax-2,ty+8,tw+6,th+6,4,pal.accent);
                    } else {
                        raster::fill_rounded_rect(c,ax,ty+10,tw+2,th+2,3,pal.line);
                    }
                    slide_card(c,deck,si,ax+1,ty+11,tw,th,pal);
                    ty += rows.stride;
                }
                if spec.drop_slot >= rows.start && spec.drop_slot <= rows.end {
                    let line = min(rail_bottom-3,rows.top+(spec.drop_slot-rows.start)*rows.stride-2);
                    raster::fill_rect(c,inset,line,outer,3,pal.accent);
                }
                if rows.add_top >= 0 && rows.add_top + 34 <= rail_bottom {
                    raster::fill_rounded_rect(c,inset+26,rows.add_top,outer-31,34,6,pal.panel);
                    raster::stroke_rounded_rect(c,inset+26,rows.add_top,outer-31,34,6,1,pal.line_strong);
                    raster::button_text(c,inset+26,rows.add_top,outer-31,34,if spec.english { "+ New Slide" } else { "+  添加幻灯片" },10,pal.muted);
                }
            }
            if deck.slides.len > max(1, rows.end - rows.start) {
                draw_v_scrollbar(c, rail - 11, wy + 6, max(0, rail_bottom - wy - 10), max(1, rows.end - rows.start), deck.slides.len, rows.start, pal);
            }
            if sy - wy >= 140 {
                let py = sy - 28;
                let pw = rail - 16;
                let hw = pw / 2;
                raster::fill_rect(c, 0, py - 2, rail - 1, 30, rail_bg);
                raster::fill_rect(c, 0, py - 2, rail - 1, 1, pal.line);
                raster::fill_rounded_rect(c, 8, py + 1, pw, 22, 6, pal.panel_soft);
                let act_x = if spec.rail_mode == PRES_RAIL_OUTLINE { 8 + hw } else { 8 };
                raster::fill_rounded_rect(c, act_x + 1, py + 2, hw - 2, 20, 5, pal.panel);
                raster::stroke_rounded_rect(c, act_x + 1, py + 2, hw - 2, 20, 5, 1, pal.line);
                let t1 = if spec.english { "Slides" } else { "幻灯片" };
                let t2 = if spec.english { "Outline" } else { "大纲" };
                let c1 = if spec.rail_mode == PRES_RAIL_THUMBS { pal.accent } else { pal.muted };
                let c2 = if spec.rail_mode == PRES_RAIL_OUTLINE { pal.accent } else { pal.muted };
                raster::button_text(c, 8, py+1, hw, 22, t1, 11, c1);
                raster::button_text(c, 8+hw, py+1, hw, 22, t2, 11, c2);
            }
        }
        let g = slide_geometry(spec,deck);
        let left = g.left;
        let outline = g.outline;
        let x = left + outline;
        let width = g.width;
        let cw = g.page_width;
        let ch = g.page_height;
        let y = g.top;
        let notes = g.notes_visible;
        if rail == 0 {
            raster::fill_rounded_rect(c,8,wy+8,74,32,8,pal.line_strong);
            raster::fill_rounded_rect(c,9,wy+9,72,30,7,pal.panel);
            raster::stroke_rect(c,19,wy+22,12,9,1,pal.ink);
            raster::fill_rect(c,19,wy+19,12,1,pal.ink);
            raster::fill_rect(c,21,wy+16,8,1,pal.ink);
            let selected = str(if spec.english { "Slide " } else { "幻灯片 " },min(active+1,deck.slides.len));
            raster::button_text(c,34,wy+8,46,32,selected[..],10,pal.ink);
        }
        if outline > 0 {
            slide_panel(c,left,y,outline-12,ch,6,pal.line,pal.panel);
            var oy = y + 15;
            for el in deck.elements {
                if el.slide_index != active || el.text.len == 0 { continue; }
                if oy + 16 > y + ch { break; }
                raster::draw_text(c, left + 12, oy, "TEXT", 9, pal.muted);
                raster::draw_text_clipped(c, left + 42, oy, el.text[..], 11, pal.ink, left, oy, x - 16, oy + 18);
                oy += 26;
            }
        }
        let slide_x = x + (width - cw) / 2;
        raster::draw_text(c,left,y+ch+13,label[..],9,pal.muted);
        if y+ch+34 < sy && spec.width-left > 228 {
            var objects = 0;
            for el in deck.elements { if el.slide_index == active { objects++; } }
            let dimensions = str(slide_inches(deck.stage_w)[..]," × ",slide_inches(deck.stage_h)[..]);
            let tx = spec.width-g.gutter-raster::measure_canvas_text(c,dimensions[..],9);
            let amount = str(objects);
            let ow = 28+raster::measure_canvas_text(c,amount[..],11);
            let ox = tx-ow-9;
            if ox > left+raster::measure_canvas_text(c,label[..],10)+8 {
                raster::draw_text(c,tx,y+ch+15,dimensions[..],9,pal.muted);
                raster::fill_rounded_rect(c,ox,y+ch+13,ow,22,5,pal.line);
                raster::fill_rounded_rect(c,ox+1,y+ch+14,ow-2,20,4,pal.panel);
                raster::button_text(c,ox+19,y+ch+13,ow-19,22,amount[..],11,pal.muted);
                let mid = y+ch+23;
                for shift in 3 {
                    raster::draw_line(c,ox+7,mid+shift*2-1,ox+12,mid+shift*2+1,pal.muted);
                    raster::draw_line(c,ox+12,mid+shift*2+1,ox+17,mid+shift*2-1,pal.muted);
                }
                raster::draw_line(c,ox+7,mid-1,ox+12,mid-4,pal.muted);
                raster::draw_line(c,ox+12,mid-4,ox+17,mid-1,pal.muted);
            }
        }
        if notes {
            let ny = g.notes_top;
            let compact_notes = slide_notes_compact(spec, deck);
            raster::box_shadow_clipped(c, g.notes_left, ny, g.notes_width, g.notes_height, 0, 5, 18,
                raster::rgba(23, 28, 42, 15), rail, wy, spec.width, sy);
            slide_panel(c,g.notes_left,ny,g.notes_width,g.notes_height,8,
                if spec.notes_focused { pal.accent } else { pal.line },pal.panel);
            if compact_notes {
                let prompt = if spec.english { "Click to add speaker notes" } else { "点击添加演讲者备注" };
                raster::draw_text(c, g.notes_left + 12, ny + 7, prompt, 11, pal.muted);
            } else {
                raster::draw_text(c, g.notes_left + 11, ny + 9, if spec.english { "Speaker Notes" } else { "演讲者备注" }, 9, pal.muted);
                if active >= 0 && active < deck.slides.len {
                    draw_notes(c,deck.slides[active].notes[..],g,spec,pal);
                }
            }
        }
        // The positioned canvas casts across the outline and the top edge of the notes.
        raster::box_shadow_clipped(c, slide_x, y, cw, ch, 0, 18, 46,
            raster::rgba(23, 28, 42, 46), rail, wy, spec.width, sy);
        slide_card(c, deck, active, slide_x, y, cw, ch, pal);
        if spec.selected_element >= 0 {
            draw_element_handles(c, slide_x, y, cw, ch, deck, spec.selected_element, pal);
        }
    }
    let editable = spec.local && deck.slides.len > 0;
    let removable = editable && deck.slides.len > 1;
    let enabled: bool[8] = [spec.can_undo,spec.can_redo,true,editable,removable,editable,removable,editable && spec.has_copy];
    draw_office_ribbon(c,spec.width,kgpui_theme::SURFACE_PRESENTATION,spec.theme_mode,spec.ribbon_collapsed,spec.english,enabled,0,0,0,0,spec.ribbon_tab);
    if !spec.ribbon_collapsed && spec.ribbon_tab != SLIDE_TAB_HOME {
        draw_slide_tab_tools(c, spec.width, pal, spec.english, spec.ribbon_tab);
    }
    raster::fill_rect(c,0,sy,spec.width,lo.status_bar.h,pal.panel);
    raster::fill_rect(c,0,sy,spec.width,1,pal.line);
    let normal = slide_mode_center(spec.width);
    let sorter = deck.view_mode == pptx::VIEW_SORTER;
    let left_label = if spec.width <= 640 { 8 } else { 12 };
    raster::draw_text_clipped(c,left_label,sy+6,label[..],12,pal.muted,left_label,sy,normal-16,spec.height);
    let tx = left_label+raster::measure_canvas_text(c,label[..],12)+14;
    let noted = active >= 0 && active < deck.slides.len && deck.slides[active].notes.len > 0;
    let notes = if spec.english { if noted { "Speaker notes added" } else { "No speaker notes" } }
                else { if noted { "已添加演讲者备注" } else { "无演讲者备注" } };
    var next = tx;
    let nw = raster::measure_canvas_text(c,notes,12);
    if spec.width > 640 && tx+nw+16 < normal {
        raster::draw_text(c,tx,sy+6,notes,12,pal.muted);
        next += nw+14;
    }
    if spec.dirty {
        let pending = if spec.english { "Unsaved changes" } else { "未保存" };
        if next+raster::measure_canvas_text(c,pending,12)+16 < normal {
            raster::draw_text(c,next,sy+6,pending,12,pal.muted);
        } else { raster::fill_rounded_rect(c,normal-24,sy+11,6,6,3,pal.accent); }
    }
    let selected = if sorter { normal+27 } else { normal };
    raster::fill_rounded_rect(c,selected-12,sy+3,24,22,4,pal.panel_strong);
    let color = if sorter { pal.muted } else { pal.ink };
    raster::stroke_rect(c,normal-6,sy+9,12,10,1,color);
    raster::fill_rect(c,normal-5,sy+12,10,1,color);
    raster::fill_rect(c,normal-2,sy+12,1,6,color);
    let grid_color = if sorter { pal.ink } else { pal.muted };
    raster::stroke_rect(c,normal+22,sy+9,11,11,1,grid_color);
    raster::fill_rect(c,normal+27,sy+9,1,11,grid_color);
    raster::fill_rect(c,normal+22,sy+14,11,1,grid_color);
    draw_status_zoom(c,spec.width,sy,spec.zoom_pct,pal,pal.accent,spec.width <= 640);
    return true;
}

// The slide importer converts EMU to 96-dpi logical units.
fn slide_inches(units: f64) -> u8[>..] {
    let hundredths = trunc(units*100.0/96.0+0.5) as i64;
    return str(hundredths/100,".",if hundredths%100 < 10 { "0" } else { "" },hundredths%100);
}
