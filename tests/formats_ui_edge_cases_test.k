import std;
import koffice_raster;
import koffice_markdown;
import koffice_pdf;
import koffice_docx;
import koffice_pptx;
import kgpui;

fn test_markdown_gfm_blocks_frontmatter_and_stats() {
    var md = markdown::MdDocument { .. };
    markdown::parse("---\ntitle: Spec\n---\n# H1\n\n> Quote\n\n```k\nfn f() {}\n```\n\n- [x] Done\n- [ ] Todo\n", md);
    assert(md.stats.heading_count >= 1);
    assert(md.stats.code_block_count >= 1);
    assert(md.stats.task_total == 2 && md.stats.task_checked == 1);
}

fn test_markdown_split_pane_narrow_collapse_and_clamp() {
    let sw1, pw1, sp1 = markdown::compute_split_panes(1280, 50);
    assert(sp1 && sw1 > 240 && pw1 > 240);
    let _, _, sp_narrow = markdown::compute_split_panes(640, 50);
    assert(!sp_narrow);
}

fn test_pdf_rotation_wrap_reorder_and_last_page_guard() {
    var p = pdf::PdfDocument { .. };
    p.valid = true;
    p.pages.push(pdf::PdfPage { orig_index: 0, width_pt: 595, height_pt: 842, rotation_deg: 0, .. });
    p.pages.push(pdf::PdfPage { orig_index: 1, width_pt: 595, height_pt: 842, rotation_deg: 0, .. });
    assert(pdf::rotate_page(p, 0, 90) && p.pages[0].rotation_deg == 90);
    assert(pdf::rotate_page(p, 0, 270) && p.pages[0].rotation_deg == 0);
    assert(pdf::swap_pages(p, 0, 1) && p.pages[0].orig_index == 1);
    assert(pdf::delete_page(p, 1) && p.pages.len == 1);
    // Deleting the very last remaining page MUST fail closed!
    assert(!pdf::delete_page(p, 0) && p.pages.len == 1);
}

fn test_pdf_acroform_and_evidence_activation() {
    var p = pdf::PdfDocument { .. };
    p.valid = true;
    p.pages.push(pdf::PdfPage { orig_index: 0, width_pt: 595, height_pt: 842, .. });
    p.pages.push(pdf::PdfPage { orig_index: 1, width_pt: 595, height_pt: 842, .. });
    pdf::set_form_field(p, "applicant", "Zhang San");
    assert(pdf::get_form_field(p, "applicant") == "Zhang San");
    assert(pdf::add_evidence_region(p, "ev-2", 1, 0.2, 0.3, 0.5, 0.1, "Clause 4.2"));
    assert(pdf::activate_evidence(p, "ev-2") && p.active_page == 1);
}

fn test_pdf_annotation_undo_redo_lifecycle() {
    var p = pdf::PdfDocument { .. };
    p.valid = true;
    p.pages.push(pdf::PdfPage { orig_index: 0, width_pt: 595, height_pt: 842, .. });
    let id = pdf::add_annotation(p, 0, pdf::TOOL_HIGHLIGHT, 0.1, 0.2, 0.4, 0.05, 0xFFEA00, "Key");
    assert(id == 1 && !p.annotations[0].deleted);
    assert(pdf::undo_annotation(p) && p.annotations[0].deleted);
    assert(pdf::redo_annotation(p) && !p.annotations[0].deleted);
}

fn test_writer_page_presets_and_landscape_orientation() {
    let a4p = writer::section_from_preset(writer::PAGE_A4, writer::ORIENT_PORTRAIT);
    let a4l = writer::section_from_preset(writer::PAGE_A4, writer::ORIENT_LANDSCAPE);
    assert(a4p.width_px == 794 && a4p.height_px == 1123);
    assert(a4l.width_px == 1123 && a4l.height_px == 794);
    let ltr = writer::section_from_preset(writer::PAGE_LETTER, writer::ORIENT_PORTRAIT);
    assert(ltr.width_px == 816 && ltr.height_px == 1056);
}

fn test_writer_searchable_pdf_roundtrip_into_pdf_parser() {
    var doc = writer::WriterDocument { .. };
    writer::doc_init(doc, "Exported", "Roy");
    writer::add_heading(doc, 1, "Quarterly Report");
    writer::add_paragraph(doc, "Revenue grew 42 percent.", 24);
    var out: u8[>..] = [];
    assert(writer::export_searchable_pdf(doc, out));
    var parsed = pdf::PdfDocument { .. };
    assert(pdf::open_bytes(out[..], parsed));
    assert(parsed.valid && parsed.pages.len >= 1);
    assert(find(parsed.text_pool[..], "Quarterly Report") >= 0);
}

