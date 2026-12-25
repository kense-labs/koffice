import std;
import os;
import koffice_opc;
import koffice_raster;
import koffice_i18n;
import kgpui;
import koffice_ui;
import koffice_docx;
import koffice_formula;
import koffice_xlsx;
import koffice_pptx;
import koffice_markdown;
import koffice_pdf;
import koffice_surface;

fn test_desktop_workspace_multitab_io_script_and_overlays() {
    let doc_p = "/tmp/koffice_p6_sample.docx";
    let md_p = "/tmp/koffice_p6_notes.md";
    let xls_p = "/tmp/koffice_p6_budget.xlsx";
    let pdf_out = "/tmp/koffice_p6_exported.pdf";

    // Create real fixtures on disk
    var bdocx: u8[>..] = [];
    assert(markup::create_blank_docx(bdocx));
    assert(write_file_atomic(doc_p, bdocx[..]));

    var bxlsx: u8[>..] = [];
    assert(markup::create_blank_xlsx(bxlsx));
    assert(write_file_atomic(xls_p, bxlsx[..]));

    assert(write_file_atomic(md_p, "# KOffice Notes\n\nInitial line\n"));

    var ws = koffice_workspace::DesktopWorkspace { width: 1280, height: 800, .. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdoc = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };

    // Open 3 tabs simultaneously
    let t0 = koffice_workspace::open_tab_from_disk(ws, doc_p, doc, sheet, calc, deck, md, pdoc);
    let t1 = koffice_workspace::open_tab_from_disk(ws, md_p, doc, sheet, calc, deck, md, pdoc);
    let t2 = koffice_workspace::open_tab_from_disk(ws, xls_p, doc, sheet, calc, deck, md, pdoc);
    assert(t0 == 0 && t1 == 1 && t2 == 2 && ws.active_tab == 2);

    // Scripted UI journey on Spreadsheet tab (t2): set A1=15, A2=27, A3=SUM(A1:A2), save!
    let script_xls = "[{\"action\":\"set_cell\",\"row\":0,\"col\":0,\"number\":\"15\"},{\"action\":\"set_cell\",\"row\":1,\"col\":0,\"number\":\"27\"},{\"action\":\"set_cell\",\"row\":2,\"col\":0,\"formula\":\"SUM(A1:A2)\"},{\"action\":\"save\"}]";
    assert(koffice_workspace::exec_script_json(ws, script_xls, doc, sheet, calc, deck, md, pdoc, cm));
    assert(!ws.tabs[2].dirty && ws.tabs[2].save_count == 1);
    let v_a3 = formula::eval_coord(calc, 0, 2, 0, 0);
    assert(v_a3.kind == formula::VAL_NUMBER && v_a3.num > 41.9 && v_a3.num < 42.1);

    // Switch to Document tab (t0), run IME guard + commit + Find dialog + Escape + Save + Export PDF!
    assert(koffice_workspace::switch_tab(ws, 0));
    let script_doc = "[{\"action\":\"ime_start\"},{\"action\":\"ime_update\"},{\"action\":\"shortcut\",\"key\":\"z\",\"mods\":1},{\"action\":\"ime_commit\",\"text\":\"纯K桌面端写入段落\"},{\"action\":\"open_dialog\",\"kind\":1},{\"action\":\"export_pdf\",\"output\":\"/tmp/koffice_p6_exported.pdf\"}]";
    assert(koffice_workspace::exec_script_json(ws, script_doc, doc, sheet, calc, deck, md, pdoc, cm));
    assert(ws.tabs[0].dirty && ws.tabs[0].undo_depth == 1 && ws.tabs[0].redo_depth == 0);
    // Cross-tab isolation: tab 1 (Markdown) remained untouched & clean!
    assert(!ws.tabs[1].dirty && ws.tabs[1].content_gen == 0);
    // Guarded close: dirty tab 0 MUST refuse closing without discard confirmation!
    assert(!koffice_workspace::close_tab(ws, 0, false));
    // Clean tab 1 closes cleanly
    assert(koffice_workspace::close_tab(ws, 1, false));
    assert(ws.last_pdf_export_bytes > 120);

    // Render active tab with Find/Replace modal dialog open -> real glyph pixels!
    var frame = raster::Canvas { .. };
    assert(koffice_workspace::render_active_frame(ws, frame, doc, sheet, deck, md, pdoc, cm));
    let pal = kgpui_theme::palette(kgpui_theme::THEME_LIGHT, kgpui_theme::SURFACE_DOCUMENT);
    assert(raster::count_non_bg_pixels(frame, 0, 0, 1280, 104, pal.panel) > 200);
    assert(raster::count_non_bg_pixels(frame, 300, 200, 680, 400, pal.page_sheet) > 500);

    // Dismiss dialog via Escape, save DOCX back to disk, and reload to verify persistence!
    assert(koffice_workspace::exec_script_json(ws, "[{\"action\":\"dismiss_escape\"},{\"action\":\"save\"}]", doc, sheet, calc, deck, md, pdoc, cm));
    assert(!ws.tabs[0].dirty && ws.tabs[0].overlay.active_dialog == ui_dialogs::DIALOG_NONE);

    var reloaded_doc = writer::WriterDocument { .. };
    var raw_re: u8[>..] = [];
    assert(read_file(doc_p, raw_re));
    assert(koffice_workspace::load_docx_into_writer(raw_re[..], reloaded_doc));
    assert(reloaded_doc.blocks.len >= 1);
    assert(find(reloaded_doc.text_pool[..], "纯K桌面端写入段落") >= 0);

    // Verify exported PDF is parseable by pure-K pdf::open_bytes!
    var raw_pdf: u8[>..] = [];
    var parsed_pdf = pdf::PdfDocument { .. };
    assert(read_file(pdf_out, raw_pdf));
    assert(pdf::open_bytes(raw_pdf[..], parsed_pdf));
    assert(parsed_pdf.valid && parsed_pdf.pages.len >= 1);
}
