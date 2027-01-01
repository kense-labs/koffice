// Pure K Presentation (Slides) Domain Model:
// Master/Layout inheritance, 6 element types (text/shape/image/table/chart/line),
// grouping & rotation, z-order, alignment & smart snap guides (koffice_geometry),
// 5 slide transitions, entrance/exit/emphasis animations, speaker notes, comments,
// 5 print layouts, Normal/Sorter/Slideshow/Presenter views, Chinese IME guard,
// and OOXML .pptx round-trip over koffice_opc.
namespace pptx;
import std;
import koffice_policy;
import koffice_geometry;
import koffice_opc;

const STAGE_W_16_9: f64 = 960.0;
const STAGE_H_16_9: f64 = 540.0;

const LAYOUT_TITLE: i64 = 0;
const LAYOUT_TITLE_CONTENT: i64 = 1;
const LAYOUT_TWO_CONTENT: i64 = 2;
const LAYOUT_SECTION: i64 = 3;
const LAYOUT_BLANK: i64 = 4;

const ELEM_TEXT: i64 = 0;
const ELEM_SHAPE: i64 = 1;
const ELEM_IMAGE: i64 = 2;
const ELEM_TABLE: i64 = 3;
const ELEM_CHART: i64 = 4;
const ELEM_LINE: i64 = 5;

const TRANS_NONE: i64 = 0;
const TRANS_FADE: i64 = 1;
const TRANS_PUSH: i64 = 2;
const TRANS_WIPE: i64 = 3;
const TRANS_ZOOM: i64 = 4;

const ANIM_ENTRANCE_FADE: i64 = 1;
const ANIM_ENTRANCE_FLY: i64 = 2;
const ANIM_EXIT_FADE: i64 = 3;
const ANIM_EXIT_FLY: i64 = 4;
const ANIM_EMPHASIS_PULSE: i64 = 5;

const TRIG_ON_CLICK: i64 = 0;
const TRIG_WITH_PREV: i64 = 1;
const TRIG_AFTER_PREV: i64 = 2;

const VIEW_NORMAL: i64 = 0;
const VIEW_SORTER: i64 = 1;
const VIEW_SLIDESHOW: i64 = 2;
const VIEW_PRESENTER: i64 = 3;

const PRINT_FULL_SLIDE: i64 = 0;
const PRINT_NOTES: i64 = 1;
const PRINT_HANDOUT_2: i64 = 2;
const PRINT_HANDOUT_4: i64 = 3;
const PRINT_HANDOUT_6: i64 = 4;

struct MasterTheme {
    bg_rgb: u32 = 0xFFFFFF,
    bg_gradient: bool = false,
    bg_rgb2: u32 = 0xFFFFFF,
    ink_rgb: u32 = 0x171717,
    accent_rgb: u32 = 0xC43E1C,
    clr_scheme: u32[6] = [0x2563EB, 0xEA580C, 0x64748B, 0xEAB308, 0x0EA5E9, 0x16A34A],
    title_font: u8[..48] = "Noto Sans CJK SC",
    body_font: u8[..48] = "Noto Sans CJK SC",
}

struct SlideTextRun {
    end: i64 = 0,
    font_px: f64 = 18.0,
    rgb: u32 = 0x172033,
    bold: bool = false,
    italic: bool = false,
    underline: bool = false,
    strike: bool = false,
    baseline: i64 = 0, // 1=superscript, -1=subscript, 0=normal
}

struct ColumnPoint {
    value: f64 = 0.0,
    category: u8[..48] = "",
    label: u8[..32] = "",
}

