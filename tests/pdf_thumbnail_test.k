import std;
import os;
import kgpui;
import koffice_docx;
import koffice_formula;
import koffice_markdown;
import koffice_pdf;
import koffice_pptx;
import koffice_raster;
import koffice_surface;
import koffice_ui;
import koffice_xlsx;

fn test_pdf_rail_layout_and_window_follow_available_viewport() {
    var doc = pdf::PdfDocument { valid:true, nav_open:true, .. };
    for i in 40 { doc.pages.push(pdf::PdfPage { .. }); }
    var spec = koffice_surface::PdfSurfaceSpec { width:1120, height:520, .. };
    let rail = koffice_surface::pdf_rail(spec,doc);
    assert(rail.width == 181 && rail.inset == 8 && rail.card_w == 133 && rail.card_h == 161);
    assert(rail.first == 0 && rail.count == 3);
    assert(koffice_surface::pdf_thumbnail_hit(rail,40,463) == 2);
    assert(koffice_surface::pdf_thumbnail_hit(rail,40,464) == -1);
    assert(koffice_surface::pdf_thumbnail_hit(rail,40,80) == 0);
    assert(koffice_surface::pdf_thumbnail_hit(rail,139,198) == 0);
    assert(koffice_surface::pdf_thumbnail_hit(rail,171,160) == -1);
    assert(koffice_surface::pdf_thumbnail_hit(rail,24,199) == -1);
    assert(koffice_surface::pdf_thumbnail_hit(rail,40,245) == 1);
    doc.active_page = 39;
    let last = koffice_surface::pdf_rail(spec,doc);
    assert(last.first == 38 && last.count == 2 && koffice_surface::pdf_thumbnail_hit(last,80,245) == 39);
    spec.width = 1121;
    let wide = koffice_surface::pdf_rail(spec,doc);
    assert(wide.width == 181 && wide.card_w == 133 && wide.card_h == 161);
    spec.width = 640;
    assert(koffice_surface::pdf_rail(spec,doc).width == 0);
    spec.width = 1120;
    doc.nav_open = false;
    assert(koffice_surface::pdf_rail(spec,doc).count == 0);
}

fn test_pdf_rail_shows_rotated_inactive_pages_at_document_zoom() {
    var doc = pdf::PdfDocument { valid:true, nav_open:true, zoom_pct:150, .. };
    doc.pages.push(pdf::PdfPage { width_pt:400,height_pt:600,.. });
    doc.pages.push(pdf::PdfPage { width_pt:400,height_pt:600,rotation_deg:90,.. });
    doc.draw_cmds.push(pdf::PdfDrawCmd { page_index:0,kind:pdf::DRAW_FILL_RECT,w:400.0,h:600.0,color_rgb:0xFF0000,.. });
    doc.draw_cmds.push(pdf::PdfDrawCmd { page_index:1,kind:pdf::DRAW_FILL_RECT,w:200.0,h:600.0,color_rgb:0x00CC00,.. });
    let spec = koffice_surface::PdfSurfaceSpec { width:955,height:500,theme_mode:kgpui_theme::THEME_DARK,.. };
    let rail = koffice_surface::pdf_rail(spec,doc);
    var canvas = raster::Canvas { dpr:2,.. };
    assert(koffice_surface::render_pdf_surface(canvas,spec,doc));
    let red = raster::hex(0xFF0000);
    let green = raster::hex(0x00CC00);
    var red_pixels = 0;
    var green_pixels = 0;
    for yy in canvas.height {
        for xx in rail.width*2 {
            let px = raster::get_pixel(canvas,xx,yy);
            if px.r == red.r && px.g == red.g && px.b == red.b { red_pixels++; }
            if px.r == green.r && px.g == green.g && px.b == green.b { green_pixels++; }
        }
    }
    assert(red_pixels > 0 && green_pixels > 0);
    assert(rail.width > 0 && rail.card_h > 0);
    assert(pdf::swap_pages(doc,0,1));
    assert(koffice_surface::render_pdf_surface(canvas,spec,doc));
    var swapped_red = 0;
    var swapped_green = 0;
    for yy in canvas.height {
        for xx in rail.width*2 {
            let px = raster::get_pixel(canvas,xx,yy);
            if px.r == red.r && px.g == red.g && px.b == red.b { swapped_red++; }
            if px.r == green.r && px.g == green.g && px.b == green.b { swapped_green++; }
        }
    }
    assert(swapped_red > 0 && swapped_green > 0);

}

