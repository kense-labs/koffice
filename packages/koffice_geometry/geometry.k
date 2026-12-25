// Deterministic Presentation Geometry Kernel (Alignment & Smart Snap Guides).
// Pure K, zero IO/UI; aligned with crates/office/crates/web-kernel/src/presentation_geometry.rs.
namespace geom;
import std;
import math;

const SLIDE_EXTENT: f64 = 100.0;
const ALIGN_LEFT: i64 = 0;
const ALIGN_CENTER: i64 = 1;
const ALIGN_RIGHT: i64 = 2;
const ALIGN_TOP: i64 = 3;
const ALIGN_MIDDLE: i64 = 4;
const ALIGN_BOTTOM: i64 = 5;

const AXIS_X: i64 = 0;
const AXIS_Y: i64 = 1;
const SRC_SLIDE: i64 = 0;
const SRC_ELEMENT: i64 = 1;

struct ElementBox {
    id: i64 = 0,
    x: f64 = 0.0,
    y: f64 = 0.0,
    w: f64 = 0.0,
    h: f64 = 0.0,
}

struct SnapGuide {
    axis: i64 = AXIS_X,
    position: f64 = 0.0,
    source: i64 = SRC_SLIDE,
    target_id: i64 = 0,
}

fn abs_f(v: f64) -> f64 { return if v < 0.0 { -v } else { v }; }

fn align_to_slide(box: ElementBox, alignment: i64) -> ElementBox {
    var out = box;
    if alignment == ALIGN_LEFT { out.x = 0.0; }
    else if alignment == ALIGN_CENTER { out.x = (SLIDE_EXTENT - box.w) / 2.0; }
    else if alignment == ALIGN_RIGHT { out.x = SLIDE_EXTENT - box.w; }
    else if alignment == ALIGN_TOP { out.y = 0.0; }
    else if alignment == ALIGN_MIDDLE { out.y = (SLIDE_EXTENT - box.h) / 2.0; }
    else if alignment == ALIGN_BOTTOM { out.y = SLIDE_EXTENT - box.h; }
    return out;
}

// Snap a moving element against slide center/edges and sibling element edges/centers.
fn snap_move(
    elements: const ElementBox[:],
    moving_id: i64,
    threshold_x: f64,
    threshold_y: f64,
    out_box: ElementBox&,
    out_guides: SnapGuide[>..]&
) -> bool {
    out_guides.clear();
    var idx = -1;
    for el, i in elements { if el.id == moving_id { idx = i; break; } }
    if idx < 0 || threshold_x < 0.0 || threshold_y < 0.0 { return false; }

    let m = elements[idx];
    out_box = m;

    let mx_pts: f64[3] = [m.x, m.x + m.w / 2.0, m.x + m.w];
    let my_pts: f64[3] = [m.y, m.y + m.h / 2.0, m.y + m.h];

    // Find closest snap delta on X
    var best_dx = 0.0;
    var best_dist_x = threshold_x + 1.0;
    var has_x = false;
    var guide_x = SnapGuide { .. };

    // Slide X targets: 0, 50, 100
    let slide_pts: f64[3] = [0.0, 50.0, 100.0];
    for sp in slide_pts {
        for mp in mx_pts {
            let d = abs_f(sp - mp);
            if d <= threshold_x && d < best_dist_x {
                best_dist_x = d;
                best_dx = sp - mp;
                has_x = true;
                guide_x = SnapGuide { axis: AXIS_X, position: sp, source: SRC_SLIDE, target_id: 0 };
            }
        }
    }
    for el in elements {
        if el.id == moving_id { continue; }
        let tx: f64[3] = [el.x, el.x + el.w / 2.0, el.x + el.w];
        for sp in tx {
            for mp in mx_pts {
                let d = abs_f(sp - mp);
                if d <= threshold_x && d < best_dist_x {
                    best_dist_x = d;
                    best_dx = sp - mp;
                    has_x = true;
                    guide_x = SnapGuide { axis: AXIS_X, position: sp, source: SRC_ELEMENT, target_id: el.id };
                }
            }
        }
    }

    // Find closest snap delta on Y
    var best_dy = 0.0;
    var best_dist_y = threshold_y + 1.0;
    var has_y = false;
    var guide_y = SnapGuide { .. };

    for sp in slide_pts {
        for mp in my_pts {
            let d = abs_f(sp - mp);
            if d <= threshold_y && d < best_dist_y {
                best_dist_y = d;
                best_dy = sp - mp;
                has_y = true;
                guide_y = SnapGuide { axis: AXIS_Y, position: sp, source: SRC_SLIDE, target_id: 0 };
            }
        }
    }
    for el in elements {
        if el.id == moving_id { continue; }
        let ty: f64[3] = [el.y, el.y + el.h / 2.0, el.y + el.h];
        for sp in ty {
            for mp in my_pts {
                let d = abs_f(sp - mp);
                if d <= threshold_y && d < best_dist_y {
                    best_dist_y = d;
                    best_dy = sp - mp;
                    has_y = true;
                    guide_y = SnapGuide { axis: AXIS_Y, position: sp, source: SRC_ELEMENT, target_id: el.id };
                }
            }
        }
    }

    if has_x {
        out_box.x += best_dx;
        out_guides.push(guide_x);
    }
    if has_y {
        out_box.y += best_dy;
        out_guides.push(guide_y);
    }
    return true;
}
