import std;
import os;
import kgpui;
import koffice_ui;
import koffice_docx;
import koffice_formula;
import koffice_xlsx;
import koffice_pptx;
import koffice_markdown;
import koffice_pdf;
import koffice_surface;
import koffice_raster;

fn test_pdf_organizer_exports_preserve_source_and_refuse_collisions() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-pages-",folder));
    defer os::remove_dir_all(folder[..]);
    let path = str(folder[..],"/book.pdf");
    var doc = writer::WriterDocument { .. };
    // Three annotated, rotated pages from scripts/test_pdf_desktop.py.
    var bytes: u8[>..] = [];
    assert(read_file("tests/fixtures/pdf/organizer_export.pdf",bytes));
    assert(write_file_atomic(path[..],bytes[..]));
    var ws = koffice_workspace::DesktopWorkspace { width:1280,height:900,.. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    var p = pdf::PdfDocument { .. };
    let c = raster::Canvas { .. };
    assert(koffice_workspace::open_tab_from_disk(ws,path[..],doc,sheet,calc,deck,md,p,cm) == 0);
    assert(p.pages.len == 3);
    for i in 2 {
        let ev = kgpui_input::UiEvent { kind:kgpui_input::EVT_MOUSE_DOWN, x:540+96*i,y:265,.. };
        ws.tabs[0].pdf_organizer = true;
        assert(koffice_workspace::dispatch_canvas_event(ws,ev,doc,sheet,calc,deck,md,p,cm,c));
        assert(ws.tabs[0].pdf_organizer);
        assert(koffice_workspace::dispatch_canvas_event(ws,ev,doc,sheet,calc,deck,md,p,cm,c,true));
        assert(!ws.tabs[0].pdf_organizer && !ws.tabs[0].dirty && ws.tabs[0].undo_depth == 0);
        ws.tabs[0].pdf_organizer = true;
        assert(!koffice_workspace::dispatch_canvas_event(ws,ev,doc,sheet,calc,deck,md,p,cm,c,true));
        assert(ws.last_error[..] == "export_destination_exists");
    }
    let names: const u8[:][3] = ["-extracted","-part-1","-part-2"];
    for i in 3 {
        var part: u8[>..] = [];
        var saved = pdf::PdfDocument { .. };
        assert(read_file(str(folder[..],"/book",names[i],".pdf"),part));
        assert(pdf::open_bytes(part[..],saved));
        assert(saved.pages.len == (if i == 2 { 2 } else { 1 }));
    }
    var original: u8[>..] = [];
    assert(read_file(path[..],original) && original[..] == bytes[..]);
    p.active_page = 2;
    assert(!koffice_surface::pdf_organizer_enabled(koffice_surface::PDF_ORG_SPLIT,p,false));
    assert(!koffice_surface::pdf_organizer_enabled(koffice_surface::PDF_ORG_EXTRACT,p,true));
    assert(koffice_surface::pdf_organizer_hit(320,245,218,240) == koffice_surface::PDF_ORG_MERGE);
}

fn test_export_writer_inherited_resources() {
    var doc = writer::WriterDocument { .. };
    writer::doc_init(doc,"Export","Test");
    for i in 3 {
        if i > 0 { writer::add_page_break(doc); }
        writer::add_paragraph(doc,str("Page ",i+1),28);
    }
    var bytes: u8[>..] = [];
    var book = pdf::PdfDocument { .. };
    assert(writer::export_searchable_pdf(doc,bytes) && pdf::open_bytes(bytes[..],book));
    var part: u8[>..] = [];
    assert(pdf::export_pages(book,1,1,part));
    assert(find(part[..],"/BaseFont /Courier") >= 0);
    var reopened = pdf::PdfDocument { .. };
    assert(pdf::open_bytes(part[..],reopened) && reopened.pages.len == 1);
    assert(find(reopened.text_pool[..],"Page 2") >= 0);
}
