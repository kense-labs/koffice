import std;
import os;
import koffice_docx;
import koffice_opc;
import koffice_pptx;
import koffice_raster;
import kgpui;
import koffice_surface;

fn slide_desktop_canvas(c: raster::Canvas&, deck: const pptx::PresentationDeck&) {
    var font: u8[>..] = [];
    assert(read_file("assets/fonts/noto-sans-regular.ttf",font));
    assert(raster::init(c,1000,562,raster::hex(0xFFFFFF)));
    assert(raster::attach_ttf_font(c,font[..]));
    koffice_surface::slide_card(c,deck,0,0,0,1000,562,kgpui_theme::palette(kgpui_theme::THEME_LIGHT,kgpui_theme::SURFACE_PRESENTATION));
}

fn test_slide_text_render_after_save_and_reload() {
    var book = opc::Book { .. };
    var raw: u8[>..] = [];
    assert(markup::create_blank_pptx(raw) && opc::open(raw[..],book));
    assert(slide_save::apply(book,true,0,""));
    let shape = """
        <p:sp><p:nvSpPr><p:cNvPr id="2" name="Text"/><p:cNvSpPr txBox="1"/><p:nvPr/></p:nvSpPr>
          <p:spPr/><p:txBody><a:bodyPr/><a:p><a:pPr><a:defRPr sz="2400" b="1"><a:solidFill><a:srgbClr val="FF0000"/></a:solidFill></a:defRPr></a:pPr>
          <a:r><a:t>Large</a:t></a:r><a:br/><a:r><a:rPr sz="1200" i="true"><a:solidFill><a:srgbClr val="0000FF"/></a:solidFill></a:rPr><a:t>small</a:t></a:r></a:p>
          </p:txBody></p:sp>
    """;
    let page = str(opc::XML,"<p:sld xmlns:p=\"",markup::PPT_NS,"\" xmlns:a=\"",markup::DRAW_NS,
        "\"><p:cSld><p:spTree>",shape,"</p:spTree></p:cSld></p:sld>");
    assert(opc::set_part(book,"ppt/slides/slide1.xml",page[..]));
    var live = pptx::PresentationDeck { .. };
    assert(slide_import::load(book,live));
    assert(pptx::add_element(live,0,pptx::ELEM_TEXT,80.0,260.0,640.0,60.0,"A\nB") > 0);
    var before = raster::Canvas { .. };
    slide_desktop_canvas(before,live);
    assert(slide_save::apply(book,false,0,"A\nB"));
    assert(find(opc::read(book,"ppt/slides/slide1.xml"),shape) >= 0);
    var saved: u8[>..] = [];
    var deck = pptx::PresentationDeck { .. };
    assert(opc::save_book(book,saved) && koffice_workspace::load_pptx_into_deck(saved[..],deck));
    assert(deck.elements.len == 2 && deck.elements[0].text[..] == "Large\nsmall");
    assert(deck.elements[1].text[..] == "A\nB");
    var c = raster::Canvas { .. };
    slide_desktop_canvas(c,deck);
    assert(before.pixels[..] == c.pixels[..]);
    assert(deck.text_runs.len == 3);
    assert(deck.text_runs[0].bold && deck.text_runs[0].font_px == 32.0);
    assert(deck.text_runs[1].italic && deck.text_runs[1].font_px == 16.0);
    assert(deck.text_runs[2].rgb == 0x172033 && deck.text_runs[2].font_px == 18.0);
    var red = 0;
    var blue = 0;
    for dy in 84 {
        for dx in 400 {
            let px = raster::get_pixel(c,100+dx,56+dy);
            if px.r > px.b && dy < 52 { red++; }
            if px.b > px.r && dy >= 52 { blue++; }
        }
    }
    assert(red > 100 && blue > 20 && red > blue);
    let white = raster::hex(0xFFFFFF);
    assert(raster::count_non_bg_pixels(c,77,205,16,19,white) > 0);
    assert(raster::count_non_bg_pixels(c,77,227,16,19,white) > 0);
}

