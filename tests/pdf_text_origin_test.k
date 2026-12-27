import std;
import kgpui;
import koffice_pdf;
import koffice_raster;
import koffice_surface;

fn test_pdf_begin_text_resets_relative_position_but_preserves_graphics_transform() {
    var doc = pdf::PdfDocument { .. };
    let stream = "BT 14 46 Td (First) Tj 6 -12 Td (Second) Tj ET q 2 0 0 2 10 20 cm BT 9 31 Td (Third) Tj ET Q BT 1 0 0 1 61 57 Tm (Fourth) Tj ET";
    let _,_ = pdf::parse_content_stream(stream,0,doc.text_pool,doc.draw_cmds,doc.cmd_text_pool);
    assert(doc.draw_cmds.len == 4);
    assert(doc.draw_cmds[0].x == 14.0 && doc.draw_cmds[0].y == 46.0);
    assert(doc.draw_cmds[1].x == 20.0 && doc.draw_cmds[1].y == 34.0);
    assert(doc.draw_cmds[2].x == 28.0 && doc.draw_cmds[2].y == 82.0);
    assert(doc.draw_cmds[3].x == 61.0 && doc.draw_cmds[3].y == 57.0);
}

fn test_pdf_relative_text_draws_on_page_and_thumbnail() {
    var doc = pdf::PdfDocument { valid:true,.. };
    doc.pages.push(pdf::PdfPage { width_pt:500,height_pt:500,.. });
    let stream = "BT /F1 12 Tf 50 450 Td (Top left paragraph) Tj ET";
    let _,_ = pdf::parse_content_stream(stream,0,doc.text_pool,doc.draw_cmds,doc.cmd_text_pool);
    let spec = koffice_surface::PdfSurfaceSpec { width:960,height:560,.. };
    var canvas = raster::Canvas { .. };
    var fonts = kgpui_window::FontBundle { .. };
    assert(kgpui_window::load_fonts(fonts,"assets/fonts") && kgpui_window::attach_fonts(canvas,fonts));
    assert(koffice_surface::render_pdf_surface(canvas,spec,doc));
    let white = raster::hex(0xffffff);
    // The square page fits exactly at 1:1. Text baseline is at (360,100).
    assert(raster::count_non_bg_pixels(canvas,360,88,130,18,white) > 0);
    // The same text lies inside the white preview, away from its border.
    assert(raster::count_non_bg_pixels(canvas,44,83,32,8,white) > 0);
}
