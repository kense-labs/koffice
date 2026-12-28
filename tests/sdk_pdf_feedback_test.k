import std;
import kgpui;
import koffice_sdk;
import koffice_surface;

fn save_label(rt: const office::OfficeRuntime&, editor: i64, fonts: const kgpui_window::FontBundle&) -> u8[>..] {
    var pixels: u8[>..] = [];
    var label: u8[>..] = [];
    assert(office::render(rt,editor,fonts,pixels) == 0 && pixels.len == 640*400*4);
    for y in 30 {
        let start = ((y+5)*640+8)*4;
        label.append(pixels[start..start+67*4]);
    }
    return label;
}

fn test_pdf_editor_rejects_stale_feedback_and_hides_it_from_viewers() {
    var rt = office::OfficeRuntime { .. };
    var data: u8[>..] = [];
    var out: u8[>..] = [];
    var fonts = kgpui_window::FontBundle { .. };
    assert(kgpui_window::load_fonts(fonts,"assets/fonts"));
    assert(office::initialize(rt) > 0 && read_file("tests/fixtures/pdf/ent_flate_vec_01.pdf",data));
    let doc = office::open_bytes(rt,"pdf",data[..]);
    assert(doc > 0);
    let edit = office::create_editor(rt,doc);
    let view = office::create_viewer(rt,doc);
    assert(office::mount(rt,edit,640,400) == 0 && office::mount(rt,view,640,400) == 0);
    let idle = save_label(rt,edit,fonts);
    let hidden = save_label(rt,view,fonts);
    assert(idle[..] != hidden[..]);
    assert(office::export_bytes(rt,doc,0,out) == 0 && office::acknowledge_save(rt,doc,0) == 0);
    let saved = save_label(rt,edit,fonts);
    assert(saved[..] != idle[..] && saved[..] != hidden[..]);
    assert(office::storage_bind(rt,doc,"v1") == 0 && save_label(rt,edit,fonts)[..] == idle[..]);
    let cmd = """{"action":"rotate_pdf","page":0,"delta":90}""";
    assert(office::execute(rt,doc,0,cmd) == 1);
    let first = office::storage_begin(rt,doc,1,"v1");
    assert(first > 0 && office::storage_export(rt,doc,first,out) == 0);
    assert(office::storage_finish(rt,doc,first,office::STORAGE_CONFLICT) == office::STORAGE_CONFLICT);
    let failed = save_label(rt,edit,fonts);
    assert(failed[..] != saved[..] && failed[..] != idle[..] && save_label(rt,view,fonts)[..] == hidden[..]);
    let retry = office::storage_begin(rt,doc,1,"v1");
    assert(retry > 0 && save_label(rt,edit,fonts)[..] == idle[..]);
    assert(office::storage_export(rt,doc,retry,out) == 0);
    assert(office::execute(rt,doc,1,cmd) == 2);
    assert(office::storage_finish(rt,doc,retry,0,"v2") == 0 && office::is_dirty(rt.sessions[0]));
    assert(save_label(rt,edit,fonts)[..] == idle[..]);
    let late = office::storage_begin(rt,doc,2,"v2");
    assert(late > 0 && office::set_readonly(rt,doc,true) == 0);
    assert(office::storage_finish(rt,doc,late,office::CANCELLED) == office::CANCELLED);
    assert(save_label(rt,edit,fonts)[..] == hidden[..]);
    assert(office::set_readonly(rt,doc,false) == 0 && save_label(rt,edit,fonts)[..] == idle[..]);
    let last = office::storage_begin(rt,doc,2,"v2");
    assert(last > 0 && office::storage_export(rt,doc,last,out) == 0);
    assert(office::storage_finish(rt,doc,last,0,"v3") == 0 && save_label(rt,edit,fonts)[..] == saved[..]);
    assert(office::unmount(rt,edit) == 0 && office::destroy_editor(rt,edit) == 0);
    assert(office::unmount(rt,view) == 0 && office::destroy_editor(rt,view) == 0);
    assert(office::close(rt,doc) == 0 && office::shutdown(rt) == 0);
}