struct SlideElement {
    chart_start: i64 = 0,
    chart_end: i64 = 0,
    chart_kind: i64 = 0, // 0=column, 1=line, 2=pie, 3=area, 6=donut, 8=radar
    id: i64 = 0,
    slide_index: i64 = 0,
    kind: i64 = ELEM_TEXT,
    x: f64 = 80.0,
    y: f64 = 80.0,
    w: f64 = 320.0,
    h: f64 = 80.0,
    rotation_deg: i64 = 0,
    flip_h: bool = false,
    flip_v: bool = false,
    group_id: i64 = 0, // 0 = ungrouped
    z_order: i64 = 0,
    shape_geom: i64 = 0, // 0=rect, 1=roundRect, 2=ellipse, 3=rightArrow, 4=diamond, 5=triangle, 6=star5, 7=homePlate, 8=callout
    fill_rgb: u32 = 0xF5F5F5,
    fill_alpha: i64 = 255,
    fill_gradient: bool = false,
    fill_grad_horiz: bool = false,
    fill_rgb2: u32 = 0xFFFFFF,
    stroke_set: bool = false,
    stroke_rgb: u32 = 0x94A3B8,
    stroke_w_px: f64 = 0.0,
    stroke_dashed: bool = false,
    has_shadow: bool = false,
    align: i64 = 0, // 0=left, 1=center, 2=right
    v_align: i64 = 1, // 0=top, 1=center, 2=bottom
    pad_l: i64 = -1,
    pad_r: i64 = -1,
    pad_t: i64 = -1,
    pad_b: i64 = -1,
    line_spacing_pct: i64 = 120,
    para_gap_px: i64 = 0,
    tbl_col_weights: i64[12] = [0; 12],
    tbl_col_sum: i64 = 0,
    tbl_col_align: i64[12] = [0; 12], // 0=left, 1=center, 2=right
    tbl_cell_start: i64 = 0,
    tbl_cell_end: i64 = 0,
    tbl_rows: i64 = 0,
    tbl_cols: i64 = 0,
    media_off: i64 = 0,
    media_len: i64 = 0,
    crop_l: i64 = 0, // per-mille 0..900
    crop_t: i64 = 0,
    crop_r: i64 = 0,
    crop_b: i64 = 0,
    run_start: i64 = 0,
    run_end: i64 = 0,
    text: u8[..256] = "",
    alt_text: u8[..128] = "",
    link_url: u8[..128] = "",
}

struct SlideAnimation {
    slide_index: i64 = 0,
    element_id: i64 = 0,
    effect: i64 = ANIM_ENTRANCE_FADE,
    trigger: i64 = TRIG_ON_CLICK,
    duration_ms: i64 = 400,
}

struct SlideTableCell {
    row: i64 = 0,
    col: i64 = 0,
    col_span: i64 = 1,
    row_span: i64 = 1,
    h_merge: bool = false,
    v_merge: bool = false,
    fill_set: bool = false,
    fill_rgb: u32 = 0xFFFFFF,
    text_set: bool = false,
    text_rgb: u32 = 0x1E293B,
    bold: bool = false,
    align: i64 = 0, // 0=left, 1=center, 2=right
    text: u8[..96] = "",
}

struct SlideComment {
    id: i64 = 0,
    slide_index: i64 = 0,
    author: u8[..64] = "",
    text: u8[..256] = "",
    resolved: bool = false,
}

struct SlideItem {
    id: i64 = 0,
    layout: i64 = LAYOUT_TITLE_CONTENT,
    transition: i64 = TRANS_NONE,
    transition_ms: i64 = 400,
    advance_ms: i64 = 0,
    bg_override: bool = false,
    bg_rgb: u32 = 0xFFFFFF,
    bg_gradient: bool = false,
    bg_rgb2: u32 = 0xFFFFFF,
    notes: u8[..512] = "",
}

root struct PresentationDeck {
    stage_w: f64 = STAGE_W_16_9,
    stage_h: f64 = STAGE_H_16_9,
    view_mode: i64 = VIEW_NORMAL,
    play_started: i64 = -1,
    play_progress: i64 = 100,
    print_layout: i64 = PRINT_FULL_SLIDE,
    active_slide: i64 = 0,
    anim_step: i64 = 0,
    next_id: i64 = 1,
    next_group_id: i64 = 1,
    ime_composing: bool = false,
    dirty: bool = false,
    master: MasterTheme = MasterTheme { .. },
    slides: SlideItem[>..] = [],
    elements: SlideElement[>..] = [],
    media_pool: u8[>..] = [],
    points: ColumnPoint[>..] = [],
    text_runs: SlideTextRun[>..] = [],
    table_cells: SlideTableCell[>..] = [],
    animations: SlideAnimation[>..] = [],
    comments: SlideComment[>..] = [],
}

