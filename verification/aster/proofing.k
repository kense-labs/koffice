// Replay the same desktop inputs and inspect the live Word draft before Apply.
import std;
import os;
import kgpui;
import koffice_ui;
import koffice_i18n;
import koffice_docx;
import koffice_formula;
import koffice_xlsx;
import koffice_pptx;
import koffice_markdown;
import koffice_pdf;
import koffice_surface;
import koffice_raster;

fn main() {
    let argv = args();
    assert(argv.len == 5);
    let path = argv[1];
    let width = if argv[2] == "420" { 420 } else { 1280 };
    assert(argv[2] == "420" || argv[2] == "1280");
    var open_steps: u8[>..] = [];
    var edit_steps: u8[>..] = [];
    let english = argv[4] == "en-US";
    assert(read_file(argv[3],open_steps) && (english || read_file(argv[4],edit_steps)));
    var ws = koffice_workspace::DesktopWorkspace { width:width,height:720,.. };
    if english { ws.locale = i18n::LOCALE_EN_US; }
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    var pdf_doc = pdf::PdfDocument { .. };
    assert(koffice_workspace::open_tab_from_disk(ws,path[..],doc,sheet,calc,deck,md,pdf_doc,cm) == 0);
    var fonts = kgpui_window::FontBundle { .. };
    var frame = raster::Canvas { .. };
    assert(kgpui_window::load_fonts(fonts,"assets/fonts") && kgpui_window::attach_fonts(frame,fonts));
    assert(koffice_workspace::exec_script_json(ws,open_steps[..],doc,sheet,calc,deck,md,pdf_doc,cm));
    assert(ws.tabs[0].overlay.active_dialog == word_proofing::DIALOG && ws.tabs[0].proofing.expanded);
    assert(koffice_workspace::render_active_frame(ws,frame,doc,sheet,calc,deck,md,pdf_doc,cm));
    let box = word_proofing::layout(width,720);
    let palette = kgpui_theme::palette(ws.theme_mode,ws.tabs[0].surface);
    let right = box.x+box.width;
    assert(box.x >= 0 && box.y >= 0 && right <= frame.width && box.buttons+46 <= frame.height);
    for y in [box.y,box.buttons+45] {
        for x in [box.x,right-1] {
            let border = raster::get_pixel(frame,x,y);
            assert(border.r == palette.line_strong.r && border.g == palette.line_strong.g && border.b == palette.line_strong.b);
        }
    }
    if english {
        let title = "Set proofing language";
        var reference = raster::Canvas { .. };
        assert(kgpui_window::attach_fonts(reference,fonts));
        assert(raster::init(reference,box.width,65,palette.panel));
        raster::draw_text(reference,16,14,title,15,palette.ink);
        let close = "Close";
        raster::draw_text(reference,box.width-40-raster::measure_canvas_text(reference,close,13)/2,11,close,13,palette.blue);
        // The new button overlaps the bottom of the previous title-only crop.
        // Keep comparing the entire crop and include the button and its label.
        raster::fill_rounded_rect(reference,box.width-102,35,86,26,5,palette.panel_strong);
        let button = "From style";
        raster::draw_text(reference,box.width-59-raster::measure_canvas_text(reference,button,12)/2,
                          40,button,12,palette.ink);
        var ink = 0;
        var button_ink = 0;
        var close_ink = 0;
        for y in 58 {
            for x in box.width-24 {
                if y+5 >= 39 && x+12 < box.width-104 { continue; }
                let want = raster::get_pixel(reference,x+12,y+5);
                let got = raster::get_pixel(frame,box.x+x+12,box.y+y+5);
                assert(got.r == want.r && got.g == want.g && got.b == want.b && got.a == want.a);
                if y+5 < 33 && x+12 >= box.width-68 && want.r != palette.panel.r { close_ink++; }
                if y+5 < 35 && (want.r != palette.panel.r || want.g != palette.panel.g || want.b != palette.panel.b) { ink++; }
                if y+5 >= 40 && y+5 < 55 && x+12 >= box.width-96 && x+12 < box.width-22 &&
                    (want.r != palette.panel_strong.r || want.g != palette.panel_strong.g || want.b != palette.panel_strong.b) {
                    button_ink++;
                }
            }
        }
        assert(ink > 100 && button_ink > 25);
        assert(close_ink > 40);
        let dismiss = """[{"action":"input","type":"click","x":794,"y":154}]""";
        assert(koffice_workspace::exec_script_json(ws,dismiss,doc,sheet,calc,deck,md,pdf_doc,cm));
        assert(ws.tabs[0].overlay.active_dialog == 0 && ws.tabs[0].proofing_owner == word_proofing::STATUS_BUTTON);
        assert(koffice_workspace::render_active_frame(ws,frame,doc,sheet,calc,deck,md,pdf_doc,cm));
        let edge = raster::get_pixel(frame,990,695);
        assert(edge.r == palette.blue.r && edge.g == palette.blue.g && edge.b == palette.blue.b);
        let activate = """[{"action":"input","type":"key","key":"Enter","mods":0}]""";
        assert(koffice_workspace::exec_script_json(ws,activate,doc,sheet,calc,deck,md,pdf_doc,cm));
        assert(ws.tabs[0].overlay.active_dialog == word_proofing::DIALOG && !ws.tabs[0].dirty);
        print(str(title,"|",close,"|returned"));
        return;
    }
    if width == 420 {
        // The field must actually toggle the list in both directions.
        let hit = """[{"action":"input","type":"click","x":210,"y":218}]""";
        for i in 2 {
            assert(koffice_workspace::exec_script_json(ws,hit,doc,sheet,calc,deck,md,pdf_doc,cm));
            assert(ws.tabs[0].overlay.active_dialog == word_proofing::DIALOG && ws.tabs[0].proofing.expanded == (i == 1));
        }
    }
    assert(koffice_workspace::exec_script_json(ws,edit_steps[..],doc,sheet,calc,deck,md,pdf_doc,cm));
    let draft = ws.tabs[0].proofing;
    let start = clock_ns();
    for i in 13 {
        if i > 0 { sleep_ms(25); }
        let hover = kgpui_input::UiEvent { kind:kgpui_input::EVT_MOUSE_MOVE, x:width/2+i, y:274, .. };
        koffice_workspace::dispatch_ui_event(ws,hover,doc,sheet,calc,deck,md,pdf_doc,cm);
        let t = ws.tabs[0];
        assert(t.overlay.active_dialog == word_proofing::DIALOG && !t.proofing.expanded && !t.proofing.invalid);
        assert(!t.dirty && t.undo_depth == 0 && t.save_count == 0);
        assert(t.proofing.text[..] == draft.text[..] && t.proofing.focus == draft.focus);
    }
    assert(clock_ns()-start >= 300000000);
    assert(koffice_workspace::render_active_frame(ws,frame,doc,sheet,calc,deck,md,pdf_doc,cm));
    // No option ink or selected row may remain after dismissal.
    for dy in box.rows*24 {
        for dx in box.width-32 {
            let pixel = raster::get_pixel(frame,box.x+16+dx,box.y+100+dy);
            assert(pixel.r == palette.panel.r && pixel.g == palette.panel.g && pixel.b == palette.panel.b);
        }
    }
    if draft.focus == word_proofing::STYLE_FOCUS {
        // Confirm that the focused control has a visible focus ring and
        // activates inheritance without implicitly committing the selection.
        for dx in 90 {
            let pixel = raster::get_pixel(frame,right-104+dx,box.y+33);
            assert(pixel.r == palette.blue.r && pixel.g == palette.blue.g && pixel.b == palette.blue.b);
        }
        let enter = """[{"action":"input","type":"key","key":"Enter"}]""";
        assert(koffice_workspace::exec_script_json(ws,enter,doc,sheet,calc,deck,md,pdf_doc,cm));
        assert(ws.tabs[0].proofing.inherit_style && ws.tabs[0].proofing.text.len == 0);
        assert(ws.tabs[0].overlay.active_dialog == word_proofing::DIALOG && !ws.tabs[0].dirty);
    }
    print(draft.text[..],"|",draft.focus,"|closed|13");
}
