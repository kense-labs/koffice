import std;
import kgpui;
import koffice_collab;
import koffice_surface;

fn history_press(key: const u8[:]) -> kgpui_input::UiEvent {
    var ev = kgpui_input::UiEvent { kind: kgpui_input::EVT_KEY_DOWN, .. };
    ev.key.append(key);
    return ev;
}

fn test_history_select_confirm_and_cancel_when_room_changes() {
    var s = room::Client { role: room::OWNER, revision: 10, online: true, .. };
    var panel = version_history::Panel { .. };
    let toggle = kgpui_input::UiEvent { kind: kgpui_input::EVT_MOUSE_DOWN, x: 160, y: 233, .. };
    let enter = history_press("Enter");
    let down = history_press("ArrowDown");
    assert(version_history::event(panel,s,320,240,toggle) == version_history::HANDLED);
    assert(panel.open && panel.selected == 10);
    for i in 10 { assert(version_history::event(panel,s,320,240,down) == version_history::HANDLED); }
    assert(panel.selected == 0 && panel.skip > 0);
    assert(version_history::event(panel,s,320,240,enter) == version_history::HANDLED);
    assert(panel.confirm_at == 10);
    s.revision++;
    assert(version_history::event(panel,s,320,240,enter) == version_history::HANDLED);
    assert(panel.confirm_at == 11);
    s.role = 0;
    assert(version_history::event(panel,s,320,240,enter) == version_history::HANDLED);
    assert(panel.confirm_at == -1);
    s.role = room::OWNER;
    s.online = false;
    assert(version_history::event(panel,s,320,240,enter) == version_history::HANDLED);
    assert(panel.confirm_at == -1);
    s.online = true;
    let restore = kgpui_input::UiEvent { kind: kgpui_input::EVT_MOUSE_DOWN, x: 221, y: 180, .. };
    assert(version_history::event(panel,s,320,240,restore) == version_history::HANDLED);
    assert(version_history::event(panel,s,320,240,restore) == 0);
    assert(panel.confirm_at == -1);
    assert(version_history::event(panel,s,320,240,history_press("Escape")) == version_history::HANDLED && !panel.open);
}
