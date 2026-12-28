import std;
import kgpui;
import koffice_surface;

fn test_font_search_navigation_and_ime_isolation() {
    var d = word_fonts::Picker { open:true, .. };
    var ev = kgpui_input::UiEvent { kind:kgpui_input::EVT_KEY_DOWN, .. };
    ev.key.append("ArrowUp");
    assert(word_fonts::event(d,100,ev) == 0 && d.row == 4);
    ev.kind = kgpui_input::EVT_IME_PREEDIT;
    assert(word_fonts::event(d,100,ev) == 0 && d.composing);
    ev.kind = kgpui_input::EVT_KEY_DOWN;
    ev.key.clear();
    ev.key.append("Enter");
    assert(word_fonts::event(d,100,ev) == 0);
    ev.kind = kgpui_input::EVT_IME_COMMIT;
    ev.text.append("中文字体");
    assert(word_fonts::event(d,100,ev) == 0 && !d.composing && d.row == 0);
    var ids: i64[>..] = [];
    word_fonts::matches(d.query[..],ids);
    assert(ids.len == 1 && ids[0] == 1);
    ev.kind = kgpui_input::EVT_KEY_DOWN;
    assert(word_fonts::event(d,100,ev) == 2);
    ev.key.clear();
    ev.key.append("Backspace");
    assert(word_fonts::event(d,100,ev) == 0 && d.query[..] == "中文字");
    word_fonts::matches("NOTO SANS",ids);
    assert(ids.len == 3);
    word_fonts::matches("xyz",ids);
    assert(ids.len == 0);
    assert(word_fonts::popup_left(320,163) == 100 && word_fonts::popup_left(420,-220) == 4);
}
