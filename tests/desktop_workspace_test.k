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
    let t0 = koffice_workspace::open_tab_from_disk(ws, doc_p, doc, sheet, calc, deck, md, pdoc, cm);
    let t1 = koffice_workspace::open_tab_from_disk(ws, md_p, doc, sheet, calc, deck, md, pdoc, cm);
    let t2 = koffice_workspace::open_tab_from_disk(ws, xls_p, doc, sheet, calc, deck, md, pdoc, cm);
    assert(t0 == 0 && t1 == 1 && t2 == 2 && ws.active_tab == 2);

    // Scripted UI journey on Spreadsheet tab (t2): set A1=15, A2=27, A3=SUM(A1:A2), save!
    let script_xls = "[{\"action\":\"set_cell\",\"row\":0,\"col\":0,\"number\":\"15\"},{\"action\":\"set_cell\",\"row\":1,\"col\":0,\"number\":\"27\"},{\"action\":\"set_cell\",\"row\":2,\"col\":0,\"formula\":\"SUM(A1:A2)\"},{\"action\":\"save\"}]";
    assert(koffice_workspace::exec_script_json(ws, script_xls, doc, sheet, calc, deck, md, pdoc, cm));
    assert(!ws.tabs[2].dirty && ws.tabs[2].save_count == 1);
    let v_a3 = formula::eval_coord(calc, 0, 2, 0, 0);
    assert(v_a3.kind == formula::VAL_NUMBER && v_a3.num > 41.9 && v_a3.num < 42.1);

    // Switch to Document tab (t0), run IME guard + commit + Find dialog + Escape + Save + Export PDF!
    assert(koffice_workspace::switch_tab(ws, 0, doc, sheet, calc, deck, md, pdoc, cm));
    let script_doc = "[{\"action\":\"ime_start\"},{\"action\":\"ime_update\"},{\"action\":\"shortcut\",\"key\":\"z\",\"mods\":1},{\"action\":\"ime_commit\",\"text\":\"纯K桌面端写入段落\"},{\"action\":\"open_dialog\",\"kind\":1},{\"action\":\"export_pdf\",\"output\":\"/tmp/koffice_p6_exported.pdf\"}]";
    assert(koffice_workspace::exec_script_json(ws, script_doc, doc, sheet, calc, deck, md, pdoc, cm));
    assert(ws.tabs[0].dirty && ws.tabs[0].undo_depth == 1 && ws.tabs[0].redo_depth == 0);
    // Cross-tab isolation: tab 1 (Markdown) remained untouched & clean!
    assert(!ws.tabs[1].dirty && ws.tabs[1].content_gen == 0);
    // Guarded close: dirty tab 0 MUST refuse closing without discard confirmation!
    assert(!koffice_workspace::close_tab(ws, 0, false, doc, sheet, calc, deck, md, pdoc, cm));
    // Clean tab 1 closes cleanly
    assert(koffice_workspace::close_tab(ws, 1, false, doc, sheet, calc, deck, md, pdoc, cm));
    assert(ws.last_pdf_export_bytes > 120);

    // Render active tab with Find/Replace modal dialog open -> real glyph pixels!
    var frame = raster::Canvas { .. };
    assert(koffice_workspace::render_active_frame(ws, frame, doc, sheet, calc, deck, md, pdoc, cm));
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

