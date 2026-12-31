import std;
import json;
import koffice_session.desktop_script;

fn admitted_step(raw: const u8[:]) -> bool {
    var choices: desktop_script::Step[>..] = [];
    desktop_script::describe(choices);
    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let node,err = json::parse(raw,nodes,buf);
    assert(err.len == 0);
    guard node else { return false; }
    return desktop_script::valid(node,choices[..]);
}

fn test_desktop_script_cell_variants_preserve_optional_coordinates() {
    assert(admitted_step("""{"action":"set_cell","text":""}"""));
    assert(admitted_step("""{"action":"set_cell","number":"-3","row":1048575,"col":16383}"""));
    assert(admitted_step("""{"action":"set_cell","sheetName":"表","sheetIndex":0,"formula":"=A1"}"""));
    assert(admitted_step("""{"action":"switch_sheet","name":"表","index":0}"""));
    assert(!admitted_step("""{"action":"switch_sheet"}"""));
    assert(!admitted_step("""{"action":"set_cell","col":16384,"text":""}"""));
    assert(!admitted_step("""{"action":"set_cell","row":-1,"text":"A"}"""));
    assert(!admitted_step("""{"action":"set_cell","row":0,"row":2,"text":"B"}"""));
    assert(!admitted_step("""{"action":"set_cell","col":null,"text":"C"}"""));
    assert(!admitted_step("""{"action":"set_cell","text":"","formula":"=A1"}"""));
}

fn test_desktop_script_event_variants_check_widths_and_types() {
    assert(admitted_step("""{"action":"input","type":"wheel","deltaY":-1,"mods":255}"""));
    assert(admitted_step("""{"action":"input","type":"key","key":"Enter"}"""));
    assert(admitted_step("""{"action":"input","type":"ime_commit","text":"中文🙂"}"""));
    assert(admitted_step("""{"action":"resolve_comment","id":1,"resolved":false,"operationId":"done"}"""));
    assert(!admitted_step("""{"action":"input","type":"key","key":"","mods":1}"""));
    assert(!admitted_step("""{"action":"input","type":"key","key":"k","mods":256}"""));
    assert(!admitted_step("""{"action":"input","type":"wheel","deltaY":2147483648}"""));
    assert(!admitted_step("""{"action":"input","type":"click","x":"0","y":2}"""));
    assert(!admitted_step("""{"action":"resolve_comment","id":1,"resolved":"false"}"""));
    assert(!admitted_step("""{"action":"format_text","style":"bold","operationId":""}"""));
    assert(!admitted_step("""{"action":"input","type":"ime_cancel","text":"unused"}"""));
}

fn test_desktop_script_checks_word_positions_overlay_ids_and_shortcut_bits() {
    assert(admitted_step("""{"action":"select_text","paragraph":1,"start":0}"""));
    assert(!admitted_step("""{"action":"select_text","start":0}"""));
    assert(!admitted_step("""{"action":"select_text","paragraph":0,"start":0}"""));
    assert(!admitted_step("""{"action":"add_comment","paragraph":0,"text":"check"}"""));
    assert(admitted_step("""{"action":"open_dialog"}"""));
    assert(admitted_step("""{"action":"open_dialog","kind":6}"""));
    assert(!admitted_step("""{"action":"open_dialog","kind":7}"""));
    assert(!admitted_step("""{"action":"open_dialog","kind":0}"""));
    assert(admitted_step("""{"action":"open_pane","pane":3}"""));
    assert(!admitted_step("""{"action":"open_pane","pane":4}"""));
    assert(!admitted_step("""{"action":"input","type":"key","key":"s","mods":129}"""));
    assert(admitted_step("""{"action":"input","type":"key","key":"s","mods":15}"""));
    assert(!admitted_step("""{"action":"shortcut","key":"s","mods":8}"""));
    assert(admitted_step("""{"action":"shortcut","key":"s","mods":7}"""));
}

fn test_desktop_script_bounds_rectangles_before_any_save() {
    assert(!admitted_step("""{"action":"select_range","rows":0,"cols":2}"""));
    assert(admitted_step("""{"action":"select_range","rows":1,"cols":1024}"""));
    assert(!admitted_step("""{"action":"select_range","rows":1,"cols":1025}"""));
    // The second preflight check distinguishes area errors from field errors.
    assert(!desktop_script::range_area_ok(1024*2));
    assert(desktop_script::range_area_ok(64*16));
    assert(admitted_step("""{"action":"fill_range","rows":1024,"cols":2,"text":"a"}"""));
    assert(admitted_step("""{"action":"fill_range","rows":64,"cols":16,"text":"a"}"""));
}

fn test_review_and_pivot_request_shapes() {
    assert(admitted_step("""{"action":"decide_revision","id":0,"accept":false}"""));
    assert(!admitted_step("""{"action":"decide_revision","id":-1,"accept":true}"""));
    assert(!admitted_step("""{"action":"decide_revision","id":1,"accept":"false"}"""));
    assert(admitted_step("""{"action":"pivot_range","row":1,"col":2,"aggregate":"max"}"""));
    assert(!admitted_step("""{"action":"pivot_range","row":1,"col":16384,"aggregate":"max"}"""));
    assert(!admitted_step("""{"action":"pivot_range","row":1,"col":2}"""));
}
