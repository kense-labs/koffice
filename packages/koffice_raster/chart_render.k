// Pure-K Office Chart Renderer (Bar/Column, Line, Pie) for Spreadsheets & Presentations.
// Layer 0 Pure: renders directly onto raster::Canvas via vector_paths.k.
namespace raster;
import std;
import math;
import .canvas;
import .vector_paths;
import .text_raster;

const CHART_BAR: i64 = 0;
const CHART_LINE: i64 = 1;
const CHART_PIE: i64 = 2;
const CHART_STACKED_BAR: i64 = 3;
const CHART_AREA: i64 = 4;
const CHART_SCATTER: i64 = 5;
const CHART_DONUT: i64 = 6;
const CHART_COMBO: i64 = 7;
const CHART_RADAR: i64 = 8;
const CHART_WATERFALL: i64 = 9;

struct SeriesSlice {
    start: i64 = 0,
    len: i64 = 0,
    color: Rgba = Rgba { r: 37, g: 99, b: 235, a: 255 },
}

root struct ChartSpec {
    kind: i64 = CHART_BAR,
    x: i64 = 0,
    y: i64 = 0,
    width: i64 = 400,
    height: i64 = 260,
    y_max: f64 = 0.0,
    grid_steps: i64 = 4,
    bg: Rgba = Rgba { r: 255, g: 255, b: 255, a: 255 },
    border: Rgba = Rgba { r: 203, g: 213, b: 225, a: 255 },
    grid: Rgba = Rgba { r: 226, g: 232, b: 240, a: 255 },
    axis: Rgba = Rgba { r: 100, g: 116, b: 139, a: 255 },
    show_values: bool = false,
    values: f64[>..] = [],
    series: SeriesSlice[>..] = [],
}

// Provably safe nice-axis multiplier for WPS/Excel rounded chart ceilings.
fn nice_axis_step_mult(rem_tenths: i64) -> i64
    requires valid: rem_tenths >= 1 && rem_tenths <= 100
    ensures bounded: result >= 10 && result <= 100
    ensures at_least: result >= rem_tenths
{
    if rem_tenths <= 10 { return 10; }
    if rem_tenths <= 12 { return 12; }
    if rem_tenths <= 15 { return 15; }
    if rem_tenths <= 18 { return 18; }
    if rem_tenths <= 20 { return 20; }
    if rem_tenths <= 25 { return 25; }
    if rem_tenths <= 30 { return 30; }
    if rem_tenths <= 40 { return 40; }
    if rem_tenths <= 50 { return 50; }
    if rem_tenths <= 60 { return 60; }
    if rem_tenths <= 80 { return 80; }
    return 100;
}

// Compute a clean WPS/Excel rounded chart ceiling and nice interval count (4, 5, or 6).
fn nice_chart_scale(raw_max: f64) -> f64, i64 {
    if !is_finite(raw_max) || raw_max <= 0.0 { return 1.0, 4; }
    var mag: f64 = 1.0;
    var tmp = raw_max;
    while tmp >= 10.0 && mag < 1.0e12 { tmp /= 10.0; mag *= 10.0; }
    while tmp < 1.0 && mag > 1.0e-6 { tmp *= 10.0; mag /= 10.0; }
    let tenths = clamp(ceil(tmp * 10.0) as i64, 1, 100);
    let m = nice_axis_step_mult(tenths);
    let ceil_v = (m as f64) * mag / 10.0;
    let steps = if m == 12 || m == 18 || m == 30 || m == 60 { 6 }
                else if m == 15 || m == 25 || m == 50 || m == 100 { 5 }
                else { 4 };
    return ceil_v, steps;
}

fn chart_add_series(spec: ChartSpec&, color: Rgba, vals: const f64[:]) {
    let start = spec.values.len;
    for v in vals { spec.values.push(v); }
    spec.series.push(SeriesSlice { start: start, len: vals.len, color: color });
}