fn test_docx_session_isolation_history_and_disk_conflict() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-session-", folder));
    var ws = koffice_workspace::DesktopWorkspace { .. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdoc = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    var blank: u8[>..] = [];
    assert(markup::create_blank_docx(blank));
    let first = str(folder[..], "/一 号.docx");
    let second = str(folder[..], "/second.docx");
    assert(write_file_atomic(first[..], blank[..]));
    assert(write_file_atomic(second[..], blank[..]));
    assert(koffice_workspace::open_tab_from_disk(ws, first[..], doc, sheet, calc, deck, md, pdoc, cm) == 0);
    var input = kgpui_input::UiEvent { kind: kgpui_input::EVT_IME_COMMIT, .. };
    input.text.append("中文 & <test>");
    assert(koffice_workspace::dispatch_ui_event(ws, input, doc, sheet, calc, deck, md, pdoc, cm));
    var long_text: u8[>..] = [];
    for _ in 100 { long_text.append("世界"); }
    let script = str("[{\"action\":\"type_text\",\"text\":\"", long_text[..], "\"}]");
    assert(koffice_workspace::exec_script_json(ws, script[..], doc, sheet, calc, deck, md, pdoc, cm));
    assert(koffice_workspace::open_tab_from_disk(ws, second[..], doc, sheet, calc, deck, md, pdoc, cm) == 1);
    let change = """[{"action":"type_text","text":"second-only"},{"action":"save"},{"action":"switch_tab","index":0}]""";
    assert(koffice_workspace::exec_script_json(ws, change, doc, sheet, calc, deck, md, pdoc, cm));
    assert(find(doc.text_pool[..], "中文 & <test>") >= 0);
    assert(find(doc.text_pool[..], "second-only") < 0);
    assert(find(doc.text_pool[..], long_text[..]) >= 0);
    assert(ws.tabs[0].undo_depth == 2 && !ws.tabs[1].dirty);
    assert(koffice_workspace::save_active_to_disk(ws, sheet, deck, pdoc));
    var saved: u8[>..] = [];
    assert(read_file(first[..], saved));
    var reload = writer::WriterDocument { .. };
    assert(koffice_workspace::load_docx_into_writer(saved[..], reload));
    assert(find(reload.text_pool[..], "中文 & <test>") >= 0);
    assert(find(reload.text_pool[..], long_text[..]) >= 0);
    let undo = """[{"action":"shortcut","key":"z"},{"action":"shortcut","key":"z"}]""";
    assert(koffice_workspace::exec_script_json(ws, undo, doc, sheet, calc, deck, md, pdoc, cm));
    assert(ws.tabs[0].dirty && ws.tabs[0].redo_depth == 2);
    assert(koffice_workspace::save_active_to_disk(ws, sheet, deck, pdoc));
    var reverted: u8[>..] = [];
    assert(read_file(first[..], reverted) && reverted[..] == blank[..]);
    var redo = kgpui_input::UiEvent { kind: kgpui_input::EVT_KEY_DOWN, mods: kgpui_input::MOD_CMD | kgpui_input::MOD_SHIFT, .. };
    redo.key.append("z");
    assert(koffice_workspace::dispatch_ui_event(ws, redo, doc, sheet, calc, deck, md, pdoc, cm));
    assert(koffice_workspace::dispatch_ui_event(ws, redo, doc, sheet, calc, deck, md, pdoc, cm));
    assert(koffice_workspace::save_active_to_disk(ws, sheet, deck, pdoc));
    assert(koffice_workspace::save_active_to_disk(ws, sheet, deck, pdoc));
    var resaved: u8[>..] = [];
    assert(read_file(first[..], resaved) && resaved[..] == saved[..]);
    let extra = """[{"action":"type_text","text":"pending"}]""";
    assert(koffice_workspace::exec_script_json(ws, extra, doc, sheet, calc, deck, md, pdoc, cm));
    var other: u8[>..] = [];
    assert(read_file(second[..], other));
    assert(write_file_atomic(first[..], other[..]));
    assert(!koffice_workspace::save_active_to_disk(ws, sheet, deck, pdoc));
    assert(ws.last_error[..] == "file_changed_on_disk" && ws.tabs[0].dirty);
    var final_bytes: u8[>..] = [];
    assert(read_file(first[..], final_bytes) && final_bytes[..] == other[..]);
    assert(koffice_workspace::switch_tab(ws, 1, doc, sheet, calc, deck, md, pdoc, cm));
    assert(find(doc.text_pool[..], "second-only") >= 0 && find(doc.text_pool[..], "pending") < 0);
    assert(koffice_workspace::switch_tab(ws, 0, doc, sheet, calc, deck, md, pdoc, cm));
    assert(find(doc.text_pool[..], "pending") >= 0);
    assert(os::remove_dir_all(folder[..]));
}

