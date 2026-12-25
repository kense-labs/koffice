import std;
import koffice_docx;
import koffice_pdf;
import koffice_raster;
import kgpui;
import koffice_surface;

fn test_pdf_parse_search_acroform_annotations_and_undo_redo() {
    // Generate a real 2-page PDF via writer::export_searchable_pdf and open it in koffice_pdf
    var wdoc = writer::WriterDocument { .. };
    writer::doc_init(wdoc, "PDF Test", "Roy");
    writer::add_heading(wdoc, 1, "Chapter One Architecture");
    writer::add_paragraph(wdoc, "KOffice PDF Engine Search Target", 28);
    writer::add_page_break(wdoc);
    writer::add_heading(wdoc, 1, "Chapter Two Verification");
    writer::add_paragraph(wdoc, "Second Page Search Target", 28);

    var raw_pdf: u8[>..] = [];
    assert(writer::export_searchable_pdf(wdoc, raw_pdf));

    var pdoc = pdf::PdfDocument { .. };
    assert(pdf::open_bytes(raw_pdf[..], pdoc));
    assert(pdoc.valid && pdoc.pages.len == 2);

    // Reject corrupt / truncated PDF bytes
    var bad = pdf::PdfDocument { .. };
    assert(!pdf::open_bytes("not a pdf file at all", bad));

    // Full-text search across both pages
    var hits: pdf::PdfSearchHit[>..] = [];
    let nhits = pdf::search_text(pdoc, "Search Target", hits);
    assert(nhits == 2);
    assert(hits[0].page_index == 0 && hits[1].page_index == 1);

    // AcroForm field set/get
    pdf::set_form_field(pdoc, "signer_name", "Roy Lin");
    assert(pdf::get_form_field(pdoc, "signer_name") == "Roy Lin");

    // 5 annotation tools + delete + undo/redo
    let a1 = pdf::add_annotation(pdoc, 0, pdf::TOOL_HIGHLIGHT, 0.1, 0.2, 0.4, 0.04, 0xFFE566, "重点");
    let a2 = pdf::add_annotation(pdoc, 0, pdf::TOOL_FREETEXT, 0.2, 0.4, 0.3, 0.08, 0x2864E8, "批注说明");
    assert(a1 > 0 && a2 > 0 && pdf::active_annotation_count(pdoc) == 2);
    assert(pdf::delete_annotation(pdoc, a2));
    assert(pdf::active_annotation_count(pdoc) == 1);
    assert(pdf::undo_annotation(pdoc)); // restores a2
    assert(pdf::active_annotation_count(pdoc) == 2);
    assert(pdf::redo_annotation(pdoc)); // deletes a2 again
    assert(pdf::active_annotation_count(pdoc) == 1);
}

fn test_pdf_page_organizer_evidence_overlay_export_and_surface() {
    var wdoc = writer::WriterDocument { .. };
    writer::doc_init(wdoc, "Organizer", "Roy");
    writer::add_paragraph(wdoc, "Page One Body", 28);
    writer::add_page_break(wdoc);
    writer::add_paragraph(wdoc, "Page Two Body", 28);
    var raw_pdf: u8[>..] = [];
    assert(writer::export_searchable_pdf(wdoc, raw_pdf));

    var pdoc = pdf::PdfDocument { .. };
    assert(pdf::open_bytes(raw_pdf[..], pdoc));
    assert(pdoc.pages.len == 2);

    // Rotate (+90), reorder (swap 0 & 1), delete page 1, then refuse deleting last remaining page!
    assert(pdf::rotate_page(pdoc, 0, 90));
    assert(pdoc.pages[0].rotation_deg == 90);
    assert(!pdf::rotate_page(pdoc, 0, 45)); // non-right-angle rejected
    assert(pdf::swap_pages(pdoc, 0, 1));
    assert(pdoc.pages[1].rotation_deg == 90);
    assert(pdf::delete_page(pdoc, 0));
    assert(pdoc.pages.len == 1);
    assert(!pdf::delete_page(pdoc, 0)); // last page protected!

    // Zoom bounds
    assert(pdf::set_zoom(pdoc, 150) && pdoc.zoom_pct == 150);
    assert(!pdf::set_zoom(pdoc, 500));

    // PdfEvidenceOverlay
    assert(pdf::add_evidence_region(pdoc, "clause-3", 0, 0.1, 0.3, 0.8, 0.12, "关键条款"));
    assert(pdf::activate_evidence(pdoc, "clause-3"));
    assert(pdoc.evidence[0].active);

    // Export organized PDF & reopen cleanly
    var out_pdf: u8[>..] = [];
    assert(pdf::export_organized_pdf(pdoc, out_pdf));
    assert(find(out_pdf[..], "/Rotate 90") >= 0);
    var reopened = pdf::PdfDocument { .. };
    assert(pdf::open_bytes(out_pdf[..], reopened));
    assert(reopened.valid && reopened.pages.len == 1);

    // Controlled PdfSurface render (desktop 1280x800 + mobile 600x800 drawer hidden)
    var canvas = raster::Canvas { .. };
    let spec_d = koffice_surface::PdfSurfaceSpec { width: 1280, height: 800, theme_mode: kgpui_theme::THEME_LIGHT, .. };
    assert(koffice_surface::render_pdf_surface(canvas, spec_d, pdoc));
    let spec_m = koffice_surface::PdfSurfaceSpec { width: 600, height: 800, theme_mode: kgpui_theme::THEME_DARK, .. };
    assert(koffice_surface::render_pdf_surface(canvas, spec_m, pdoc));
    var png: u8[>..] = [];
    assert(raster::encode_png(canvas, png));
    assert(png.len > 100);
}
