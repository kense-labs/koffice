// KGPUI Unified Input Event Model & Deterministic JSON Script Parser
// (drives both interactive native window events and automated E2E UI journeys).
namespace kgpui_input;
import std;
import json;

const EVT_MOUSE_MOVE: i64 = 1;
const EVT_MOUSE_DOWN: i64 = 2;
const EVT_MOUSE_UP: i64 = 3;
const EVT_WHEEL: i64 = 4;
const EVT_KEY_DOWN: i64 = 5;
const EVT_TEXT_INPUT: i64 = 6;
const EVT_IME_PREEDIT: i64 = 7;
const EVT_IME_COMMIT: i64 = 8;
const EVT_IME_CANCEL: i64 = 9;
const EVT_RESIZE: i64 = 10;
const EVT_COMMAND: i64 = 11;
const EVT_RIGHT_CLICK: i64 = 12;

const MOD_NONE: i64 = 0;
const MOD_CMD: i64 = 1;
const MOD_CTRL: i64 = 2;
const MOD_SHIFT: i64 = 4;
const MOD_ALT: i64 = 8;

struct UiEvent {
    kind: i64 = 0,
    x: i64 = 0,
    y: i64 = 0,
    delta_y: i64 = 0,
    mods: i64 = 0,
    key: u8[..32] = "",
    text: u8[..256] = "",
}

root struct EventQueue {
    events: UiEvent[>..] = [],
}

fn ev_i64(n: json::Node?, fallback: i64) -> i64 {
    guard n else { return fallback; }
    match n.val {
        Int v => { return v.v; },
        _ => { return fallback; },
    }
}

// Parse JSON array of scripted UI events:
// [{"type":"click","x":40,"y":20},{"type":"ime_commit","text":"中文测试"},{"type":"key","key":"b","mods":1},{"type":"command","key":"save"}]
fn parse_script_json(raw: const u8[:], q: EventQueue&) -> bool {
    q.events.clear();
    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let root, jerr = json::parse(raw, nodes, buf);
    if jerr.len > 0 { return false; }

    let arr = json::member(root, "events");
    if arr {
        json::each(arr) { item =>
            push_json_event(item, q);
        }
    } else if root {
        json::each(root) { item =>
            push_json_event(item, q);
        }
    }
    return true;
}

fn push_json_event(item: json::Node&, q: EventQueue&) {
    let t, ok_t = json::as_string(json::member(item, "type"));
    if !ok_t { return; }
    var ev = UiEvent {
        x: ev_i64(json::member(item, "x"), 0),
        y: ev_i64(json::member(item, "y"), 0),
        delta_y: ev_i64(json::member(item, "deltaY"), 0),
        mods: ev_i64(json::member(item, "mods"), 0),
        ..
    };
    let k, ok_k = json::as_string(json::member(item, "key"));
    if ok_k { ev.key.append(k[..min(k.len, 32)]); }
    let tx, ok_tx = json::as_string(json::member(item, "text"));
    if ok_tx { ev.text.append(tx[..min(tx.len, 256)]); }

    if t == "move" { ev.kind = EVT_MOUSE_MOVE; }
    else if t == "click" || t == "mousedown" { ev.kind = EVT_MOUSE_DOWN; }
    else if t == "mouseup" { ev.kind = EVT_MOUSE_UP; }
    else if t == "wheel" { ev.kind = EVT_WHEEL; }
    else if t == "key" { ev.kind = EVT_KEY_DOWN; }
    else if t == "text" { ev.kind = EVT_TEXT_INPUT; }
    else if t == "ime_preedit" { ev.kind = EVT_IME_PREEDIT; }
    else if t == "ime_commit" { ev.kind = EVT_IME_COMMIT; }
    else if t == "ime_cancel" { ev.kind = EVT_IME_CANCEL; }
    else if t == "resize" { ev.kind = EVT_RESIZE; }
    else if t == "command" { ev.kind = EVT_COMMAND; }
    else if t == "right_click" || t == "contextmenu" { ev.kind = EVT_RIGHT_CLICK; }
    else { return; }
    q.events.push(ev);
}