fn chart_palette(idx: i64) -> Rgba {
    let k = idx % 6;
    if k == 0 { return rgb(37, 99, 235); }   // Blue
    if k == 1 { return rgb(22, 163, 74); }   // Green
    if k == 2 { return rgb(234, 88, 12); }   // Orange
    if k == 3 { return rgb(147, 51, 234); }  // Purple
    if k == 4 { return rgb(220, 38, 38); }   // Red
    return rgb(13, 148, 136);                // Teal
}

fn render_chart(c: Canvas&, spec: const ChartSpec&) -> bool {
    if spec.width < 48 || spec.height < 48 || spec.series.len == 0 { return false; }
    fill_rect(c, spec.x, spec.y, spec.width, spec.height, spec.bg);
    stroke_rect(c, spec.x, spec.y, spec.width, spec.height, 1, spec.border);

    let pad_l = 28;
    let pad_r = 16;
    let pad_t = 16;
    let pad_b = 26;
    let plot_x = spec.x + pad_l;
    let plot_y = spec.y + pad_t;
    let plot_w = spec.width - pad_l - pad_r;
    let plot_h = spec.height - pad_t - pad_b;
    if plot_w < 16 || plot_h < 16 { return false; }

    // Crisp rounded legend swatches along bottom edge for all chart types
    var lx = plot_x;
    let ly = spec.y + spec.height - 14;
    for s in spec.series {
        if lx + 12 > spec.x + spec.width - pad_r { break; }
        fill_rounded_rect(c, lx, ly, 10, 6, 2, s.color);
        lx += 18;
    }

    if spec.kind == CHART_PIE || spec.kind == CHART_DONUT {
        let s0 = spec.series[0];
        let vals = spec.values[s0.start..s0.start + s0.len];
        var total: f64 = 0.0;
        for v in vals {
            if is_finite(v) && v > 0.0 { total += v; }
        }
        if total <= 0.0 { return true; }
        let cx = (plot_x as f64) + (plot_w as f64) * 0.5;
        let cy = (plot_y as f64) + (plot_h as f64) * 0.5;
        let r = (min(plot_w, plot_h) as f64) * 0.44;
        var ang: f64 = -1.5707963267948966; // -PI/2 (12 o'clock)
        let two_pi: f64 = 6.283185307179586;
        var wedge = Path2D { .. };
        for v, vi in vals {
            if !is_finite(v) || v <= 0.0 { continue; }
            let sweep = two_pi * v / total;
            path_clear(wedge);
            path_pie_wedge(wedge, cx, cy, r, ang, ang + sweep, 28);
            fill_path(c, wedge, chart_palette(vi), FILL_NONZERO);
            stroke_path(c, wedge, 1.0, spec.bg);
            ang += sweep;
        }
        if spec.kind == CHART_DONUT && r >= 16.0 {
            var hole = Path2D { .. };
            path_circle(hole, cx, cy, r * 0.54, 32);
            fill_path(c, hole, spec.bg, FILL_NONZERO);
        }
        // Crisp centered percentage labels on sufficiently wide wedges
        if r >= 42.0 {
            var lang: f64 = -1.5707963267948966;
            let lr = if spec.kind == CHART_DONUT { r * 0.77 } else { r * 0.62 };
            for v in vals {
                if !is_finite(v) || v <= 0.0 { continue; }
                let sweep = two_pi * v / total;
                if sweep >= 0.48 {
                    let mid = lang + sweep * 0.5;
                    let pct = clamp(trunc(v * 100.0 / total + 0.5) as i64, 1, 100);
                    let lbl = str(pct, "%");
                    let lw = measure_canvas_text(c, lbl[..], 10);
                    let lx = trunc(cx + lr * cos(mid)) as i64 - lw / 2;
                    let ly = trunc(cy + lr * sin(mid)) as i64 - 5;
                    draw_text_clipped(c, lx, ly, lbl[..], 10, rgb(255, 255, 255),
                        plot_x, plot_y, plot_x + plot_w, plot_y + plot_h, true, false);
                }
                lang += sweep;
            }
        }
        return true;
    }

    // Determine data range and max category count for Bar / Line charts
    var max_cats: i64 = 0;
    var min_v: f64 = 0.0;
    var max_v: f64 = 0.0;
    for s in spec.series {
        if s.len > max_cats { max_cats = s.len; }
        for k in s.len {
            let v = spec.values[s.start + k];
            if is_finite(v) {
                if v < min_v { min_v = v; }
                if v > max_v { max_v = v; }
            }
        }
    }
    if max_cats == 0 { return true; }
    if spec.y_max > 0.0 && spec.y_max >= max_v { max_v = spec.y_max; }
    if max_v <= min_v { max_v = min_v + 1.0; }
    let span_v = max_v - min_v;
    let steps = clamp(spec.grid_steps, 2, 10);

    // Clean horizontal gridlines + Y-axis ticks + X/Y axes
    for gi in (steps + 1) {
        let gy = plot_y + (plot_h * gi) / steps;
        draw_line(c, plot_x, gy, plot_x + plot_w, gy, spec.grid);
        draw_line(c, plot_x - 4, gy, plot_x, gy, spec.axis);
    }
    let zero_y = plot_y + ((max_v / span_v) * (plot_h as f64)) as i64;
    let axis_y = clamp(zero_y, plot_y, plot_y + plot_h);
    draw_line(c, plot_x, plot_y, plot_x, plot_y + plot_h, spec.axis);
    draw_line(c, plot_x, axis_y, plot_x + plot_w, axis_y, spec.axis);

    if spec.kind == CHART_BAR {
        let n_series = spec.series.len;
        let group_w = (plot_w as f64) / (max_cats as f64);
        let pad_g = max(3.0, group_w * 0.24);
        let bar_w = max(2.0, (group_w - pad_g * 2.0) / (n_series as f64));
        for s, si in spec.series {
            for ci in s.len {
                let v = spec.values[s.start + ci];
                if !is_finite(v) { continue; }
                let bx = (plot_x as f64) + (ci as f64) * group_w + pad_g + (si as f64) * bar_w;
                let vy = (plot_y as f64) + ((max_v - v) / span_v) * (plot_h as f64);
                let top_y = min(vy, axis_y as f64);
                let bot_y = max(vy, axis_y as f64);
                let bh = max(1, (bot_y - top_y) as i64);
                let bw_i = max(1, (bar_w - 1.0) as i64);
                if bh >= 4 && bw_i >= 4 {
                    fill_rounded_rect(c, bx as i64, top_y as i64, bw_i, bh, 2, s.color);
                } else {
                    fill_rect(c, bx as i64, top_y as i64, bw_i, bh, s.color);
                }
                if spec.show_values && bw_i >= 12 {
                    let lbl = str(trunc(v + (if v >= 0.0 { 0.5 } else { -0.5 })) as i64);
                    let lw = measure_canvas_text(c, lbl[..], 9);
                    let lx_v = (bx as i64) + max(0, (bw_i - lw) / 2);
                    if v < 0.0 {
                        let ly_neg = min(spec.y + spec.height - 14, (bot_y as i64) + 2);
                        draw_text_clipped(c, lx_v, ly_neg, lbl[..], 9, rgb(71, 85, 105),
                            plot_x, plot_y, plot_x + plot_w, spec.y + spec.height - 2);
                    } else if (top_y as i64) >= plot_y + 10 {
                        draw_text_clipped(c, lx_v, max(plot_y, (top_y as i64) - 11), lbl[..], 9, rgb(71, 85, 105),
                            plot_x, plot_y, plot_x + plot_w, plot_y + plot_h);
                    }
                }
            }
        }
        return true;
    }

    if spec.kind == CHART_WATERFALL {
        // Financial Waterfall Chart: cumulative floating bars (blue base, green positive, red negative) + connectors
        let s0 = spec.series[0];
        if s0.len == 0 { return true; }
        var cum_min: f64 = 0.0;
        var cum_max: f64 = 0.0;
        var run_v: f64 = 0.0;
        for ci in s0.len {
            let dv = spec.values[s0.start + ci];
            if is_finite(dv) {
                run_v += dv;
                if run_v < cum_min { cum_min = run_v; }
                if run_v > cum_max { cum_max = run_v; }
            }
        }
        if spec.y_max > 0.0 && spec.y_max >= cum_max { cum_max = spec.y_max; }
        if cum_max <= cum_min { cum_max = cum_min + 1.0; }
        let wf_span = cum_max - cum_min;
        let group_w = (plot_w as f64) / (s0.len as f64);
        let pad_g = max(4.0, group_w * 0.24);
        let bar_w = max(2.0, group_w - pad_g * 2.0);
        let bw_i = max(1, bar_w as i64);
        var acc: f64 = 0.0;
        var prev_end_x: i64 = -1;
        var prev_end_y: i64 = -1;
        for ci in s0.len {
            let dv = spec.values[s0.start + ci];
            if !is_finite(dv) { continue; }
            let next_acc = acc + dv;
            let bx = (plot_x as f64) + (ci as f64) * group_w + pad_g;
            let y_a = (plot_y as f64) + ((cum_max - acc) / wf_span) * (plot_h as f64);
            let y_b = (plot_y as f64) + ((cum_max - next_acc) / wf_span) * (plot_h as f64);
            let top_y = min(y_a, y_b) as i64;
            let bot_y = max(y_a, y_b) as i64;
            let bh = max(2, bot_y - top_y);
            let bcol = if ci == 0 { rgb(37, 99, 235) } else if dv >= 0.0 { rgb(22, 163, 74) } else { rgb(220, 38, 38) };
            if prev_end_x >= 0 {
                draw_line(c, prev_end_x, prev_end_y, bx as i64, prev_end_y, spec.axis);
            }
            if bh >= 4 && bw_i >= 4 { fill_rounded_rect(c, bx as i64, top_y, bw_i, bh, 2, bcol); }
            else { fill_rect(c, bx as i64, top_y, bw_i, bh, bcol); }
            if spec.show_values && bw_i >= 12 {
                let iv = trunc(dv + (if dv >= 0.0 { 0.5 } else { -0.5 })) as i64;
                let lbl = if ci > 0 && iv > 0 { str("+", iv) } else { str(iv) };
                let lw = measure_canvas_text(c, lbl[..], 9);
                let ly = if top_y >= plot_y + 11 { top_y - 11 }
                         else if bot_y + 11 <= plot_y + plot_h { bot_y + 2 }
                         else { plot_y + 1 };
                draw_text_clipped(c, (bx as i64) + max(0, (bw_i - lw) / 2), ly, lbl[..], 9, rgb(71, 85, 105),
                    plot_x, plot_y, plot_x + plot_w, plot_y + plot_h);
            }
            prev_end_x = (bx as i64) + bw_i;
            prev_end_y = y_b as i64;
            acc = next_acc;
        }
        return true;
    }

    if spec.kind == CHART_RADAR {
        let s0 = spec.series[0];
        let spokes = s0.len;
        if spokes < 3 { return true; }
        var rmax: f64 = 0.0;
        for s in spec.series {
            for k in s.len {
                let v = spec.values[s.start + k];
                if is_finite(v) && v > rmax { rmax = v; }
            }
        }
        if spec.y_max > 0.0 && spec.y_max >= rmax { rmax = spec.y_max; }
        if rmax <= 0.0 { rmax = 1.0; }
        let cx = (plot_x as f64) + (plot_w as f64) * 0.5;
        let cy = (plot_y as f64) + (plot_h as f64) * 0.5;
        let r = (min(plot_w, plot_h) as f64) * 0.42;
        let two_pi: f64 = 6.283185307179586;
        // Concentric polygonal web rings + radial spokes
        var web = Path2D { .. };
        for lvl in 1..5 {
            let lr = r * (lvl as f64) / 4.0;
            path_clear(web);
            for si in spokes {
                let ang = -1.5707963267948966 + two_pi * (si as f64) / (spokes as f64);
                let px = cx + lr * cos(ang);
                let py = cy + lr * sin(ang);
                if si == 0 { path_move_to(web, px, py); } else { path_line_to(web, px, py); }
            }
            path_close(web);
            stroke_path(c, web, 1.0, spec.grid);
        }
        for si in spokes {
            let ang = -1.5707963267948966 + two_pi * (si as f64) / (spokes as f64);
            draw_line(c, cx as i64, cy as i64, (cx + r * cos(ang)) as i64, (cy + r * sin(ang)) as i64, spec.grid);
        }
        // Translucent filled series polygons + AA outline + vertex markers
        var poly = Path2D { .. };
        var dot = Path2D { .. };
        for s in spec.series {
            if s.len < 3 { continue; }
            path_clear(poly);
            for si in min(s.len, spokes) {
                let v = clamp(spec.values[s.start + si] / rmax, 0.0, 1.0);
                let ang = -1.5707963267948966 + two_pi * (si as f64) / (spokes as f64);
                let px = cx + r * v * cos(ang);
                let py = cy + r * v * sin(ang);
                if si == 0 { path_move_to(poly, px, py); } else { path_line_to(poly, px, py); }
            }
            path_close(poly);
            fill_path(c, poly, rgba(s.color.r, s.color.g, s.color.b, 64), FILL_NONZERO);
            stroke_path_styled(c, poly, 2.0, s.color, CAP_ROUND, JOIN_ROUND, 0.0, 0.0);
            for si in min(s.len, spokes) {
                let v = clamp(spec.values[s.start + si] / rmax, 0.0, 1.0);
                let ang = -1.5707963267948966 + two_pi * (si as f64) / (spokes as f64);
                path_clear(dot);
                path_circle(dot, cx + r * v * cos(ang), cy + r * v * sin(ang), 3.0, 12);
                fill_path(c, dot, s.color, FILL_NONZERO);
            }
        }
        return true;
    }

    if spec.kind == CHART_COMBO {
        // Series 0 as rounded column bars, Series 1..N as overlaid AA polylines with markers
        let group_w = (plot_w as f64) / (max_cats as f64);
        let pad_g = max(4.0, group_w * 0.28);
        let bar_w = max(2.0, group_w - pad_g * 2.0);
        let s0 = spec.series[0];
        for ci in s0.len {
            let v = spec.values[s0.start + ci];
            if !is_finite(v) { continue; }
            let bx = (plot_x as f64) + (ci as f64) * group_w + pad_g;
            let vy = (plot_y as f64) + ((max_v - v) / span_v) * (plot_h as f64);
            let top_y = min(vy, axis_y as f64);
            let bot_y = max(vy, axis_y as f64);
            let bh = max(1, (bot_y - top_y) as i64);
            let bw_i = max(1, bar_w as i64);
            if bh >= 4 && bw_i >= 4 { fill_rounded_rect(c, bx as i64, top_y as i64, bw_i, bh, 2, s0.color); }
            else { fill_rect(c, bx as i64, top_y as i64, bw_i, bh, s0.color); }
            if spec.show_values && bw_i >= 12 {
                let lbl = str(trunc(v + (if v >= 0.0 { 0.5 } else { -0.5 })) as i64);
                let lw = measure_canvas_text(c, lbl[..], 9);
                let lx_v = (bx as i64) + max(0, (bw_i - lw) / 2);
                if v < 0.0 {
                    let ly_neg = min(spec.y + spec.height - 14, (bot_y as i64) + 2);
                    draw_text_clipped(c, lx_v, ly_neg, lbl[..], 9, rgb(71, 85, 105),
                        plot_x, plot_y, plot_x + plot_w, spec.y + spec.height - 2);
                } else if (top_y as i64) >= plot_y + 10 {
                    draw_text_clipped(c, lx_v, max(plot_y, (top_y as i64) - 11), lbl[..], 9, rgb(71, 85, 105),
                        plot_x, plot_y, plot_x + plot_w, plot_y + plot_h);
                }
            }
        }
        var line = Path2D { .. };
        var dot = Path2D { .. };
        for si in 1..spec.series.len {
            let s = spec.series[si];
            path_clear(line);
            var started = false;
            for ci in s.len {
                let v = spec.values[s.start + ci];
                if !is_finite(v) { started = false; continue; }
                let px = (plot_x as f64) + ((ci as f64) + 0.5) * group_w;
                let py = (plot_y as f64) + ((max_v - v) / span_v) * (plot_h as f64);
                if !started { path_move_to(line, px, py); started = true; }
                else { path_line_to(line, px, py); }
            }
            stroke_path_styled(c, line, 2.2, s.color, CAP_ROUND, JOIN_ROUND, 0.0, 0.0);
            for ci in s.len {
                let v = spec.values[s.start + ci];
                if !is_finite(v) { continue; }
                let px = (plot_x as f64) + ((ci as f64) + 0.5) * group_w;
                let py = (plot_y as f64) + ((max_v - v) / span_v) * (plot_h as f64);
                path_clear(dot);
                path_circle(dot, px, py, 3.8, 12);
                fill_path(c, dot, spec.bg, FILL_NONZERO);
                path_clear(dot);
                path_circle(dot, px, py, 2.6, 12);
                fill_path(c, dot, s.color, FILL_NONZERO);
                if spec.show_values && (py as i64) >= plot_y + 12 {
                    let lbl = str(trunc(v + (if v >= 0.0 { 0.5 } else { -0.5 })) as i64);
                    let lw = measure_canvas_text(c, lbl[..], 9);
                    draw_text_clipped(c, (px as i64) - lw / 2, max(plot_y, (py as i64) - 14), lbl[..], 9, rgb(71, 85, 105),
                        plot_x, plot_y, plot_x + plot_w, plot_y + plot_h);
                }
            }
        }
        return true;
    }

    if spec.kind == CHART_STACKED_BAR {
        let group_w = (plot_w as f64) / (max_cats as f64);
        let pad_g = max(4.0, group_w * 0.28);
        let bar_w = max(2.0, group_w - pad_g * 2.0);
        let bw_i = max(1, bar_w as i64);
        for ci in max_cats {
            var acc: f64 = 0.0;
            for s in spec.series {
                if ci >= s.len { continue; }
                let v = spec.values[s.start + ci];
                if !is_finite(v) || v <= 0.0 { continue; }
                let bx = (plot_x as f64) + (ci as f64) * group_w + pad_g;
                let y0 = (plot_y as f64) + ((max_v - (acc + v)) / span_v) * (plot_h as f64);
                let y1 = (plot_y as f64) + ((max_v - acc) / span_v) * (plot_h as f64);
                let bh = max(1, (y1 - y0) as i64);
                fill_rect(c, bx as i64, y0 as i64, bw_i, bh, s.color);
                acc += v;
            }
            if spec.show_values && acc > 0.0 && bw_i >= 12 {
                let bx_t = ((plot_x as f64) + (ci as f64) * group_w + pad_g) as i64;
                let top_y = ((plot_y as f64) + ((max_v - acc) / span_v) * (plot_h as f64)) as i64;
                if top_y >= plot_y + 10 {
                    let lbl = str(trunc(acc + 0.5) as i64);
                    let lw = measure_canvas_text(c, lbl[..], 9);
                    draw_text_clipped(c, bx_t + max(0, (bw_i - lw) / 2), max(plot_y, top_y - 11), lbl[..], 9, rgb(71, 85, 105),
                        plot_x, plot_y, plot_x + plot_w, plot_y + plot_h);
                }
            }
        }
        return true;
    }

    if spec.kind == CHART_SCATTER {
        var dot = Path2D { .. };
        var trend = Path2D { .. };
        for s in spec.series {
            var n_pts: f64 = 0.0;
            var sum_x: f64 = 0.0;
            var sum_y: f64 = 0.0;
            var sum_xx: f64 = 0.0;
            var sum_xy: f64 = 0.0;
            for ci in s.len {
                let v = spec.values[s.start + ci];
                if !is_finite(v) { continue; }
                let px = (plot_x as f64) + (if max_cats == 1 { (plot_w as f64) * 0.5 }
                         else { ((ci as f64) + 0.5) * (plot_w as f64) / (max_cats as f64) });
                let py = (plot_y as f64) + ((max_v - v) / span_v) * (plot_h as f64);
                path_clear(dot);
                path_circle(dot, px, py, 4.2, 14);
                fill_path(c, dot, spec.bg, FILL_NONZERO);
                path_clear(dot);
                path_circle(dot, px, py, 3.0, 14);
                fill_path(c, dot, s.color, FILL_NONZERO);
                if spec.show_values && (py as i64) >= plot_y + 12 {
                    let lbl = str(trunc(v + (if v >= 0.0 { 0.5 } else { -0.5 })) as i64);
                    let lw = measure_canvas_text(c, lbl[..], 9);
                    draw_text_clipped(c, (px as i64) - lw / 2, max(plot_y, (py as i64) - 14), lbl[..], 9, rgb(71, 85, 105),
                        plot_x, plot_y, plot_x + plot_w, plot_y + plot_h);
                }
                n_pts += 1.0;
                sum_x += px;
                sum_y += py;
                sum_xx += px * px;
                sum_xy += px * py;
            }
            // Least-squares linear regression dashed trendline
            let denom = n_pts * sum_xx - sum_x * sum_x;
            if n_pts >= 2.0 && abs(denom) > 0.001 {
                let slope = (n_pts * sum_xy - sum_x * sum_y) / denom;
                let intercept = (sum_y - slope * sum_x) / n_pts;
                let x0 = (plot_x as f64) + 4.0;
                let x1 = (plot_x + plot_w) as f64 - 4.0;
                let y0 = clamp(slope * x0 + intercept, plot_y as f64, (plot_y + plot_h) as f64);
                let y1 = clamp(slope * x1 + intercept, plot_y as f64, (plot_y + plot_h) as f64);
                path_clear(trend);
                path_move_to(trend, x0, y0);
                path_line_to(trend, x1, y1);
                stroke_path_styled(c, trend, 1.5, rgba(s.color.r, s.color.g, s.color.b, 180),
                    CAP_BUTT, JOIN_MITER, 5.0, 3.0);
            }
        }
        return true;
    }

    // CHART_LINE / CHART_AREA: anti-aliased stroked polyline + optional area fill + white-halo markers
    var line = Path2D { .. };
    var area = Path2D { .. };
    var dot = Path2D { .. };
    for s in spec.series {
        path_clear(line);
        path_clear(area);
        var started = false;
        var first_px: f64 = 0.0;
        var last_px: f64 = 0.0;
        for ci in s.len {
            let v = spec.values[s.start + ci];
            if !is_finite(v) { started = false; continue; }
            let px = (plot_x as f64) + (if max_cats == 1 { (plot_w as f64) * 0.5 }
                     else { ((ci as f64) + 0.5) * (plot_w as f64) / (max_cats as f64) });
            let py = (plot_y as f64) + ((max_v - v) / span_v) * (plot_h as f64);
            if !started {
                path_move_to(line, px, py);
                if spec.kind == CHART_AREA {
                    path_move_to(area, px, axis_y as f64);
                    path_line_to(area, px, py);
                }
                first_px = px;
                started = true;
            } else {
                path_line_to(line, px, py);
                if spec.kind == CHART_AREA { path_line_to(area, px, py); }
            }
            last_px = px;
        }
        if spec.kind == CHART_AREA && started {
            path_line_to(area, last_px, axis_y as f64);
            path_line_to(area, first_px, axis_y as f64);
            path_close(area);
            fill_path(c, area, rgba(s.color.r, s.color.g, s.color.b, 56), FILL_NONZERO);
        }
        stroke_path_styled(c, line, 2.2, s.color, CAP_ROUND, JOIN_ROUND, 0.0, 0.0);
        for ci in s.len {
            let v = spec.values[s.start + ci];
            if !is_finite(v) { continue; }
            let px = (plot_x as f64) + (if max_cats == 1 { (plot_w as f64) * 0.5 }
                     else { ((ci as f64) + 0.5) * (plot_w as f64) / (max_cats as f64) });
            let py = (plot_y as f64) + ((max_v - v) / span_v) * (plot_h as f64);
            path_clear(dot);
            path_circle(dot, px, py, 4.0, 14);
            fill_path(c, dot, spec.bg, FILL_NONZERO);
            path_clear(dot);
            path_circle(dot, px, py, 2.7, 14);
            fill_path(c, dot, s.color, FILL_NONZERO);
            if spec.show_values && (py as i64) >= plot_y + 12 {
                let lbl = str(trunc(v + (if v >= 0.0 { 0.5 } else { -0.5 })) as i64);
                let lw = measure_canvas_text(c, lbl[..], 9);
                draw_text_clipped(c, (px as i64) - lw / 2, max(plot_y, (py as i64) - 14), lbl[..], 9, rgb(71, 85, 105),
                    plot_x, plot_y, plot_x + plot_w, plot_y + plot_h);
            }
        }
    }
    return true;
}

