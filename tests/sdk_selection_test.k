import std;
import koffice_docx;
import koffice_sdk;

fn test_sdk_sheet_pointer_selects_a_view_local_range_without_edits() {
    var rt = office::OfficeRuntime { .. };
    assert(office::initialize(rt) > 0);
    let sheet = office::create_document(rt,"xlsx");
    let first = office::create_editor(rt,sheet);
    let second = office::create_viewer(rt,sheet);
    assert(second > first && first > 0);
    var out: u8[>..] = [];
    assert(office::editor_selection(rt,first,out) == office::INVALID_HANDLE);
    assert(office::mount(rt,first,960,560) == 0 && office::mount(rt,second,700,450) == 0);
    let before = office::snapshot(rt,sheet);
    let count = rt.events.len;
    assert(office::editor_pointer(rt,first,sheet,0,350,220,0) == 0);
    assert(office::editor_selection(rt,first,out) == 0 && find(out[..],"\"address\":\"D3\"") > 0);
    assert(office::editor_pointer(rt,first,sheet,0,139,190,1) == 0);
    assert(rt.events.len == count+2 && rt.events[count+1].name[..] == "SelectionChanged");
    assert(rt.events[count+1].editor == first && rt.events[count+1].range_row == 1 && rt.events[count+1].range_col == 1);
    assert(office::editor_pointer(rt,first,sheet,0,139,190,1) == 0 && rt.events.len == count+2);
    assert(office::editor_selection(rt,second,out) == 0 && find(out[..],"\"address\":\"A1\"") > 0);
    assert(office::configure(rt,second,false,false,true) == 0);
    assert(office::editor_pointer(rt,second,sheet,0,350,145,0) == 0);
    assert(office::editor_selection(rt,second,out) == 0 && find(out[..],"\"address\":\"D3\"") > 0);
    assert(office::editor_pointer(rt,first,sheet,0,350,145,0) == office::INVALID_ARGUMENT);
    assert(office::editor_pointer(rt,first,sheet,0,350,530,0) == office::INVALID_ARGUMENT);
    assert(office::editor_pointer(rt,first,sheet,0,350,220,-1) == office::INVALID_ARGUMENT);
    assert(office::snapshot(rt,sheet)[..] == before[..]);
    assert(office::editor_pointer(rt,first,sheet,1,42,165,0) == office::STALE);
    let other = office::create_document(rt,"md");
    assert(office::set_session(rt,first,other) == 0);
    assert(office::editor_pointer(rt,first,sheet,0,42,165,0) == office::STALE);
    assert(office::editor_pointer(rt,first,other,0,42,165,0) == office::REJECTED);
    assert(office::editor_selection(rt,first,out) == office::REJECTED);
    assert(office::set_session(rt,first,sheet) == 0 && office::editor_selection(rt,first,out) == 0);
    assert(find(out[..],"\"address\":\"A1\"") > 0);
    assert(office::unmount(rt,first) == 0);
    assert(office::editor_pointer(rt,first,sheet,0,42,165,0) == office::INVALID_HANDLE);
}

fn test_sdk_pdf_navigation_isolated_readonly_and_revision_bound() {
    var source = writer::WriterDocument { .. };
    writer::doc_init(source,"Pages","Li");
    for i in 3 {
        if i > 0 { writer::add_page_break(source); }
        writer::add_paragraph(source,str("Page ",i+1)[..],28);
    }
    var raw: u8[>..] = [];
    assert(writer::export_searchable_pdf(source,raw));
    var rt = office::OfficeRuntime { .. };
    assert(office::initialize(rt) > 0);
    let session = office::open_bytes(rt,"pdf",raw[..],true);
    let view = office::create_viewer(rt,session);
    let other = office::create_editor(rt,session);
    assert(session > 0 && view > 0 && other > 0);
    assert(office::mount(rt,view,640,400) == 0 && office::mount(rt,other,1280,800) == 0);
    let before = office::snapshot(rt,session);
    let initial = rt.events.len;
    var out: u8[>..] = [];
    assert(office::editor_pointer(rt,view,session,0,515,18,0) == 0 && rt.events.len == initial);
    assert(office::editor_pointer(rt,view,session,0,625,18,1) == office::INVALID_ARGUMENT);
    assert(office::editor_pointer(rt,view,session,1,625,18,0) == office::STALE);
    assert(office::editor_pointer(rt,view,session,0,625,18,0) == 0);
    assert(office::editor_selection(rt,view,out) == 0 && find(out[..],"\"pageIndex\":1,\"pageCount\":3") > 0);
    assert(rt.events.len == initial+1 && rt.events[initial].editor == view && rt.events[initial].page_index == 1);
    assert(office::editor_selection(rt,other,out) == 0 && find(out[..],"\"pageIndex\":0") > 0);
    assert(office::resize(rt,view,1280,800) == 0);
    assert(office::editor_pointer(rt,view,session,0,1040,18,0) == 0);
    assert(office::editor_pointer(rt,view,session,0,1040,18,0) == 0 && rt.events.len == initial+2);
    assert(office::editor_selection(rt,view,out) == 0 && find(out[..],"\"pageIndex\":2") > 0);
    assert(office::editor_pointer(rt,view,session,0,940,18,0) == 0);
    assert(office::editor_pointer(rt,view,session,0,940,18,0) == 0);
    assert(office::editor_selection(rt,view,out) == 0 && find(out[..],"\"pageIndex\":0") > 0);
    assert(office::editor_pointer(rt,view,session,0,30,60,0) == office::INVALID_ARGUMENT);
    assert(office::editor_pointer(rt,view,session,0,1040,18,0) == 0);
    assert(office::editor_selection(rt,view,out) == 0 && find(out[..],"\"pageIndex\":1") > 0);
    assert(office::snapshot(rt,session)[..] == before[..]);
    assert(office::set_session(rt,view,session) == 0);
    assert(office::editor_selection(rt,view,out) == 0 && find(out[..],"\"pageIndex\":0") > 0);
}