fn test_slide_text_clips_at_cluster_and_uses_font_metrics() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_pptx(bytes) && opc::open(bytes[..],book));
    var prefix: u8[>..] = [];
    for _ in 250 { prefix.push('x'); }
    let text = str(prefix[..],"👩🏽‍💻 tail");
    assert(slide_save::apply(book,true,0,text[..]));
    var deck = pptx::PresentationDeck { .. };
    assert(slide_import::load(book,deck));
    assert(deck.elements[0].text[..] == prefix[..] && deck.text_runs[0].end == 250);

    assert(koffice_surface::slide_font_px(18.0,860) == 15);
    assert(koffice_surface::slide_font_px(18.0,128) == 4);
    assert(koffice_surface::slide_font_px(18.0,1280) == 18);
    assert(koffice_surface::slide_font_px(1000.0,1000) == 144);
    var c = raster::Canvas { dpr: 2, .. };
    let white = raster::hex(0xFFFFFF);
    assert(raster::init(c,240,120,white));
    var font: u8[>..] = [];
    assert(read_file("assets/fonts/noto-sans-regular.ttf",font) && raster::attach_ttf_font(c,font[..]));
    let flags = "👩🏽‍💻";
    let w = raster::measure_canvas_text(c,flags,18);
    var runs: pptx::SlideTextRun[>..] = [];
    let sample = str("A",flags);
    // Enough space for a whole cluster, but never for A and the whole cluster.
    let width = w + (w*6+50)/94;
    koffice_surface::slide_text(c,sample[..],runs[..],1000,10,10,width,80,10,10,10+width,90);
    assert(raster::count_non_bg_pixels(c,20,56,2*width,44,white) > 0);
    assert(raster::count_non_bg_pixels(c,20,100,2*width,44,white) > 0);
    assert(raster::count_non_bg_pixels(c,20+width*2,0,60,240,white) == 0);
    var explicit = raster::Canvas { dpr: 2, .. };
    assert(raster::init(explicit,240,120,white) && raster::attach_ttf_font(explicit,font[..]));
    let with_break = str("A\r\n",flags);
    koffice_surface::slide_text(explicit,with_break[..],runs[..],1000,10,10,width,80,10,10,10+width,90);
    assert(explicit.pixels[..] == c.pixels[..]);
}

fn test_slide_rail_reveal_hits_drop_slots_and_hidden_rows() {
    let rail = koffice_surface::slide_rail(1280,800,false,10,0,9);
    assert(rail.start == 4 && rail.end == 10 && rail.add_top >= 0);
    assert(koffice_surface::slide_rail_hit(rail,49,rail.top) == rail.start);
    assert(koffice_surface::slide_rail_hit(rail,49,rail.top+93) == -1);
    assert(koffice_surface::slide_rail_hit(rail,49,rail.add_top) == koffice_surface::SLIDE_ADD);
    assert(koffice_surface::slide_rail_hit(rail,9,rail.add_top) == -1);
    assert(koffice_surface::slide_drop_slot(rail,51,rail.top+3) == rail.start);
    assert(koffice_surface::slide_drop_slot(rail,51,rail.top+90) == rail.start+1);
    assert(koffice_surface::slide_drop_slot(rail,51,rail.bottom-1) == rail.end);
    assert(koffice_surface::slide_drop_slot(rail,rail.width,rail.bottom-1) == -1);
    let first = koffice_surface::slide_rail(1280,800,false,10,4,0);
    assert(first.start == 0 && first.end == 6 && first.add_top < 0);
    assert(koffice_surface::slide_rail_hit(first,49,rail.add_top) == -1);
    let hidden = koffice_surface::slide_rail(390,650,false,2,0);
    assert(hidden.width == 0 && hidden.end == hidden.start && hidden.add_top < 0);
    assert(koffice_surface::slide_rail_hit(hidden,49,hidden.top+5) == -1);
}

fn test_slide_rail_compact_rows_and_slide_sorter_reveal_and_drop() {
    let rail = koffice_surface::slide_rail(768,800,false,2,0);
    assert(rail.width == 160 && rail.stride == 85 && rail.add_top == 295);
    assert(koffice_surface::slide_rail_hit(rail,5,205) == -1);
    assert(koffice_surface::slide_rail_hit(rail,5,206) == 1);
    assert(koffice_surface::slide_rail_hit(rail,31,295) == koffice_surface::SLIDE_ADD);
    assert(koffice_surface::slide_drop_slot(rail,10,255) == 2);
    let small = koffice_surface::slide_rail(640,812,false,18,15,17);
    assert(small.width == 0 && small.start == 0 && small.end == 0);

    let grid = koffice_surface::slide_sorter(1280,800,false,90,16,0,15);
    assert(grid.start == 4 && grid.end == 16 && grid.cols == 4);
    let x = grid.left+grid.column_stride;
    let y = grid.top+grid.row_stride;
    assert(koffice_surface::sorter_hit(grid,x,y) == 9);
    assert(koffice_surface::sorter_hit(grid,x-1,y) == -1);
    assert(koffice_surface::sorter_hit(grid,x,y-1) == -1);
    assert(koffice_surface::sorter_hit(grid,x+grid.width,y) == -1);
    assert(koffice_surface::sorter_hit(grid,x+1,y+1,true) == 9);
    assert(koffice_surface::sorter_hit(grid,x+grid.width-1,y+1,true) == 10);
    assert(koffice_surface::sorter_hit(grid,grid.left+grid.column_stride*4,y) == -1);
    let phone = koffice_surface::slide_sorter(375,812,false,90,3,0,0);
    assert(phone.cols == 2 && phone.start == 0 && phone.end == 3);
    assert(koffice_surface::sorter_hit(phone,235,172) == 1);
    assert(koffice_surface::sorter_hit(phone,235,172+phone.row_stride) == -1);
    assert(koffice_surface::slide_inches(1280.0)[..] == "13.33");
    assert(koffice_surface::slide_inches(720.0)[..] == "7.50");
}