fn deck_init(d: PresentationDeck&) {
    d.stage_w = STAGE_W_16_9;
    d.stage_h = STAGE_H_16_9;
    d.view_mode = VIEW_NORMAL;
    d.print_layout = PRINT_FULL_SLIDE;
    d.active_slide = 0;
    d.anim_step = 0;
    d.next_id = 1;
    d.next_group_id = 1;
    d.ime_composing = false;
    d.dirty = false;
    d.master = MasterTheme { .. };
    d.slides.clear();
    d.elements.clear();
    d.media_pool.clear();
    d.points.clear();
    d.text_runs.clear();
    d.table_cells.clear();
    d.animations.clear();
    d.comments.clear();
}

fn normalize_deg(deg: i64) -> i64 {
    var r = deg % 360;
    if r < 0 { r += 360; }
    return r;
}

fn add_slide(d: PresentationDeck&, layout: i64) -> i64 {
    let idx = d.slides.len;
    let sid = d.next_id;
    d.next_id++;
    d.slides.push(SlideItem { id: sid, layout: layout, bg_rgb: d.master.bg_rgb, .. });
    // Populate master layout placeholders automatically
    if layout == LAYOUT_TITLE {
        add_element(d, idx, ELEM_TEXT, 80.0, 170.0, 800.0, 96.0, "单击此处添加标题");
        add_element(d, idx, ELEM_TEXT, 140.0, 290.0, 680.0, 60.0, "单击此处添加副标题");
    } else if layout == LAYOUT_TITLE_CONTENT {
        add_element(d, idx, ELEM_TEXT, 60.0, 40.0, 840.0, 64.0, "标题");
        add_element(d, idx, ELEM_TEXT, 60.0, 128.0, 840.0, 340.0, "正文内容");
    } else if layout == LAYOUT_TWO_CONTENT {
        add_element(d, idx, ELEM_TEXT, 60.0, 40.0, 840.0, 64.0, "双栏标题");
        add_element(d, idx, ELEM_TEXT, 60.0, 128.0, 400.0, 340.0, "左栏内容");
        add_element(d, idx, ELEM_TEXT, 500.0, 128.0, 400.0, 340.0, "右栏内容");
    }
    d.dirty = true;
    return idx;
}

fn add_element(d: PresentationDeck&, slide_idx: i64, kind: i64, x: f64, y: f64, w: f64, h: f64, text: const u8[:]) -> i64 {
    if slide_idx < 0 || slide_idx >= d.slides.len { return -1; }
    let id = d.next_id;
    d.next_id++;
    var el = SlideElement {
        id: id, slide_index: slide_idx, kind: kind,
        x: x, y: y, w: max(8.0, w), h: max(8.0, h),
        z_order: d.elements.len, ..
    };
    el.text.append(text[..min(text.len, 256)]);
    d.elements.push(el);
    d.dirty = true;
    return id;
}

fn rotate_element(d: PresentationDeck&, elem_id: i64, delta_deg: i64) -> bool {
    for i in d.elements.len {
        if d.elements[i].id == elem_id {
            var el = d.elements[i];
            let nd = normalize_deg(el.rotation_deg + delta_deg);
            if !policy::slide_rotation_deg_ok(nd) { return false; }
            el.rotation_deg = nd;
            d.elements[i] = el;
            d.dirty = true;
            return true;
        }
    }
    return false;
}

fn group_elements(d: PresentationDeck&, id1: i64, id2: i64) -> i64 {
    var i1 = -1; var i2 = -1;
    for i in d.elements.len {
        if d.elements[i].id == id1 { i1 = i; }
        if d.elements[i].id == id2 { i2 = i; }
    }
    if i1 < 0 || i2 < 0 || d.elements[i1].slide_index != d.elements[i2].slide_index { return 0; }
    let gid = d.next_group_id;
    d.next_group_id++;
    var e1 = d.elements[i1]; e1.group_id = gid; d.elements[i1] = e1;
    var e2 = d.elements[i2]; e2.group_id = gid; d.elements[i2] = e2;
    d.dirty = true;
    return gid;
}

fn ungroup(d: PresentationDeck&, gid: i64) -> i64 {
    if gid <= 0 { return 0; }
    var cnt = 0;
    for i in d.elements.len {
        if d.elements[i].group_id == gid {
            var el = d.elements[i];
            el.group_id = 0;
            d.elements[i] = el;
            cnt++;
        }
    }
    if cnt > 0 { d.dirty = true; }
    return cnt;
}