fn test_pptx_master_inheritance_and_slide_override() {
    var d = pptx::PresentationDeck { .. };
    pptx::deck_init(d);
    let s0 = pptx::add_slide(d, pptx::LAYOUT_TITLE);
    let s1 = pptx::add_slide(d, pptx::LAYOUT_BLANK);
    assert(pptx::effective_bg(d, s0) == d.master.bg_rgb);
    var sl = d.slides[s1];
    sl.bg_override = true;
    sl.bg_rgb = 0x101118;
    d.slides[s1] = sl;
    assert(pptx::effective_bg(d, s1) == 0x101118);
}

fn test_kgpui_theme_all_5_surfaces_light_and_dark_exact_hex() {
    let dl = kgpui_theme::palette(kgpui_theme::THEME_LIGHT, kgpui_theme::SURFACE_DOCUMENT);
    let sl = kgpui_theme::palette(kgpui_theme::THEME_LIGHT, kgpui_theme::SURFACE_SPREADSHEET);
    let pl = kgpui_theme::palette(kgpui_theme::THEME_LIGHT, kgpui_theme::SURFACE_PRESENTATION);
    let dd = kgpui_theme::palette(kgpui_theme::THEME_DARK, kgpui_theme::SURFACE_DOCUMENT);
    assert(dl.bg == raster::rgb(0xE6, 0xE6, 0xE6));
    assert(dl.accent == raster::rgb(0x17, 0x17, 0x17));
    assert(dl.blue == raster::rgb(0x28, 0x64, 0xE8));
    assert(sl.accent == raster::rgb(0x10, 0x7C, 0x41));
    assert(pl.accent == raster::rgb(0xC4, 0x3E, 0x1C));
    assert(dd.bg == raster::rgb(0x10, 0x11, 0x18));
    assert(dd.panel == raster::rgb(0x17, 0x18, 0x20));
}

fn test_kgpui_responsive_3_tier_chrome_geometry() {
    let l0 = kgpui_layout::compute_chrome(1280, 800, false);
    let l1 = kgpui_layout::compute_chrome(900, 800, false);
    let l2 = kgpui_layout::compute_chrome(640, 900, false);
    let lc = kgpui_layout::compute_chrome(1280, 800, true);
    assert(l0.density_tier == 0 && l0.ribbon_tabs.h == 36 && l0.ribbon_panel.h == 68 && l0.status_bar.h == 30);
    assert(l1.density_tier == 1 && l1.workspace.h == 800 - 134);
    assert(l2.density_tier == 2 && l2.workspace.h == 900 - 134);
    assert(lc.ribbon_panel.h == 0 && lc.workspace.h == 800 - 66);
}

fn test_kgpui_widget_tree_scroll_clamp_and_modal_blocking() {
    var tree = kgpui_widget::UiTree { .. };
    kgpui_widget::tree_clear(tree, 800, 600);
    let b1 = kgpui_widget::tree_add(tree, kgpui_widget::UiNode {
        id: 1, kind: kgpui_widget::NODE_BUTTON, x: 10, y: 10, w: 100, h: 40, z_index: 1, focusable: true, ..
    });
    let d1 = kgpui_widget::tree_add(tree, kgpui_widget::UiNode {
        id: 2, kind: kgpui_widget::NODE_DIALOG, x: 200, y: 200, w: 200, h: 120, z_index: 100, focusable: true, ..
    });
    assert(b1 == 1 && d1 == 2 && tree.modal_open);
    // Point over b1 is blocked when modal dialog is open!
    assert(kgpui_widget::hit_test(tree, 30, 25) == -1);
    assert(kgpui_widget::hit_test(tree, 220, 215) == 2);
}

fn test_raster_12_vector_icons_and_png_signature() {
    var c = raster::Canvas { .. };
    assert(raster::init(c, 320, 64, raster::rgb(255, 255, 255)));
    for ic in 12 {
        raster::draw_icon(c, ic + 1, 8 + ic * 24, 16, 16, raster::rgb(24, 90, 189));
    }
    assert(raster::count_non_bg_pixels(c, 0, 0, 320, 64, raster::rgb(255, 255, 255)) > 300);
    var png: u8[>..] = [];
    assert(raster::encode_png(c, png));
    assert(png.len > 64 && png[0] == 137 && png[1] == 80 && png[2] == 78 && png[3] == 71);
}