fn test_thumbnail_pointer_events_navigate_without_creating_annotations() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-thumb-",folder));
    defer os::remove_dir_all(folder[..]);
    let path = str(folder[..],"/缩略图 test.pdf");
    var doc = writer::WriterDocument { .. };
    writer::doc_init(doc,"Pages","Li");
    for i in 3 {
        if i > 0 { writer::add_page_break(doc); }
        writer::add_paragraph(doc,str("Page ",i+1)[..],28);
    }
    var bytes: u8[>..] = [];
    assert(writer::export_searchable_pdf(doc,bytes) && write_file_atomic(path[..],bytes[..]));
    var ws = koffice_workspace::DesktopWorkspace { width:982,height:660,.. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var p = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    assert(koffice_workspace::open_tab_from_disk(ws,path[..],doc,sheet,calc,deck,md,p,cm) == 0);
    var canvas = raster::Canvas { .. };
    var fonts = kgpui_window::FontBundle { .. };
    assert(kgpui_window::load_fonts(fonts,"assets/fonts") && kgpui_window::attach_fonts(canvas,fonts));
    let spec = koffice_surface::PdfSurfaceSpec { width:ws.width,height:ws.height,.. };
    p.nav_open = true;
    assert(koffice_surface::render_pdf_surface(canvas,spec,p));
    // The second page is inactive and contains only text.
    assert(raster::count_non_bg_pixels(canvas,37,218,94,127,raster::hex(0xffffff)) > 0);
    p.active_tool = pdf::TOOL_FREETEXT;
    let rail0 = koffice_surface::pdf_rail(spec,p);
    let second_y = koffice_surface::PDF_RAIL_TOP + rail0.card_h + koffice_surface::PDF_RAIL_GAP + rail0.card_h/2;
    let second = str("[{\"action\":\"input\",\"type\":\"click\",\"x\":",rail0.width/2,",\"y\":",second_y,"}]");
    let gap_y = koffice_surface::PDF_RAIL_TOP + rail0.card_h + koffice_surface::PDF_RAIL_GAP/2;
    let gap = str("[{\"action\":\"input\",\"type\":\"click\",\"x\":",rail0.width/2,",\"y\":",gap_y,"}]");
    let gutter = str("[{\"action\":\"input\",\"type\":\"click\",\"x\":",rail0.width-2,",\"y\":",gap_y,"}]");
    assert(koffice_workspace::exec_script_json(ws,second,doc,sheet,calc,deck,md,p,cm));
    assert(p.active_page == 1 && ws.tabs[0].active_page == 1);
    assert(koffice_workspace::exec_script_json(ws,gap,doc,sheet,calc,deck,md,p,cm));
    assert(koffice_workspace::exec_script_json(ws,gutter,doc,sheet,calc,deck,md,p,cm));
    assert(p.active_page == 1 && ws.tabs[0].active_page == 1);
    ws.width = 1200;
    let wide_spec = koffice_surface::PdfSurfaceSpec { width:ws.width,height:ws.height,.. };
    let rail1 = koffice_surface::pdf_rail(wide_spec,p);
    let third_y = koffice_surface::PDF_RAIL_TOP + 2*(rail1.card_h+koffice_surface::PDF_RAIL_GAP) + rail1.card_h/2;
    let third = str("[{\"action\":\"input\",\"type\":\"click\",\"x\":",rail1.width/2,",\"y\":",third_y,"}]");
    assert(koffice_workspace::exec_script_json(ws,third,doc,sheet,calc,deck,md,p,cm));
    assert(p.active_page == 2 && ws.tabs[0].active_page == 2);
    assert(p.annotations.len == 0 && !p.dirty && !ws.tabs[0].dirty && ws.tabs[0].undo_depth == 0);
    var unchanged: u8[>..] = [];
    assert(read_file(path[..],unchanged) && unchanged[..] == bytes[..]);
}

fn test_pdf_fractional_color_channels_round_and_saturate_before_packing() {
    assert(pdf::pdf_rgb_from_floats(0.5,0.25,0.75) == 0x8040bf);
    assert(pdf::pdf_rgb_from_floats(-0.2,1.1,0.0) == 0x00ff00);
    assert(pdf::pdf_rgb_from_floats(1.0,0.0,1.0) == 0xff00ff);
}