fn set_slide_transition(d: PresentationDeck&, slide_idx: i64, trans: i64, duration_ms: i64) -> bool {
    if slide_idx < 0 || slide_idx >= d.slides.len || !policy::slide_transition_ms_ok(duration_ms) { return false; }
    var s = d.slides[slide_idx];
    s.transition = trans;
    s.transition_ms = duration_ms;
    d.slides[slide_idx] = s;
    d.dirty = true;
    return true;
}

fn set_slide_notes(d: PresentationDeck&, slide_idx: i64, notes: const u8[:]) -> bool {
    if slide_idx < 0 || slide_idx >= d.slides.len { return false; }
    if notes.len > 512 { return false; }
    var s = d.slides[slide_idx];
    s.notes.clear();
    s.notes.append(notes);
    d.slides[slide_idx] = s;
    d.dirty = true;
    return true;
}

fn add_animation(d: PresentationDeck&, slide_idx: i64, elem_id: i64, effect: i64, trigger: i64, duration_ms: i64) -> bool {
    if slide_idx < 0 || slide_idx >= d.slides.len || !policy::slide_transition_ms_ok(duration_ms) { return false; }
    d.animations.push(SlideAnimation {
        slide_index: slide_idx, element_id: elem_id,
        effect: effect, trigger: trigger, duration_ms: duration_ms,
    });
    d.dirty = true;
    return true;
}

// IME-guarded slide deletion (Delete/Backspace MUST NOT delete a slide while Chinese IME is composing).
fn delete_slide_shortcut(d: PresentationDeck&, slide_idx: i64) -> bool {
    if !policy::ime_shortcut_allowed(d.ime_composing, false) { return false; }
    if slide_idx < 0 || slide_idx >= d.slides.len || d.slides.len <= 1 { return false; }
    // Rebuild slides & elements excluding slide_idx
    var new_slides: SlideItem[>..] = [];
    for i in d.slides.len {
        if i != slide_idx { new_slides.push(d.slides[i]); }
    }
    d.slides.clear();
    for s in new_slides { d.slides.push(s); }
    var new_elems: SlideElement[>..] = [];
    for el in d.elements {
        if el.slide_index == slide_idx { continue; }
        var copy = el;
        if copy.slide_index > slide_idx { copy.slide_index--; }
        new_elems.push(copy);
    }
    d.elements.clear();
    for e in new_elems { d.elements.push(e); }
    if d.active_slide >= d.slides.len { d.active_slide = d.slides.len - 1; }
    d.dirty = true;
    return true;
}

// Smart snap a dragged element against slide bounds and peer elements via koffice_geometry.
fn snap_drag_element(d: PresentationDeck&, elem_id: i64, cand_x: f64, cand_y: f64, guides_out: geom::SnapGuide[>..]&) -> bool {
    var target_idx = -1;
    for i in d.elements.len {
        if d.elements[i].id == elem_id { target_idx = i; break; }
    }
    if target_idx < 0 { return false; }
    let te = d.elements[target_idx];
    var boxes: geom::ElementBox[>..] = [];
    for i in d.elements.len {
        if d.elements[i].slide_index != te.slide_index { continue; }
        let p = d.elements[i];
        let px = if i == target_idx { cand_x } else { p.x };
        let py = if i == target_idx { cand_y } else { p.y };
        boxes.push(geom::ElementBox {
            id: p.id,
            x: (px * 100.0) / d.stage_w,
            y: (py * 100.0) / d.stage_h,
            w: (p.w * 100.0) / d.stage_w,
            h: (p.h * 100.0) / d.stage_h,
        });
    }
    var out_box = geom::ElementBox { .. };
    if !geom::snap_move(boxes[..], elem_id, 2.0, 2.0, out_box, guides_out) { return false; }
    var upd = d.elements[target_idx];
    upd.x = (out_box.x * d.stage_w) / 100.0;
    upd.y = (out_box.y * d.stage_h) / 100.0;
    d.elements[target_idx] = upd;
    d.dirty = true;
    return true;
}

// Count on-click animation steps on a given slide.
fn slide_click_steps(d: const PresentationDeck&, slide_idx: i64) -> i64 {
    var cnt = 0;
    for a in d.animations {
        if a.slide_index == slide_idx && a.trigger == TRIG_ON_CLICK { cnt++; }
    }
    return cnt;
}

