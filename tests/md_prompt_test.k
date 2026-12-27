import std;
import koffice_surface;
import koffice_raster;
import kgpui;

fn edit_prompt(p: koffice_surface::MarkdownPrompt&, kind: i64, data: const u8[:], mods: i64 = 0) {
    var ev = kgpui_input::UiEvent { kind:kind, mods:mods, .. };
    if kind == kgpui_input::EVT_KEY_DOWN { ev.key.append(data); } else { ev.text.append(data); }
    let frame = raster::Canvas { .. };
    assert(koffice_surface::md_prompt_event(p,ev,320,720,frame) == 0);
}

fn test_link_selection_and_ime_composition() {
    var p = koffice_surface::MarkdownPrompt { .. };
    let key = kgpui_input::EVT_KEY_DOWN;
    let typing = kgpui_input::EVT_TEXT_INPUT;
    edit_prompt(p,typing,"https://example.org");
    edit_prompt(p,key,"Tab");
    edit_prompt(p,typing,"甲👩🏽‍💻é乙");
    edit_prompt(p,key,"ArrowLeft");
    edit_prompt(p,key,"Backspace");
    assert(p.label.draft[..] == "甲👩🏽‍💻乙");
    edit_prompt(p,key,"ArrowLeft",kgpui_input::MOD_SHIFT);
    edit_prompt(p,kgpui_input::EVT_IME_PREEDIT,"候选");
    assert(p.label.composing && p.label.draft[..] == "甲👩🏽‍💻乙");
    edit_prompt(p,key,"Tab");
    assert(!p.on_url);
    edit_prompt(p,kgpui_input::EVT_IME_CANCEL,"");
    assert(!p.label.composing && p.caret == 3 && p.anchor > p.caret);
    edit_prompt(p,kgpui_input::EVT_IME_COMMIT,"新");
    assert(p.label.draft[..] == "甲新乙" && p.caret == 6 && p.anchor == 6);
    edit_prompt(p,key,"Home");
    edit_prompt(p,key,"Delete");
    assert(p.label.draft[..] == "新乙");
    edit_prompt(p,key,"End",kgpui_input::MOD_SHIFT);
    edit_prompt(p,typing,"👩💻");
    edit_prompt(p,key,"ArrowLeft");
    edit_prompt(p,typing,"‍");
    assert(p.label.draft[..] == "👩‍💻" && p.caret == p.label.draft.len);
    edit_prompt(p,key,"Backspace");
    assert(p.label.draft.len == 0 && p.url.draft[..] == "https://example.org");
}

fn test_prompt_overflow_preserves_draft_and_selection() {
    var p = koffice_surface::MarkdownPrompt { .. };
    let key = kgpui_input::EVT_KEY_DOWN;
    let typing = kgpui_input::EVT_TEXT_INPUT;
    var full: u8[..256] = [];
    for _ in 256 { full.push('a'); }
    edit_prompt(p,typing,full[..]);
    edit_prompt(p,key,"ArrowLeft",kgpui_input::MOD_SHIFT);
    edit_prompt(p,typing,"字");
    assert(p.invalid && p.url.invalid && p.url.draft[..] == full[..] && p.caret == 255 && p.anchor == 256);
    edit_prompt(p,typing,"z");
    assert(!p.url.invalid && p.url.draft[255] == 'z');
    edit_prompt(p,key,"a",kgpui_input::MOD_CTRL);
    edit_prompt(p,typing,"line\nbreak");
    assert(p.invalid && p.url.draft.len == 256);
    edit_prompt(p,typing,"https://example.org");
    assert(!p.invalid && p.url.draft[..] == "https://example.org");
}

fn test_prompt_pointer_and_scroll_use_font_metrics() {
    var fonts = kgpui_window::FontBundle { .. };
    var c = raster::Canvas { .. };
    assert(kgpui_window::load_fonts(fonts,"assets/fonts") && kgpui_window::attach_fonts(c,fonts));
    var p = koffice_surface::MarkdownPrompt { .. };
    edit_prompt(p,kgpui_input::EVT_TEXT_INPUT,"https://example.org/合同/abcdefghijklmnopqrstuvwxyz/123456789");
    let x,y,w = koffice_surface::md_prompt_frame(320,720);
    let pal = kgpui_theme::palette(kgpui_theme::THEME_LIGHT,kgpui_theme::SURFACE_MARKDOWN);
    assert(raster::init(c,320,720,pal.bg));
    koffice_surface::md_prompt_render(c,320,720,p,pal,true);
    let pixel = raster::get_pixel(c,x+w-26,y+104);
    assert(pixel.r == pal.ink.r && pixel.g == pal.ink.g && pixel.b == pal.ink.b);
    var click = kgpui_input::UiEvent { kind:kgpui_input::EVT_MOUSE_DOWN, x:x+72, y:y+108, .. };
    assert(koffice_surface::md_prompt_event(p,click,320,720,c) == 0);
    assert(p.caret > 0 && p.caret < p.url.draft.len && p.anchor == p.caret);
    edit_prompt(p,kgpui_input::EVT_KEY_DOWN,"Home");
    click.x += raster::measure_canvas_text(c,"https://",14);
    assert(koffice_surface::md_prompt_event(p,click,320,720,c) == 0 && p.caret == 8);
    click.mods = kgpui_input::MOD_SHIFT;
    click.x = x+72;
    assert(koffice_surface::md_prompt_event(p,click,320,720,c) == 0 && p.anchor == 8 && p.caret == 0);
}
