// Outer rectangular CSS box shadows. A Gaussian with sigma = blur / 2 is
// approximated by three uniform passes on each axis. No intermediate bitmaps.
namespace raster;
import std;
import .canvas;

// Number of non-negative integer triples whose sum does not exceed n.
fn shadow_tetrahedral(n: i64) -> i64 {
    if n < 0 { return 0; }
    return (n + 1) * (n + 2) * (n + 3) / 6;
}

// Inclusion-exclusion integrates the discrete three-box kernel in constant
// time. Keep the final window odd so the filter is centred on a device pixel.
fn shadow_step(distance: i64, span: i64, last: i64, radius: i64, total: i64) -> i64 {
    if distance < -radius { return 0; }
    if distance >= radius { return total; }
    let n = distance + radius;
    return shadow_tetrahedral(n) - 2 * shadow_tetrahedral(n - span) - shadow_tetrahedral(n - last)
        + shadow_tetrahedral(n - 2 * span) + 2 * shadow_tetrahedral(n - span - last);
}

fn shadow_axis(distance: i64, extent: i64, span: i64, last: i64, radius: i64, total: i64) -> i64 {
    if distance >= radius && distance < extent - radius { return 256; }
    let left = shadow_step(distance, span, last, radius, total);
    let right = shadow_step(distance - extent, span, last, radius, total);
    return ((left - right) * 256 + total / 2) / total;
}

fn box_shadow_clipped(c: Canvas&, x: i64, y: i64, w: i64, h: i64, dx: i64, dy: i64, blur: i64,
                      color: Rgba, clip_left: i64, clip_top: i64, clip_right: i64, clip_bottom: i64) {
    if w <= 0 || h <= 0 || color.a == 0 || blur < 0 || c.width < 1 || c.height < 1 { return; }
    let d = c.dpr;
    let span = max(1, min(4096, blur) * d);
    let last = span + 1 - span % 2;
    let radius = (span * 2 + last - 3) / 2;
    let total = span * span * last;
    let sx = (x + dx) * d;
    let sy = (y + dy) * d;
    let left = max(max(0, clip_left * d), sx - radius);
    let top = max(max(0, clip_top * d), sy - radius);
    let right = min(min(c.width, clip_right * d), sx + w * d + radius);
    let bottom = min(min(c.height, clip_bottom * d), sy + h * d + radius);
    if left >= right || top >= bottom { return; }
    var profile: i64[>..] = [];
    for i in right - left { profile.push(shadow_axis(left + i - sx, w * d, span, last, radius, total)); }
    let alpha: i64 = color.a;
    let red = (color.r * alpha + 127) / 255;
    let green = (color.g * alpha + 127) / 255;
    let blue = (color.b * alpha + 127) / 255;
    var row = top;
    while row < bottom {
        let coverage = shadow_axis(row - sy, h * d, span, last, radius, total);
        let inside = row >= y * d && row < (y + h) * d;
        var col = left;
        while col < right && coverage > 0 {
            // CSS outer shadows exclude the unshifted border box.
            if inside && col >= x * d && col < (x + w) * d {
                col = (x + w) * d;
                continue;
            }
            let weight = min(256, 1 + (coverage * profile[col - left] + 128) / 256);
            let a = alpha * weight / 256;
            if a > 0 {
                let p = row * c.stride + 1 + col * 4;
                if c.pixels[p + 3] == 255 {
                    // Premultiplied source-over, retaining 8-bit mask precision.
                    let inv = 256 - a;
                    c.pixels[p] = (red * weight / 256 + c.pixels[p] * inv / 256) as! u8;
                    c.pixels[p + 1] = (green * weight / 256 + c.pixels[p + 1] * inv / 256) as! u8;
                    c.pixels[p + 2] = (blue * weight / 256 + c.pixels[p + 2] * inv / 256) as! u8;
                } else {
                    let dst = c.pixels[p + 3] * (255 - a);
                    let sum = a * 255 + dst;
                    c.pixels[p] = ((color.r * a * 255 + c.pixels[p] * dst + sum / 2) / sum) as! u8;
                    c.pixels[p + 1] = ((color.g * a * 255 + c.pixels[p + 1] * dst + sum / 2) / sum) as! u8;
                    c.pixels[p + 2] = ((color.b * a * 255 + c.pixels[p + 2] * dst + sum / 2) / sum) as! u8;
                    c.pixels[p + 3] = ((sum + 127) / 255) as! u8;
                }
            }
            col++;
        }
        row++;
    }
}

fn box_shadow(c: Canvas&, x: i64, y: i64, w: i64, h: i64, dx: i64, dy: i64, blur: i64, color: Rgba) {
    if c.dpr < 1 { return; }
    box_shadow_clipped(c, x, y, w, h, dx, dy, blur, color, 0, 0, c.width / c.dpr, c.height / c.dpr);
}
