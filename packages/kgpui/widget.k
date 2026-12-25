// KGPUI Retained Widget Tree, Z-Ordered Hit-Testing, Focus Ring, and Modal Layering.
namespace kgpui_widget;
import std;
import koffice_policy;
import koffice_raster;
import .theme;

const NODE_PANEL: i64 = 0;
const NODE_RIBBON_TAB: i64 = 1;
const NODE_BUTTON: i64 = 2;
const NODE_TEXT_INPUT: i64 = 3;
const NODE_SPLITTER: i64 = 4;
const NODE_SCROLL_VIEW: i64 = 5;
const NODE_DIALOG: i64 = 6;
const NODE_CONTEXT_MENU: i64 = 7;
const NODE_TASK_PANE: i64 = 8;

struct UiNode {
    id: i64 = 0,
    kind: i64 = NODE_PANEL,
    x: i64 = 0,
    y: i64 = 0,
    w: i64 = 0,
    h: i64 = 0,
    z_index: i64 = 0,
    visible: bool = true,
    enabled: bool = true,
    focusable: bool = false,
    active: bool = false,
    hovered: bool = false,
    focused: bool = false,
    scroll_y: i64 = 0,
    max_scroll_y: i64 = 0,
    action: u8[..48] = "",
    label: u8[..96] = "",
}

root struct UiTree {
    viewport_w: i64 = 1280,
    viewport_h: i64 = 800,
    hovered_id: i64 = -1,
    focused_id: i64 = -1,
    modal_open: bool = false,
    nodes: UiNode[>..] = [],
}

fn tree_clear(t: UiTree&, w: i64, h: i64) {
    t.viewport_w = max(1, w);
    t.viewport_h = max(1, h);
    t.nodes.clear();
    t.modal_open = false;
}

fn tree_add(t: UiTree&, n: UiNode) -> i64 {
    var node = n;
    if node.id <= 0 { node.id = t.nodes.len + 1; }
    if node.kind == NODE_DIALOG && node.visible { t.modal_open = true; }
    if node.id == t.hovered_id { node.hovered = true; }
    if node.id == t.focused_id { node.focused = true; }
    t.nodes.push(node);
    return node.id;
}

// Z-ordered hit-test: highest z_index visible & enabled node containing (px, py).
// When a modal dialog (z_index >= 100) is open, lower background nodes are blocked.
fn hit_test(t: const UiTree&, px: i64, py: i64) -> i64 {
    var best_idx = -1;
    var best_z = -100000;
    for i in t.nodes.len {
        let n = t.nodes[i];
        if !n.visible || !n.enabled { continue; }
        if t.modal_open && n.z_index < 100 { continue; }
        if policy::hit_test_point_in_rect(px, py, n.x, n.y, n.w, n.h) {
            if n.z_index >= best_z {
                best_z = n.z_index;
                best_idx = i;
            }
        }
    }
    return if best_idx >= 0 { t.nodes[best_idx].id } else { -1 };
}

fn find_node_index(t: const UiTree&, id: i64) -> i64 {
    for i in t.nodes.len {
        if t.nodes[i].id == id { return i; }
    }
    return -1;
}

// Roving focus navigation (Tab / Shift+Tab / Arrow keys) over focusable nodes.
fn move_focus(t: UiTree&, delta: i64) -> i64 {
    var focusables: i64[>..] = [];
    for n in t.nodes {
        if n.visible && n.enabled && n.focusable {
            if !t.modal_open || n.z_index >= 100 {
                focusables.push(n.id);
            }
        }
    }
    if focusables.len == 0 { t.focused_id = -1; return -1; }
    var cur_pos = -1;
    for i in focusables.len {
        if focusables[i] == t.focused_id { cur_pos = i; break; }
    }
    var next_pos = if cur_pos < 0 { 0 } else { (cur_pos + delta) % focusables.len };
    if next_pos < 0 { next_pos += focusables.len; }
    t.focused_id = focusables[next_pos];
    return t.focused_id;
}

// Scroll one ScrollView node by delta_y with Z3-proved policy clamping.
fn scroll_node(t: UiTree&, id: i64, delta_y: i64) -> bool {
    let idx = find_node_index(t, id);
    if idx < 0 { return false; }
    var n = t.nodes[idx];
    let next = clamp(n.scroll_y + delta_y, 0, max(0, n.max_scroll_y));
    if !policy::scroll_offset_bounded(next, max(0, n.max_scroll_y)) { return false; }
    n.scroll_y = next;
    t.nodes[idx] = n;
    return true;
}

// Render interactive widget chrome overlays (hover tint, #2864E8 focus ring, modal backdrop & dialog box).
fn render_overlay(c: raster::Canvas&, t: const UiTree&, pal: kgpui_theme::Palette) {
    if t.modal_open {
        // Translucent scrim over workspace
        raster::fill_rect(c, 0, 0, c.width, c.height, raster::rgba(0, 0, 0, 88));
    }
    for n in t.nodes {
        if !n.visible { continue; }
        if n.kind == NODE_DIALOG {
            raster::fill_rounded_rect(c, n.x, n.y, n.w, n.h, 10, pal.panel);
            raster::stroke_rect(c, n.x, n.y, n.w, n.h, 1, pal.line_strong);
            raster::fill_rect(c, n.x, n.y + 38, n.w, 1, pal.line);
            if n.label.len > 0 {
                raster::draw_text_clipped(c, n.x + 16, n.y + 12, n.label[..], 14, pal.ink, n.x, n.y, n.x + n.w - 16, n.y + 36);
            }
        } else if n.kind == NODE_CONTEXT_MENU {
            raster::fill_rounded_rect(c, n.x, n.y, n.w, n.h, 8, pal.panel);
            raster::stroke_rect(c, n.x, n.y, n.w, n.h, 1, pal.line_strong);
        } else if n.hovered && n.enabled {
            raster::stroke_rect(c, n.x, n.y, n.w, n.h, 1, pal.line_strong);
        }
        if n.focused && n.focusable {
            raster::stroke_rect(c, n.x - 1, n.y - 1, n.w + 2, n.h + 2, 2, pal.blue);
        }
    }
}