fn test_markdown_and_sheet_native_session_isolation() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-session-", folder));
    var ws = koffice_workspace::DesktopWorkspace { .. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdoc = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    let first = str(folder[..], "/a.md");
    let second = str(folder[..], "/b.md");
    assert(write_file_atomic(first[..], "# A"));
    assert(write_file_atomic(second[..], "# B"));
    assert(koffice_workspace::open_tab_from_disk(ws, first[..], doc, sheet, calc, deck, md, pdoc, cm) == 0);
    assert(koffice_workspace::open_tab_from_disk(ws, second[..], doc, sheet, calc, deck, md, pdoc, cm) == 1);
    let steps = """[{"action":"type_text","text":"bees"},{"action":"switch_tab","index":0},{"action":"type_text","text":"ants"},{"action":"save"}]""";
    assert(koffice_workspace::exec_script_json(ws, steps, doc, sheet, calc, deck, md, pdoc, cm));
    var native_click = kgpui_input::UiEvent { kind: kgpui_input::EVT_MOUSE_DOWN, x: 190, y: 12, .. };
    assert(koffice_workspace::dispatch_ui_event(ws, native_click, doc, sheet, calc, deck, md, pdoc, cm));
    assert(ws.active_tab == 1 && ws.md_source[..] == "# B\nbees\n");
    assert(koffice_workspace::save_active_to_disk(ws, sheet, deck, pdoc));
    var a: u8[>..] = [];
    var b: u8[>..] = [];
    assert(read_file(first[..], a) && a[..] == "# A\nants\n");
    assert(read_file(second[..], b) && b[..] == "# B\nbees\n");

    var blank: u8[>..] = [];
    assert(markup::create_blank_xlsx(blank));
    let p1 = str(folder[..], "/a.xlsx");
    let p2 = str(folder[..], "/b.xlsx");
    assert(write_file_atomic(p1[..], blank[..]) && write_file_atomic(p2[..], blank[..]));
    assert(koffice_workspace::open_tab_from_disk(ws, p1[..], doc, sheet, calc, deck, md, pdoc, cm) == 2);
    // B2 in the expanded spreadsheet at 1x logical coordinates.
    native_click.x = 187;
    native_click.y = 202;
    assert(koffice_workspace::dispatch_ui_event(ws, native_click, doc, sheet, calc, deck, md, pdoc, cm));
    var input = kgpui_input::UiEvent { kind: kgpui_input::EVT_TEXT_INPUT, .. };
    input.text.append("75");
    assert(koffice_workspace::dispatch_ui_event(ws, input, doc, sheet, calc, deck, md, pdoc, cm));
    assert(formula::find_cell(calc, 0, 1, 1) >= 0);
    assert(koffice_workspace::open_tab_from_disk(ws, p2[..], doc, sheet, calc, deck, md, pdoc, cm) == 3);
    assert(formula::find_cell(calc, 0, 1, 1) < 0);
    let change = """[{"action":"set_cell","row":0,"col":0,"number":"23"},{"action":"save"},{"action":"switch_tab","index":2},{"action":"save"}]""";
    assert(koffice_workspace::exec_script_json(ws, change, doc, sheet, calc, deck, md, pdoc, cm));
    assert(formula::find_cell(calc, 0, 0, 0) < 0);
    assert(sheet.active_row == 1 && sheet.active_col == 1);
    assert(koffice_workspace::open_tab_from_disk(ws, p1[..], doc, sheet, calc, deck, md, pdoc, cm) == 4);
    let value = formula::eval_coord(calc, 0, 1, 1, 0);
    assert(value.kind == formula::VAL_NUMBER && value.num == 75.0);
    let bad = """[{"action":"switch_tab","index":88},{"action":"type_text","text":"wrong tab"}]""";
    assert(!koffice_workspace::exec_script_json(ws, bad, doc, sheet, calc, deck, md, pdoc, cm));
    assert(!ws.tabs[4].dirty);
    assert(os::remove_dir_all(folder[..]));
}

fn test_slide_selection_persists_across_edit_save_and_reopen() {
    var folder: u8[>..] = [];
    assert(os::create_temp_dir("koffice-slides-", folder));
    let path = str(folder[..], "/slides.pptx");
    var data: u8[>..] = [];
    assert(markup::create_blank_pptx(data) && write_file_atomic(path[..], data[..]));
    var ws = koffice_workspace::DesktopWorkspace { .. };
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdoc = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    assert(koffice_workspace::open_tab_from_disk(ws, path[..], doc, sheet, calc, deck, md, pdoc, cm) == 0);
    let actions = """[{"action":"add_slide","text":"一"},{"action":"add_slide","text":"二"}]""";
    assert(koffice_workspace::exec_script_json(ws, actions, doc, sheet, calc, deck, md, pdoc, cm));
    assert(deck.active_slide == 1);
    let click = kgpui_input::UiEvent { kind: kgpui_input::EVT_MOUSE_DOWN, x: 60, y: 149, .. };
    assert(koffice_workspace::dispatch_ui_event(ws, click, doc, sheet, calc, deck, md, pdoc, cm));
    assert(deck.active_slide == 0);
    let edit = """[{"action":"type_text","text":"<&>"},{"action":"save"}]""";
    assert(koffice_workspace::exec_script_json(ws, edit, doc, sheet, calc, deck, md, pdoc, cm));
    assert(koffice_workspace::open_tab_from_disk(ws, path[..], doc, sheet, calc, deck, md, pdoc, cm) == 1);
    assert(deck.slides.len == 2 && deck.elements.len == 3);
    assert(deck.elements[1].slide_index == 0 && deck.elements[1].text[..] == "<&>");
    assert(deck.elements[2].slide_index == 1 && deck.elements[2].text[..] == "二");
    assert(os::remove_dir_all(folder[..]));
}