// Slideshow / Presenter next step: advances on-click animations first, then moves to next slide.
fn slideshow_next(d: PresentationDeck&) -> bool {
    if d.slides.len == 0 { return false; }
    let steps = slide_click_steps(d, d.active_slide);
    if d.anim_step < steps {
        d.anim_step++;
        return true;
    }
    if d.active_slide + 1 < d.slides.len {
        d.active_slide++;
        d.anim_step = 0;
        return true;
    }
    return false;
}

// Compute effective slide background (inherits master bg unless overridden).
fn effective_bg(d: const PresentationDeck&, slide_idx: i64) -> u32 {
    if slide_idx < 0 || slide_idx >= d.slides.len { return d.master.bg_rgb; }
    return if d.slides[slide_idx].bg_override { d.slides[slide_idx].bg_rgb } else { d.master.bg_rgb };
}

// Export PresentationDeck slides into a valid OOXML .pptx opc::Book.
fn export_to_opc(d: const PresentationDeck&, out_bytes: u8[>..]&) -> bool {
    var blank: u8[>..] = [];
    if !markup::create_blank_pptx(blank) { return false; }
    var book = opc::Book { .. };
    if !opc::open(blank[..], book) { return false; }

    var sld_ids: u8[>..] = [];
    var rels_add: u8[>..] = [];
    var ct_add: u8[>..] = [];

    for si in d.slides.len {
        let snum = si + 1;
        let rid = str("rIdSld", snum);
        var sxml: u8[>..] = [];
        sxml.append("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><p:sld xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\"><p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>");
        var sp_id = 2;
        for el in d.elements {
            if el.slide_index != si { continue; }
            sxml.append("<p:sp><p:nvSpPr><p:cNvPr id=\""); format(sxml, sp_id);
            sxml.append("\" name=\"Shape "); format(sxml, sp_id);
            sxml.append("\"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr/><p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>");
            for ch in el.text[..] {
                if ch == '&' { sxml.append("&amp;"); }
                else if ch == '<' { sxml.append("&lt;"); }
                else if ch == '>' { sxml.append("&gt;"); }
                else { sxml.push(ch); }
            }
            sxml.append("</a:t></a:r></a:p></p:txBody></p:sp>");
            sp_id++;
        }
        sxml.append("</p:spTree></p:cSld></p:sld>");
        let spath = str("ppt/slides/slide", snum, ".xml");
        opc::set_part(book, spath[..], sxml[..]);

        sld_ids.append("<p:sldId id=\""); format(sld_ids, 256 + si);
        sld_ids.append("\" r:id=\""); sld_ids.append(rid[..]); sld_ids.append("\"/>");
        rels_add.append("<Relationship Id=\""); rels_add.append(rid[..]);
        rels_add.append("\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide\" Target=\"slides/slide");
        format(rels_add, snum); rels_add.append(".xml\"/>");
        ct_add.append("<Override PartName=\"/ppt/slides/slide"); format(ct_add, snum);
        ct_add.append(".xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slide+xml\"/>");
    }

    // Update presentation.xml
    let pxml = opc::read(book, "ppt/presentation.xml");
    let empty_lst = find(pxml, "<p:sldIdLst/>");
    if empty_lst >= 0 && d.slides.len > 0 {
        var np: u8[>..] = [];
        np.append(pxml[..empty_lst]);
        np.append("<p:sldIdLst>"); np.append(sld_ids[..]); np.append("</p:sldIdLst>");
        np.append(pxml[empty_lst + 13..]);
        opc::set_part(book, "ppt/presentation.xml", np[..]);
    }
    let rels = opc::read(book, "ppt/_rels/presentation.xml.rels");
    let rend = find(rels, "</Relationships>");
    if rend >= 0 && rels_add.len > 0 {
        var nr: u8[>..] = [];
        nr.append(rels[..rend]); nr.append(rels_add[..]); nr.append(rels[rend..]);
        opc::set_part(book, "ppt/_rels/presentation.xml.rels", nr[..]);
    }
    let ct = opc::read(book, "[Content_Types].xml");
    let cend = find(ct, "</Types>");
    if cend >= 0 && ct_add.len > 0 {
        var nc: u8[>..] = [];
        nc.append(ct[..cend]); nc.append(ct_add[..]); nc.append(ct[cend..]);
        opc::set_part(book, "[Content_Types].xml", nc[..]);
    }
    return opc::save_book(book, out_bytes);
}