// WPS/Excel-style in-cell Sparkline micro-chart (line or column mode) with high/low accent markers.
fn render_sparkline(c: Canvas&, x: i64, y: i64, w: i64, h: i64, vals: const f64[:], color: Rgba, bars: bool = false) -> bool {
    if w < 12 || h < 8 || vals.len == 0 { return false; }
    var lo = vals[0];
    var hi = vals[0];
    for v in vals {
        if !is_finite(v) { continue; }
        if v < lo { lo = v; }
        if v > hi { hi = v; }
    }
    if hi <= lo { hi = lo + 1.0; }
    let span = hi - lo;
    let pad_x = 3;
    let pad_y = 2;
    let pw = max(4, w - pad_x * 2);
    let ph = max(4, h - pad_y * 2);
    if bars {
        let bw = max(1, pw / vals.len);
        for v, i in vals {
            if !is_finite(v) { continue; }
            let bh = max(1, trunc(((v - lo) / span) * (ph as f64)) as i64);
            let bx = x + pad_x + (pw * i) / vals.len;
            fill_rect(c, bx, y + pad_y + ph - bh, max(1, bw - 1), bh, color);
        }
        return true;
    }
    var lp = Path2D { .. };
    var started = false;
    var hi_x: f64 = 0.0;
    var hi_y: f64 = 0.0;
    var has_hi = false;
    for v, i in vals {
        if !is_finite(v) { started = false; continue; }
        let px = ((x + pad_x) as f64) + (if vals.len == 1 { (pw as f64) * 0.5 }
                 else { (i as f64) * (pw as f64) / ((vals.len - 1) as f64) });
        let py = ((y + pad_y) as f64) + ((hi - v) / span) * (ph as f64);
        if !started { path_move_to(lp, px, py); started = true; }
        else { path_line_to(lp, px, py); }
        if v == hi && !has_hi { hi_x = px; hi_y = py; has_hi = true; }
    }
    stroke_path_styled(c, lp, 1.4, color, CAP_ROUND, JOIN_ROUND, 0.0, 0.0);
    if has_hi {
        var dot = Path2D { .. };
        path_circle(dot, hi_x, hi_y, 2.0, 10);
        fill_path(c, dot, rgb(220, 38, 38), FILL_NONZERO);
    }
    return true;
}
