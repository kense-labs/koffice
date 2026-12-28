// KOffice Multi-Tab Desktop Workspace Engine with Real Disk File I/O,
// Interactive Scripted Action Execution, IME Guard, Undo/Redo, Overlays, and Live Rendering.
namespace koffice_workspace;
import std;
import dictionary;
import os;
import json;
import crypto;
import encoding.xml;
import text.unicode;
import koffice_policy;
import koffice_grapheme;
import koffice_collab;
import koffice_session;
import koffice_session.desktop_script;
import koffice_session.file_output;
import .review_panel;
import .text_files;
import .ods;
import .xls;
import .save_recovery;
import .pdf_output;
import .version_history;
import koffice_opc;
import koffice_xml;
import koffice_raster;
import koffice_i18n;
import kgpui;
import kgpui.native_host;
import koffice_ui;
import koffice_docx;
import koffice_formula;
import koffice_xlsx;
import koffice_pptx;
import koffice_markdown;
import koffice_pdf;
import .office_ribbon;
import .word_tabs;
import .dialog_motion;
import .proofing;
import .word_fonts;
import .sheet_ribbon;
import .sheet_format;
import .document_surface;
import .spreadsheet_surface;
import .presentation_surface;
import .workspace_presentation;
import .workspace_tabs;
import .workspace_cell;
import .workspace_pdf_pages;
import .markdown_surface;
import .md_prompt;
import .pdf_surface;
import .overlay_render;

// K root owners cannot be nested. Store each session's source and command
// chain separately and project the selected session into these editor roots.
const EDIT_TEXT: i64 = 1;
const EDIT_NUMBER: i64 = 2;
const EDIT_FORMULA: i64 = 3;
const EDIT_SLIDE: i64 = 4;
const EDIT_ROTATE: i64 = 5;
const EDIT_COMMENT: i64 = 6;
const EDIT_REPLY: i64 = 7;
const EDIT_RESOLVE: i64 = 8;

const EDIT_MARKDOWN: i64 = 17;
const EDIT_PDF_SWAP: i64 = 18;
const EDIT_PDF_DELETE: i64 = 19;
const EDIT_ALIGNMENT: i64 = 20;
const EDIT_PDF_INSERT: i64 = 21;
const EDIT_DUPLICATE_SLIDE: i64 = 22;
const EDIT_DELETE_SLIDE: i64 = 23;
const EDIT_MOVE_SLIDE: i64 = 24;
const EDIT_SPLIT_PARAGRAPH: i64 = 25;
const EDIT_JOIN_PREVIOUS: i64 = 26;
const EDIT_JOIN_NEXT: i64 = 27;
const EDIT_PASTE_SLIDE: i64 = 28;
const EDIT_PDF_MERGE: i64 = 29;
const EDIT_HEADING: i64 = 30;
const EDIT_PDF_REORDER: i64 = 31;
const EDIT_PDF_REMOVE: i64 = 32;
const EDIT_PDF_TURN: i64 = 33;
const EDIT_PROOFING: i64 = 34;
const EDIT_FONT: i64 = 35;

struct Edit {
    pages: PdfSelection = PdfSelection { .. },
    slide_copy: SlideCopy = SlideCopy { .. },
    local_word: bool = false,
    pdf_placeholder: bool = false,
    pdf_id: i64 = 0,
    pdf_x: f64 = 0.15,
    pdf_y: f64 = 0.25,
    before_anchor: i64 = -1,
    before_head: i64 = -1,
    after_anchor: i64 = -1,
    after_head: i64 = -1,
    kind: i64 = EDIT_TEXT,
    sheet_id: i64 = -1,
    row: i64 = 0,
    col: i64 = 0,
    delta: i64 = 0,
    author: u8[..64] = "",
    off: i64 = 0,
    size: i64 = 0,
    previous: i64 = -1,
    next: i64 = -1,
}

struct TabEntry {
    format_focus: bool = false,
    cell_input: koffice_surface::CellInput = koffice_surface::CellInput { .. },
    sheet_origin: koffice_surface::SheetOrigin = koffice_surface::SheetOrigin { .. },
    pdf_readonly: bool = false,
    pdf_save_failed: bool = false,
    pdf_host_saved: bool = false,
    pdf_organizer: bool = false,
    pdf_confirm: bool = false,
    pdf_search: koffice_surface::PdfSearch = koffice_surface::PdfSearch { .. },
    pdf_anchor: i64 = -1,
    pdf_caret: i64 = -1,
    pdf_id: i64 = 0,
    pdf_x: f64 = 0.15,
    pdf_y: f64 = 0.25,
    text_format: i64 = 0,
    caret_paragraph: i64 = 0,
    caret_byte: i64 = 0,
    anchor_byte: i64 = 0,
    review: koffice_surface::ReviewInput = koffice_surface::ReviewInput { .. },
    open: bool = true,
    surface: i64 = kgpui_theme::SURFACE_DOCUMENT,
    path_off: i64 = 0,
    path_len: i64 = 0,
    source_off: i64 = 0,
    source_len: i64 = 0,
    disk_path: u8[32] = [0; 32],
    disk_revision: u8[32] = [0; 32],
    first: i64 = -1,
    cursor: i64 = -1,
    saved_cursor: i64 = -1,
    active_sheet: i64 = 0,
    active_row: i64 = 0,
    active_col: i64 = 0,
    range_row: i64 = 0,
    range_col: i64 = 0,
    dirty: bool = false,
    content_gen: i64 = 0,
    saved_gen: i64 = 0,
    undo_depth: i64 = 0,
    redo_depth: i64 = 0,
    save_count: i64 = 0,
    zoom_pct: i64 = 100,
    scroll_y: i64 = 0,
    active_page: i64 = 0,
    notes_focused: bool = false,
    slide_view: i64 = pptx::VIEW_NORMAL,
    first_slide: i64 = 0,
    slide_press: i64 = -1,
    slide_drop: i64 = -1,
    ime_composing: bool = false,
    md_styles: bool = false,
    md_preview_focused: bool = false,
    md_invoker: i64 = 0,
    md_prompt: koffice_surface::MarkdownPrompt = koffice_surface::MarkdownPrompt { .. },
    md_anchor: i64 = -1,
    md_head: i64 = -1,
    md_mode: i64 = markdown::MODE_SPLIT,
    md_split_pct: i64 = 50,
    word_first: i64 = 0,
    word_ruler: bool = false,
    ribbon: ui_chrome::RibbonState = ui_chrome::RibbonState { .. },
    font_picker: word_fonts::Picker = word_fonts::Picker { .. },
    proofing_owner: i64 = 0,
    proofing: word_proofing::Draft = word_proofing::Draft { .. },
    overlay: ui_dialogs::OverlayState = ui_dialogs::OverlayState { .. },
}

struct SheetCursor {
    sheet_origin: koffice_surface::SheetOrigin = koffice_surface::SheetOrigin { .. },
    range_row: i64 = 0,
    range_col: i64 = 0,
    tab: i64,
    sheet_id: i64,
    row: i64,
    col: i64,
}

root struct DesktopWorkspace {
    local_bytes: u8[>..] = [],
    local_fields: text_files::Field[>..] = [],
    session: room::Client = room::Client { .. },
    history: version_history::Panel = version_history::Panel { .. },
    room_heads: i64[>..] = [],
    room_timeline: room::Event[>..] = [],
    room_document: u8[..96] = "",
    sheet_cursors: SheetCursor[>..] = [],
    tabs: TabEntry[>..] = [],
    paths: u8[>..] = [],
    sources: u8[>..] = [],
    edits: Edit[>..] = [],
    pdf_snapshot_bytes: i64 = 0,
    pdf_indexes: i64[>..] = [],
    payloads: u8[>..] = [],
    slide_copies: u8[>..] = [],
    retained_copies: i64 = 0,
    slide_copy: SlideCopy = SlideCopy { .. },
    active_tab: i64 = -1,
    theme_mode: i64 = kgpui_theme::THEME_LIGHT,
    locale: i64 = i18n::LOCALE_ZH_CN,
    width: i64 = 1280,
    height: i64 = 800,
    events_processed: i64 = 0,
    last_pdf_export_bytes: i64 = 0,
    last_pdf_exports: u8[>..] = [],
    md_source: u8[>..] = [],
    last_error: u8[..128] = "",
    script_step: i64 = -1,
    script_validated: bool = false,
}

fn tab_path(ws: const DesktopWorkspace&, t: TabEntry) -> const u8[:] {
    return ws.paths[t.path_off..t.path_off + t.path_len];
}

fn tab_source(ws: const DesktopWorkspace&, t: TabEntry) -> const u8[:] {
    return ws.sources[t.source_off..t.source_off + t.source_len];
}

fn fail(ws: DesktopWorkspace&, message: const u8[:]) -> bool {
    ws.last_error.clear();
    ws.last_error.append(message);
    return false;
}

fn detect_surface_from_path(path: const u8[:]) -> i64 {
    let kind = session_engine::format_kind(path);
    if kind == "docx" { return kgpui_theme::SURFACE_DOCUMENT; }
    if kind == "xlsx" { return kgpui_theme::SURFACE_SPREADSHEET; }
    if kind == "pptx" { return kgpui_theme::SURFACE_PRESENTATION; }
    if kind == "md" { return kgpui_theme::SURFACE_MARKDOWN; }
    if kind == "pdf" { return kgpui_theme::SURFACE_PDF; }
    return -1;
}

// Match paragraph elements structurally, unescaping runs on read. Saving uses
// the original package, so runs, styles and embedded resources are retained.
fn load_docx_into_writer(raw: const u8[:], doc: writer::WriterDocument&) -> bool {
    var book = opc::Book { .. };
    if !opc::open(raw, book) { return false; }
    return read_writer(book, doc);
}

fn read_writer(book: const opc::Book&, doc: writer::WriterDocument&) -> bool {
    let dxml = opc::read(book, "word/document.xml");
    var pars: xml_dom::Span[>..] = [];
    if ooxml_edit::main_xml_error(opc::KIND_WORD,dxml,false).len > 0 ||
       !ooxml::word_body_spans(dxml, "p", pars) { return false; }
    writer::doc_init(doc, "KOffice Document", "KOffice");
    doc.section = writer::imported_section(dxml);
    let _ = docx_review::load(book, doc);
    let _ = docx_format::read(book,doc.spans);
    var text: u8[>..] = [];
    let scope = ooxml::word_story_attrs(dxml);
    let styles = opc::read(book,docx_heading::STYLES);
    var found = false;
    doc.normal_style_known = styles.len == 0 || docx_heading::compatible_styles(styles,0,0,found);
    for p in pars {
        let src = dxml[p.start..p.end];
        if !xml_dom::extract_t_text(src, text) { return false; }
        var info = docx_heading::Paragraph { .. };
        let level = docx_heading::current(src,scope[..],info);
        if level > 0 { writer::add_heading(doc,level,text[..]); }
        else {
            let index = writer::add_body_paragraph(doc,text[..],src,scope[..],info.props);
            if level < 0 { doc.blocks[index].heading_level = -1; }
        }
    }
    return true;
}

// Load every worksheet from an XLSX OPC archive into SpreadsheetModel + formula::Workbook.
fn load_xlsx_into_model(raw: const u8[:], sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&) -> bool {
    var book = opc::Book { .. };
    return opc::open(raw, book) && read_xlsx(book,sheet,calc);
}

fn read_xlsx(book: const opc::Book&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&) -> bool {
    var sl = ooxml::SheetList { .. };
    if !ooxml::list_sheets(book, sl) || sl.items.len == 0 { return false; }
    if sl.items.len > 65535 { return false; }
    xlsx::model_init(sheet, calc);
    let workbook = opc::read(book,"xl/workbook.xml");
    sheet.has_defined_names = ooxml::has_defined_names(workbook);
    let manual = xlsx_ops::manual_calculation(workbook);
    calc.sheet_names.clear();
    calc.sheet_count = 0;
    calc.hash_keys.clear();
    calc.hash_vals.clear();
    calc.named_ranges.clear();
    sheet.sheet_count = sl.items.len;
    for i in sl.items.len {
        let name = ooxml::sheet_name(sl, i);
        if contains(name, '\n') || formula::find_sheet(calc, name) >= 0 { return false; }
        formula::add_sheet(calc, name);
    }
    var sst = xlsx_ops::SharedStringTable { .. };
    let _ = xlsx_ops::sst_parse(book, sst);
    var styles: xlsx::GridAlignment[>..] = [];
    xlsx_io::read_alignments(opc::read(book,"xl/styles.xml"),styles);
    for i in sl.items.len {
        let src = opc::read(book, ooxml::sheet_part(sl, i));
        if src.len == 0 || !xlsx_io::read_cells(src, calc, i, sst, false, true, manual) || !xlsx_io::read_dimensions(src,sheet,i,styles[..]) { return false; }
        var extent = 0;
        for n in sheet.measured_cells..calc.cells.len { extent = max(extent,calc.cells[n].col+1); }
        sheet.used_columns.push(extent);
        sheet.measured_cells = calc.cells.len;
    }
    let _ = xlsx_ops::derived_calculation(book,sl,calc);
    sheet.dirty = false;
    return true;
}

fn load_source(surface: i64, raw: const u8[:],
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&, md_source: u8[>..]&) -> bool {
    if surface == kgpui_theme::SURFACE_DOCUMENT { return load_docx_into_writer(raw, doc); }
    if surface == kgpui_theme::SURFACE_SPREADSHEET { return load_xlsx_into_model(raw, sheet, calc); }
    if surface == kgpui_theme::SURFACE_PRESENTATION { return load_pptx_into_deck(raw, deck); }
    if surface == kgpui_theme::SURFACE_MARKDOWN {
        if contains(raw, 0) || !unicode::valid_utf8(raw) { return false; }
        md_source.clear();
        md_source.append(raw);
        markdown::parse(raw, md);
        return true;
    }
    if surface != kgpui_theme::SURFACE_PDF { return false; }
    pdoc.active_tool = pdf::TOOL_SELECT;
    return pdf::open_bytes(raw, pdoc);
}

// This is the only mutation path for scripted and native editor input.
// Replay consumes the same command without recording another history entry.
fn apply_sheet_value(ed: Edit, text: const u8[:], calc: formula::Workbook&) -> bool {
    if ed.sheet_id < 0 || ed.sheet_id >= calc.sheet_count || !policy::spreadsheet_coord_ok(ed.row, ed.col) { return false; }
    if ed.kind == room::PASTE || ed.kind == room::FILL {
        let rows,cols = room::extent(ed.kind,ed.delta);
        return xlsx_range::apply(calc,ed.sheet_id,ed.row,ed.col,rows,cols,
            if ed.kind == room::PASTE { xlsx_range::PASTE } else { xlsx_range::FILL },text);
    }
    if !xml_dom::valid_text(text) { return false; }
    if ed.kind == EDIT_FORMULA {
        return text.len > 0 && text != "=" && formula::set_cell_formula(calc, ed.sheet_id, ed.row, ed.col, text);
    }
    if ed.kind == EDIT_NUMBER {
        let num, valid = formula::parse_f64_strict(text);
        return valid && formula::set_cell_value(calc, ed.sheet_id, ed.row, ed.col, formula::val_num(num));
    }
    return ed.kind == EDIT_TEXT && text.len <= 256 &&
        formula::set_cell_value(calc, ed.sheet_id, ed.row, ed.col, formula::val_text(text));
}

fn apply_edit(surface: i64, ed: Edit, text: const u8[:],
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&, md_source: u8[>..]&,
    source: const u8[:]) -> bool {
    if surface == kgpui_theme::SURFACE_DOCUMENT {
        if ed.kind != EDIT_TEXT || !docx_search::valid_text(text) { return false; }
        writer::add_body_paragraph(doc,text);
    } else if surface == kgpui_theme::SURFACE_SPREADSHEET {
        if !apply_sheet_value(ed, text, calc) { return false; }
        sheet.dirty = true;
        if sheet.has_defined_names || contains(calc.formulas[..], '[') {
            var book = opc::Book { .. };
            var sheets = ooxml::SheetList { .. };
            if opc::open(source, book) && ooxml::list_sheets(book, sheets) {
                let _ = xlsx_ops::derived_calculation(book,sheets,calc);
                return true;
            }
        }
        xlsx::on_derived_recalculate(sheet, calc);
    } else if surface == kgpui_theme::SURFACE_PRESENTATION {
        if ed.kind == room::NOTES {
            return docx_search::valid_text(text) && pptx::set_slide_notes(deck,ed.row,text);
        }
        if text.len > 256 || !xml_dom::valid_text(text) { return false; }
        let add = ed.kind == EDIT_SLIDE || deck.slides.len == 0;
        let idx = if add { pptx::add_slide(deck, pptx::LAYOUT_BLANK) } else { ed.row };
        if idx < 0 || idx >= deck.slides.len { return false; }
        deck.active_slide = idx;
        if text.len > 0 {
            let y = if ed.kind == EDIT_SLIDE { 90.0 } else { 260.0 };
            if pptx::add_element(deck, idx, pptx::ELEM_TEXT, 80.0, y, 640.0, 60.0, text) < 0 { return false; }
        }
    } else if surface == kgpui_theme::SURFACE_MARKDOWN {
        if ed.kind == EDIT_MARKDOWN {
            if ed.row < 0 || ed.col < ed.row || ed.col > md_source.len { return false; }
            var changed: u8[>..] = [];
            changed.append(md_source[..ed.row]);
            changed.append(text);
            changed.append(md_source[ed.col..]);
            if !markdown::parse(changed[..],md) { markdown::parse(md_source[..],md); return false; }
            md_source.clear();
            md_source.append(changed[..]);
            return true;
        }
        if md_source.len > 0 && md_source[md_source.len - 1] != '\n' { md_source.push('\n'); }
        md_source.append(text);
        md_source.push('\n');
        markdown::parse(md_source[..], md);
    } else if ed.kind == EDIT_PDF_MERGE {
        return pdf::open_bytes(text,pdoc);
    } else if ed.kind == EDIT_PDF_SWAP {
        return pdf::swap_pages(pdoc,ed.row,ed.col);
    } else if ed.kind == EDIT_PDF_INSERT {
        return pdf::insert_blank_page(pdoc,ed.col);
    } else if ed.kind == EDIT_PDF_DELETE {
        return pdf::delete_page(pdoc,ed.row);
    } else if ed.kind == EDIT_ROTATE {
        return pdf::rotate_page(pdoc, ed.row, ed.delta);
    } else {
        if text.len > 256 { return false; }
        if ed.pdf_id != 0 { return pdf::set_free_text(pdoc,ed.row,ed.pdf_id,text); }
        if pdf::add_annotation(pdoc, ed.row, pdf::TOOL_FREETEXT, ed.pdf_x, ed.pdf_y, 0.45, 0.08, 0xFFEA00, text) < 0 { return false; }
        pdoc.annotations[pdoc.annotations.len-1].placeholder = ed.pdf_placeholder;
        return true;
    }
    return true;
}

fn load_local_text(ws: DesktopWorkspace&, fmt: i64, raw: const u8[:],
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&) -> bool {
    if fmt == text_files::XLS {
        if !xls::load(raw,ws.local_fields,sheet,calc) { return false; }
    } else if fmt == text_files::ODS {
        if !ods::load(raw,ws.local_fields,sheet,calc) { return false; }
    } else if !text_files::load(fmt,raw,ws.local_fields,doc,sheet,calc) { return false; }
    ws.local_bytes.clear();
    ws.local_bytes.append(raw);
    return true;
}

fn edit_local_text(ws: DesktopWorkspace&, t: TabEntry, ed: Edit, text: const u8[:],
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&) -> bool {
    var row = ed.row;
    if t.surface == kgpui_theme::SURFACE_DOCUMENT {
        if ed.kind == EDIT_TEXT { row = -1; }
        else if ed.kind == room::SPLICE && valid_selection(doc,row,ed.col,ed.delta) { row--; }
        else { return false; }
    } else {
        if ed.sheet_id != 0 || !policy::spreadsheet_coord_ok(row,ed.col) { return false; }
        if ed.kind == EDIT_NUMBER {
            let _,ok = formula::parse_f64_strict(text);
            if !ok { return false; }
        } else if ed.kind != EDIT_TEXT { return false; }
    }
    var changed: u8[>..] = [];
    let ok = if t.text_format == text_files::ODS {
        ods::change(ws.local_bytes[..],ws.local_fields[..],row,ed.col,text,ed.kind == EDIT_NUMBER,changed)
    } else if t.text_format == text_files::XLS {
        xls::change(ws.local_bytes[..],ws.local_fields[..],row,ed.col,text,ed.kind == EDIT_NUMBER,changed)
    } else { text_files::change(t.text_format,ws.local_bytes[..],ws.local_fields[..],row,ed.col,ed.delta,text,changed) };
    if !ok || !load_local_text(ws,t.text_format,changed[..],doc,sheet,calc) { return false; }
    if t.surface == kgpui_theme::SURFACE_SPREADSHEET {
        sheet.active_row = t.active_row;
        sheet.active_col = t.active_col;
        sheet.dirty = true;
    }
    return true;
}

fn project(ws: DesktopWorkspace&, t: TabEntry,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&) -> bool {
    if t.text_format != 0 {
        if !load_local_text(ws,t.text_format,tab_source(ws,t),doc,sheet,calc) { return false; }
    } else if t.surface == kgpui_theme::SURFACE_DOCUMENT && t.cursor >= 0 {
        var book = opc::Book { .. };
        return opc::open(tab_source(ws,t),book) && write_docx(ws,t,book) && read_writer(book,doc);
    } else if !load_source(t.surface, tab_source(ws, t), doc, sheet, calc, deck, md, pdoc, ws.md_source) { return false; }
    var pos = t.first;
    while t.cursor >= 0 && pos >= 0 {
        let ed = ws.edits[pos];
        if t.text_format != 0 {
            if !edit_local_text(ws,t,ed,ws.payloads[ed.off..ed.off+ed.size],doc,sheet,calc) { return false; }
        } else if pdf_page_edit(ed.kind) {
            if !apply_pdf_pages(pdoc,ed,ws.pdf_indexes[ed.pages.start..ed.pages.end]) { return false; }
        } else if slide_order_edit(ed.kind) {
            var book = opc::Book { .. };
            if t.surface != kgpui_theme::SURFACE_PRESENTATION || !opc::open(tab_source(ws,t),book) ||
               !write_slides(ws,t,book) || !read_slides(book,deck) { return false; }
            pos = t.cursor;
            break;
        } else if ed.kind == room::REVIEW_BATCH || ed.kind == EDIT_ALIGNMENT {
            // A package edit is an exact serialization boundary. Reconstruct the
            // package before deriving the grid, including subsequent edits.
            var book = opc::Book { .. };
            if t.surface != kgpui_theme::SURFACE_SPREADSHEET || !opc::open(tab_source(ws,t),book) ||
               !write_xlsx(ws,t,book) || !read_xlsx(book,sheet,calc) { return false; }
            pos = t.cursor;
            break;
        } else if !apply_edit(t.surface, ed, ws.payloads[ed.off..ed.off + ed.size], doc, sheet, calc, deck, md, pdoc, ws.md_source, tab_source(ws,t)) { return false; }
        if pos == t.cursor { break; }
        pos = ed.next;
    }
    if t.surface == kgpui_theme::SURFACE_SPREADSHEET {
        if t.active_sheet < 0 || t.active_sheet >= sheet.sheet_count { return false; }
        sheet.active_sheet = t.active_sheet;
        sheet.active_row = t.active_row;
        sheet.active_col = t.active_col;
        sheet.dirty = t.dirty;
    }
    if t.surface == kgpui_theme::SURFACE_PRESENTATION {
        deck.view_mode = t.slide_view;
        deck.active_slide = clamp(t.active_page, 0, max(0, deck.slides.len - 1));
        deck.dirty = t.dirty;
    } else if t.surface == kgpui_theme::SURFACE_PDF {
        pdoc.active_page = clamp(t.active_page, 0, max(0, pdoc.pages.len - 1));
        pdoc.zoom_pct = t.zoom_pct;
    }
    return pos == t.cursor || t.cursor < 0;
}

fn clear_transient_input(ws: DesktopWorkspace&,
    cm: ui_context::ContextMenu&) {
    if policy::tab_index_valid(ws.active_tab, ws.tabs.len) {
        var t = ws.tabs[ws.active_tab];
        t.ime_composing = false;
        t.font_picker = word_fonts::Picker { .. };
        t.slide_press = -1;
        t.slide_drop = -1;
        t.ribbon.ime_composing = false;
        t.overlay.context_menu_open = false;
        ws.tabs[ws.active_tab] = t;
    }
    cm.open = false;
}

fn open_tab_from_disk(ws: DesktopWorkspace&, path: const u8[:],
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&, cm: ui_context::ContextMenu&) -> i64 {
    var raw: u8[>..] = [];
    let fmt = text_files::kind(path);
    if (fmt != 0 && stat_size(path,true) > text_files::LIMIT) || !read_file(path, raw) {
        fail(ws, "file_read_failed");
        return -1;
    }
    var surf = detect_surface_from_path(path);
    if fmt == text_files::PLAIN || fmt == text_files::HTML { surf = kgpui_theme::SURFACE_DOCUMENT; }
    else if fmt != 0 { surf = kgpui_theme::SURFACE_SPREADSHEET; }
    if surf < 0 { fail(ws,"unsupported_format"); return -1; }
    if !finish_cell(ws,doc,sheet,calc,deck,md,pdoc) { return -1; }
    let loaded = if fmt != 0 { load_local_text(ws,fmt,raw[..],doc,sheet,calc) }
        else { load_source(surf, raw[..], doc, sheet, calc, deck, md, pdoc, ws.md_source) };
    if !loaded {
        if policy::tab_index_valid(ws.active_tab, ws.tabs.len) { project(ws, ws.tabs[ws.active_tab], doc, sheet, calc, deck, md, pdoc); }
        fail(ws, "document_parse_failed");
        return -1;
    }
    clear_transient_input(ws, cm);
    var t = TabEntry {
        text_format: fmt, surface: surf,
        source_off: ws.sources.len, source_len: raw.len,
        path_off: ws.paths.len, path_len: path.len,
        disk_path: crypto::sha256(save_recovery::location(path)[..]),
        disk_revision: crypto::sha256(raw[..]),
        zoom_pct: if surf == kgpui_theme::SURFACE_DOCUMENT || surf == kgpui_theme::SURFACE_PRESENTATION { 90 } else { 100 },
        ribbon: ui_chrome::init_ribbon(surf, ws.width, false),
        ..
    };
    if surf == kgpui_theme::SURFACE_SPREADSHEET { first_grid_cell(ws,t,sheet); }
    ws.paths.append(path);
    ws.sources.append(raw[..]);
    ws.tabs.push(t);
    ws.active_tab = ws.tabs.len - 1;
    ws.last_error.clear();
    return ws.active_tab;
}

fn switch_tab(ws: DesktopWorkspace&, idx: i64,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&, cm: ui_context::ContextMenu&) -> bool {
    let height = editor_height(ws);
    if !policy::tab_index_valid(idx, ws.tabs.len) || !ws.tabs[idx].open { return fail(ws, "invalid_tab"); }
    if ws.active_tab == idx { return true; }
    if !finish_cell(ws,doc,sheet,calc,deck,md,pdoc) { return false; }
    if !project(ws, ws.tabs[idx], doc, sheet, calc, deck, md, pdoc) {
        if policy::tab_index_valid(ws.active_tab, ws.tabs.len) { project(ws, ws.tabs[ws.active_tab], doc, sheet, calc, deck, md, pdoc); }
        return fail(ws, "restore_failed");
    }
    clear_transient_input(ws, cm);
    ws.active_tab = idx;
    if ws.tabs[idx].surface == kgpui_theme::SURFACE_PRESENTATION {
        reveal_slide(ws.tabs[idx],deck,ws.width,height);
    }
    ws.last_error.clear();
    return true;
}

fn close_tab(ws: DesktopWorkspace&, idx: i64, confirm_discard: bool,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&, cm: ui_context::ContextMenu&) -> bool {
    if !policy::tab_index_valid(idx, ws.tabs.len) || !ws.tabs[idx].open { return fail(ws,"invalid_tab"); }
    if !policy::tab_close_allowed(ws.tabs[idx].dirty, confirm_discard) {
        return fail(ws, "dirty_tab_close_blocked");
    }
    if ws.active_tab == idx {
        if confirm_discard && !finish_cell(ws,doc,sheet,calc,deck,md,pdoc,true) { return false; }
        for i in ws.tabs.len {
            if i != idx && ws.tabs[i].open { return switch_tab(ws, i, doc, sheet, calc, deck, md, pdoc, cm) && mark_closed(ws, idx); }
        }
        clear_transient_input(ws, cm);
        ws.active_tab = -1;
    }
    return mark_closed(ws, idx);
}

fn mark_closed(ws: DesktopWorkspace&, idx: i64) -> bool {
    ws.tabs[idx].open = false;
    return true;
}

fn commit_local(ws: DesktopWorkspace&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&, cmd: Edit, text: const u8[:]) -> bool {
    if !policy::tab_index_valid(ws.active_tab, ws.tabs.len) { return false; }
    var t = ws.tabs[ws.active_tab];
    var ed = cmd;
    let paragraph_edit = ed.kind >= EDIT_SPLIT_PARAGRAPH && ed.kind <= EDIT_JOIN_NEXT;
    if t.surface == kgpui_theme::SURFACE_PRESENTATION && ed.kind == EDIT_SLIDE {
        ed.row = deck.active_slide;
        ed.col = deck.slides.len;
    }
    if t.surface == kgpui_theme::SURFACE_SPREADSHEET && ed.sheet_id == -1 { ed.sheet_id = t.active_sheet; }
    if contains(text, 0) || !unicode::valid_utf8(text) { return fail(ws,"invalid_text"); }
    if t.text_format != 0 {
        if !edit_local_text(ws,t,ed,text,doc,sheet,calc) {
            let _ = project(ws,t,doc,sheet,calc,deck,md,pdoc);
            return fail(ws,"invalid_text_file_edit");
        }
        if ed.kind == room::SPLICE && t.caret_paragraph == ed.row {
            t.caret_byte = follow_edit(t.caret_byte,ed,text.len);
            t.anchor_byte = follow_edit(t.anchor_byte,ed,text.len);
            normalize_selection(t,doc);
        }
    } else if ed.kind == EDIT_ALIGNMENT {
        if t.surface != kgpui_theme::SURFACE_SPREADSHEET || ws.session.port != 0 { return false; }
        var book = opc::Book { .. };
        if !opc::open(tab_source(ws,t),book) || !write_xlsx(ws,t,book) ||
           !apply_sheet_alignment(book,ed,text) { return fail(ws,"unsupported_cell_alignment"); }
        var area = ooxml::CellRect { .. };
        let loaded = read_xlsx(book,sheet,calc);
        sheet.active_sheet = t.active_sheet;
        if !loaded || !ooxml::parse_rect(text,area) ||
           !xlsx::selection_aligned(sheet,area.top,area.left,area.bottom,area.right,ed.delta) {
            let _ = project(ws,t,doc,sheet,calc,deck,md,pdoc);
            return fail(ws,"invalid_spreadsheet_projection");
        }
        sheet.active_row = t.active_row;
        sheet.active_col = t.active_col;
        sheet.dirty = true;
    } else if ed.kind == room::REVIEW_BATCH {
        // Use the OPC allocator for root IDs. Imported replies and deleted
        // comments can occupy IDs that are invisible in the Writer projection.
        if t.surface != kgpui_theme::SURFACE_DOCUMENT && t.surface != kgpui_theme::SURFACE_SPREADSHEET {
            return fail(ws,"unsupported_review_batch");
        }
        var previous: u8[>..] = [];
        if !serialize(ws,t,deck,pdoc,previous) { return fail(ws,"invalid_review_base"); }
        let kind = if t.surface == kgpui_theme::SURFACE_DOCUMENT { "docx" } else { "xlsx" };
        let bytes = review_bytes(kind,previous[..],text);
        if bytes.len == 0 { return fail(ws,"invalid_review_batch"); }
        if !load_source(t.surface,bytes[..],doc,sheet,calc,deck,md,pdoc,ws.md_source) {
            let _ = project(ws,t,doc,sheet,calc,deck,md,pdoc);
            return fail(ws,"invalid_review_result");
        }
        if t.surface == kgpui_theme::SURFACE_DOCUMENT {
            clear_selection(t);
            t.review.active_id = -1;
        } else {
            sheet.active_sheet = t.active_sheet;
            sheet.active_row = t.active_row;
            sheet.active_col = t.active_col;
            sheet.dirty = true;
        }
    } else if slide_order_edit(ed.kind) {
        if t.surface != kgpui_theme::SURFACE_PRESENTATION || ws.session.port != 0 || t.ime_composing ||
           t.overlay.active_dialog != ui_dialogs::DIALOG_NONE { return fail(ws,"slide_order_unavailable"); }
        ed.row = deck.active_slide;
        if ed.row < 0 || ed.row >= deck.slides.len { return fail(ws,"invalid_slide"); }
        if ed.kind == EDIT_DUPLICATE_SLIDE || ed.kind == EDIT_PASTE_SLIDE { ed.col = ed.row+1; }
        if ed.kind == EDIT_DELETE_SLIDE {
            if deck.slides.len <= 1 { return fail(ws,"last_slide"); }
            ed.col = min(ed.row,deck.slides.len-2);
        }
        if ed.kind == EDIT_MOVE_SLIDE {
            if ed.col < 0 || ed.col >= deck.slides.len { return fail(ws,"invalid_slide"); }
            if ed.row == ed.col { return true; }
        }
        var book = opc::Book { .. };
        if !opc::open(tab_source(ws,t),book) || !write_slides(ws,t,book) || !write_slide_order(ws,book,ed) {
            return fail(ws,"unsupported_slide_order");
        }
        if !read_slides(book,deck) {
            let _ = project(ws,t,doc,sheet,calc,deck,md,pdoc);
            return fail(ws,"invalid_slide_projection");
        }
        deck.active_slide = ed.col;
        deck.dirty = true;
    } else if ed.kind == room::NOTES {
        if t.surface != kgpui_theme::SURFACE_PRESENTATION || ed.row < 0 || ed.row >= deck.slides.len ||
            text.len > 512 || !docx_search::valid_text(text) { return fail(ws,"invalid_slide_notes"); }
        // Verify that this existing notes body can be changed losslessly
        // before acknowledging the UI edit, including newly inserted slides.
        var book = opc::Book { .. };
        if !opc::open(tab_source(ws,t),book) || !write_slides(ws,t,book) || !slide_notes::set(book,ed.row,text) {
            return fail(ws,"unsupported_slide_notes");
        }
        if deck.slides[ed.row].notes[..] == text { return true; }
        if !pptx::set_slide_notes(deck,ed.row,text) { return fail(ws,"invalid_slide_notes"); }
    } else if paragraph_edit || ed.kind == EDIT_FONT || ed.kind == EDIT_PROOFING || ed.kind == EDIT_HEADING || ed.kind == room::SPLICE || ed.kind == room::REPLACE || ed.kind == room::FORMAT || (ed.kind >= EDIT_COMMENT && ed.kind <= EDIT_RESOLVE) {
        if ed.kind == EDIT_RESOLVE && ed.delta != 0 && ed.delta != 1 { return fail(ws,"invalid_resolution"); }
        if t.surface != kgpui_theme::SURFACE_DOCUMENT { return fail(ws,"docx_required"); }
        var book = opc::Book { .. };
        if !opc::open(tab_source(ws,t),book) || !write_docx(ws,t,book) { return fail(ws,"invalid_docx"); }
        if (ed.kind == room::SPLICE || ed.kind == room::FORMAT || ed.kind == EDIT_PROOFING || ed.kind == EDIT_FONT) && !valid_selection(doc,ed.row,ed.col,ed.delta) { return fail(ws,"invalid_text_range"); }
        if (paragraph_edit || ed.kind == EDIT_FONT || ed.kind == EDIT_PROOFING || ed.kind == EDIT_HEADING || ed.kind == room::SPLICE || ed.kind == room::FORMAT) && t.caret_paragraph == ed.row && ws.session.port == 0 {
            ed.local_word = true;
            ed.before_anchor = t.anchor_byte;
            if ed.before_head < 0 { ed.before_head = t.caret_byte; }
        }
        let changed = mutate_docx(book,ed,text);
        if changed < 0 { return fail(ws,"invalid_docx_edit"); }
        if changed == 0 { return true; }
        if !read_writer(book,doc) {
            let _ = project(ws,t,doc,sheet,calc,deck,md,pdoc);
            return fail(ws,"invalid_docx_projection");
        }
        if paragraph_edit {
            t.caret_paragraph = paragraph_after_edit(ed);
            t.caret_byte = if ed.kind == EDIT_SPLIT_PARAGRAPH { 0 } else { ed.col };
            t.anchor_byte = t.caret_byte;
            normalize_selection(t,doc);
        } else if ed.kind == room::REPLACE {
            clear_selection(t);
        } else if ed.kind == room::SPLICE && t.caret_paragraph == ed.row {
            t.caret_byte = follow_edit(t.caret_byte,ed,text.len);
            t.anchor_byte = follow_edit(t.anchor_byte,ed,text.len);
            normalize_selection(t,doc);
        }
    } else if !apply_edit(t.surface, ed, text, doc, sheet, calc, deck, md, pdoc, ws.md_source, tab_source(ws,t)) {
        return fail(ws, "invalid_edit");
    }
    if t.surface == kgpui_theme::SURFACE_PRESENTATION {
        t.active_page = deck.active_slide;
        if ed.kind == EDIT_SLIDE || slide_order_edit(ed.kind) {
            t.notes_focused = false;
            reveal_slide(t,deck,ws.width,editor_height(ws));
        }
    }
    if ed.kind == EDIT_PDF_SWAP || ed.kind == EDIT_PDF_DELETE || ed.kind == EDIT_PDF_INSERT {
        pdf_after_page_edit(t,pdoc.active_page);
    }
    if t.surface == kgpui_theme::SURFACE_PDF && ed.kind == EDIT_TEXT && ws.session.port == 0 {
        t.pdf_anchor = ed.after_anchor;
        t.pdf_caret = ed.after_head;
        t.pdf_id = if ed.pdf_id == 0 { pdoc.annotations[pdoc.annotations.len-1].id } else { ed.pdf_id };
    }
    if ed.local_word {
        ed.after_anchor = t.anchor_byte;
        ed.after_head = t.caret_byte;
    }
    return record_edit(ws,t,ed,text);
}

fn record_edit(ws: DesktopWorkspace&, tab: TabEntry, command: Edit, payload: const u8[:]) -> bool {
    var t = tab;
    var ed = command;
    ed.off = ws.payloads.len;
    ed.size = payload.len;
    ed.previous = t.cursor;
    ws.payloads.append(payload);
    if t.cursor >= 0 { ws.edits[t.cursor].next = ws.edits.len; }
    else { t.first = ws.edits.len; }
    t.cursor = ws.edits.len;
    ws.edits.push(ed);
    t.content_gen++;
    t.dirty = true;
    if policy::undo_depth_bounded(t.undo_depth + 1, 500) { t.undo_depth++; }
    t.redo_depth = 0;
    ws.tabs[ws.active_tab] = t;
    return true;
}

// Binary snapshots never pass through the text input validator.
fn commit_pdf_merge(ws: DesktopWorkspace&, pdoc: pdf::PdfDocument&, file: const u8[:]) -> bool {
    if ws.session.port != 0 { return fail(ws,"protected_room_source"); }
    var tab = ws.tabs[ws.active_tab];
    if tab.surface != kgpui_theme::SURFACE_PDF || tab.pdf_confirm { return fail(ws,"invalid_pdf_source"); }
    let limit = save_recovery::LIMIT;
    var raw: u8[>..] = [];
    if stat_kind(file,true) != 1 || stat_size(file,true) > limit { return fail(ws,"invalid_pdf_input"); }
    let opened = with_read_file(file) { read =>
        while raw.len <= limit {
            let n = read(raw,min(65536,limit+1-raw.len));
            if n < 0 { return fail(ws,"file_read_failed"); }
            if n == 0 { break; }
        }
    };
    if !opened || raw.len > limit { return fail(ws,"invalid_pdf_input"); }
    let page = pdoc.active_page;
    var merged: u8[>..] = [];
    if !pdf::merge_pages(pdoc,page+1,raw[..],merged) { return fail(ws,"unsupported_pdf_merge"); }
    if merged.len > limit-ws.pdf_snapshot_bytes { return fail(ws,"pdf_history_limit"); }
    if !pdf::open_bytes(merged[..],pdoc) { return fail(ws,"unsupported_pdf_merge"); }
    pdoc.active_page = page+1;
    pdoc.zoom_pct = tab.zoom_pct;
    pdf_after_page_edit(tab,page+1);
    ws.pdf_snapshot_bytes += merged.len;
    return record_edit(ws,tab,Edit { kind: EDIT_PDF_MERGE, row: page, col: page+1, .. },merged[..]);
}

// DOCX positions are counted in user-perceived characters at the command
// boundary. Versioned operations carry exact UTF-8 byte ranges.
fn clear_selection(t: TabEntry&) {
    t.caret_paragraph = 0;
    t.caret_byte = 0;
    t.anchor_byte = 0;
}

fn paragraph_stops(doc: const writer::WriterDocument&, para: i64, stops: i64[>..]&) -> bool {
    if para <= 0 || para > doc.blocks.len { return false; }
    let b = doc.blocks[para - 1];
    grapheme::offsets(doc.text_pool[b.text_off..b.text_off + b.text_len],stops);
    return true;
}

fn select_text(t: TabEntry&, doc: const writer::WriterDocument&, para: i64, start: i64, end: i64) -> bool {
    var stops: i64[>..] = [];
    if !paragraph_stops(doc,para,stops) || min(start,end) < 0 || max(start,end) >= stops.len { return false; }
    t.caret_paragraph = para;
    t.anchor_byte = stops[start];
    t.caret_byte = stops[end];
    return true;
}

fn valid_selection(doc: const writer::WriterDocument&, para: i64, start: i64, size: i64) -> bool {
    var stops: i64[>..] = [];
    if !paragraph_stops(doc,para,stops) || start < 0 || size < 0 || start > stops[stops.len-1] - size { return false; }
    var seen = false;
    for pos in stops {
        if pos == start { seen = true; }
        if pos == start + size { return seen; }
    }
    return false;
}

fn follow_edit(pos: i64, ed: Edit, size: i64) -> i64 {
    if pos < ed.col { return pos; }
    if pos <= ed.col + ed.delta { return ed.col + size; }
    return pos - ed.delta + size;
}

fn normalize_selection(t: TabEntry&, doc: const writer::WriterDocument&) {
    var stops: i64[>..] = [];
    if !paragraph_stops(doc,t.caret_paragraph,stops) { clear_selection(t); return; }
    for stop in stops {
        if stop >= t.caret_byte { t.caret_byte = stop; break; }
    }
    for stop in stops {
        if stop >= t.anchor_byte { t.anchor_byte = stop; break; }
    }
}

fn edit_selection(ws: DesktopWorkspace&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&, text: const u8[:], before_head: i64 = -1) -> bool {
    let t = ws.tabs[ws.active_tab];
    let first = min(t.caret_byte,t.anchor_byte);
    let count = abs(t.caret_byte-t.anchor_byte);
    if count == 0 && text.len == 0 { return true; }
    return commit_edit(ws,doc,sheet,calc,deck,md,pdoc,Edit {
        before_head: before_head, kind: room::SPLICE, row: t.caret_paragraph, col: first, delta: count, ..
    },text);
}

fn replace_all(ws: DesktopWorkspace&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&,
    needle: const u8[:], replacement: const u8[:]) -> bool {
    if needle.len == 0 || needle.len + replacement.len > 16384 { return fail(ws,"invalid_replace"); }
    let payload = str(needle,replacement);
    return commit_edit(ws,doc,sheet,calc,deck,md,pdoc,Edit { kind: room::REPLACE, col: needle.len, .. },payload[..]);
}

fn selected_flags(t: TabEntry, doc: const writer::WriterDocument&) -> i64 {
    var pos = min(t.anchor_byte,t.caret_byte);
    let end = max(t.anchor_byte,t.caret_byte);
    if pos == end { return 0; }
    var flags: i64 = 15;
    for span in doc.spans {
        if span.paragraph != t.caret_paragraph || span.first + span.count <= pos { continue; }
        if span.first > pos { return 0; }
        flags &= span.flags;
        pos = span.first + span.count;
        if pos >= end { return flags; }
    }
    return 0;
}

fn set_heading(ws: DesktopWorkspace&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&,
    cm: const ui_context::ContextMenu&, level: i64) -> bool {
    let t = ws.tabs[ws.active_tab];
    if t.surface != kgpui_theme::SURFACE_DOCUMENT || t.text_format != 0 || ws.session.port != 0 ||
       t.caret_paragraph < 1 || t.ime_composing || cm.open || t.overlay.active_dialog != ui_dialogs::DIALOG_NONE {
        return fail(ws,"invalid_heading_selection");
    }
    return commit_local(ws,doc,sheet,calc,deck,md,pdoc,Edit {
        kind: EDIT_HEADING, row: t.caret_paragraph, delta: level, ..
    },"");
}

fn set_proofing_language(ws: DesktopWorkspace&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&, language: const u8[:], inherit_style: bool = false) -> bool {
    if !policy::tab_index_valid(ws.active_tab,ws.tabs.len) { return false; }
    let t = ws.tabs[ws.active_tab];
    if t.surface != kgpui_theme::SURFACE_DOCUMENT || t.text_format != 0 || ws.session.port != 0 ||
       t.caret_paragraph < 1 || t.caret_byte == t.anchor_byte || t.ime_composing || t.review.composing ||
       t.overlay.active_dialog != ui_dialogs::DIALOG_NONE || t.overlay.context_menu_open {
        return fail(ws,"invalid_proofing_selection");
    }
    var patch = docx_format::RunPatch { .. };
    if (inherit_style && language.len != 0) || (!inherit_style && !docx_format::set_language(patch,language)) {
        return fail(ws,"invalid_proofing_language");
    }
    return commit_local(ws,doc,sheet,calc,deck,md,pdoc,Edit {
        kind: EDIT_PROOFING, row: t.caret_paragraph, col: min(t.anchor_byte,t.caret_byte),
        delta: abs(t.caret_byte-t.anchor_byte), ..
    },patch.language[..]);
}

fn open_proofing(ws: DesktopWorkspace&, owner: i64 = word_proofing::STATUS_BUTTON) -> bool {
    var t = ws.tabs[ws.active_tab];
    if !word_proofing::has_selection(t.caret_paragraph,t.caret_byte,t.anchor_byte) { return true; }
    var book = opc::Book { .. };
    var state = docx_format::LanguageSelection { .. };
    var draft = word_proofing::Draft { .. };
    if !opc::open(tab_source(ws,t),book) || !write_docx(ws,t,book) ||
       docx_format::edit_selection(book,t.caret_paragraph,min(t.anchor_byte,t.caret_byte),
            abs(t.caret_byte-t.anchor_byte),0,false,"",state) < 0 {
        draft.unsupported = true;
        draft.focus = word_proofing::CANCEL_FOCUS;
        draft.expanded = false;
    } else if state.mixed { draft.mixed = true; }
    else {
        draft.text.append(state.value[..]);
        if draft.text.len > 0 { draft.index = -1; }
        for tag,i in word_proofing::TAGS {
            if tag == draft.text[..] { draft.index = i; break; }
        }
        let rows = word_proofing::layout(ws.width,editor_height(ws)).rows;
        draft.offset = max(0,draft.index-rows+1);
    }
    t.proofing_owner = owner;
    t.proofing = draft;
    t.overlay.active_dialog = word_proofing::DIALOG;
    t.ribbon.dialog_open = true;
    t.review.focused = false;
    ws.tabs[ws.active_tab] = t;
    return true;
}

fn proofing_input(ws: DesktopWorkspace&, ev: const kgpui_input::UiEvent&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&) -> bool {
    let index = ws.active_tab;
    let box = word_proofing::layout(ws.width,editor_height(ws));
    let action = word_proofing::event(ws.tabs[index].proofing,box,ev);
    if action == 0 { return true; }
    var draft = ws.tabs[index].proofing;
    var patch = docx_format::RunPatch { .. };
    if action == word_proofing::APPLY && (draft.invalid || (!draft.inherit_style && !docx_format::set_language(patch,draft.text[..]))) {
        ws.tabs[index].proofing.expanded = false;
        ws.tabs[index].proofing.invalid = true;
        ws.tabs[index].proofing.focus = 0;
        ws.tabs[index].proofing.selected = true;
        return true;
    }
    ws.tabs[index].proofing = word_proofing::Draft { .. };
    ws.tabs[index].overlay.active_dialog = ui_dialogs::DIALOG_NONE;
    ws.tabs[index].ribbon.dialog_open = false;
    if action == word_proofing::CANCEL { return true; }
    if !set_proofing_language(ws,doc,sheet,calc,deck,md,pdoc,draft.text[..],draft.inherit_style) {
        draft.unsupported = true;
        draft.focus = word_proofing::CANCEL_FOCUS;
        draft.expanded = false;
        ws.tabs[index].proofing = draft;
        ws.tabs[index].overlay.active_dialog = word_proofing::DIALOG;
        ws.tabs[index].ribbon.dialog_open = true;
    } else { ws.tabs[index].proofing_owner = 0; }
    return true;
}

fn format_selection(ws: DesktopWorkspace&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&,
    style: i64, toggle: bool, enabled: bool) -> bool {
    let t = ws.tabs[ws.active_tab];
    if t.caret_paragraph < 1 || t.caret_byte == t.anchor_byte || style < 1 || style > 4 {
        return fail(ws,"invalid_format_selection");
    }
    let on = if toggle { (selected_flags(t,doc) & (1 << (style-1))) == 0 } else { enabled };
    var payload: u8[..2] = [];
    payload.push((style + 48) as u8);
    payload.push(if on { '1' } else { '0' });
    let first = min(t.anchor_byte,t.caret_byte);
    return commit_edit(ws,doc,sheet,calc,deck,md,pdoc,Edit { kind: room::FORMAT, row: t.caret_paragraph,
        col: first, delta: max(t.anchor_byte,t.caret_byte)-first, .. },payload[..]);
}

fn paragraph_after_edit(ed: Edit) -> i64 {
    if ed.kind == EDIT_JOIN_PREVIOUS { return ed.row-1; }
    return if ed.kind == EDIT_SPLIT_PARAGRAPH { ed.row+1 } else { ed.row };
}

fn document_key(ws: DesktopWorkspace&, ev: const kgpui_input::UiEvent&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&) -> bool {
    var t = ws.tabs[ws.active_tab];
    let key = ev.key[..];
    let erase = key == "Backspace" || key == "Delete";
    let back = key == "ArrowLeft" || key == "Backspace";
    if ev.mods == 0 && t.text_format == 0 && t.caret_paragraph <= doc.blocks.len {
        let row = t.caret_paragraph;
        let first = min(t.caret_byte,t.anchor_byte);
        let count = abs(t.caret_byte-t.anchor_byte);
        let previous = key == "Backspace" && count == 0 && first == 0 && row > 1;
        let next = key == "Delete" && count == 0 && row < doc.blocks.len && first == doc.blocks[row-1].text_len;
        if key == "Enter" || previous || next {
            if ws.session.port != 0 { return fail(ws,"unsupported_room_edit"); }
            let kind = if previous { EDIT_JOIN_PREVIOUS } else if next { EDIT_JOIN_NEXT } else { EDIT_SPLIT_PARAGRAPH };
            let column = if previous { doc.blocks[row-2].text_len } else { first };
            return commit_local(ws,doc,sheet,calc,deck,md,pdoc,
                Edit { kind: kind, row: row, col: column, delta: count, .. },"");
        }
    }
    if !erase && !back && key != "ArrowRight" && key != "Home" && key != "End" { return false; }
    var stops: i64[>..] = [];
    if !paragraph_stops(doc,t.caret_paragraph,stops) { return false; }
    let extend = (ev.mods & kgpui_input::MOD_SHIFT) != 0;
    if erase && t.anchor_byte != t.caret_byte { return edit_selection(ws,doc,sheet,calc,deck,md,pdoc,""); }
    if key == "Home" { t.caret_byte = 0; }
    else if key == "End" { t.caret_byte = stops[stops.len-1]; }
    else if !extend && t.caret_byte != t.anchor_byte {
        t.caret_byte = if back { min(t.caret_byte,t.anchor_byte) } else { max(t.caret_byte,t.anchor_byte) };
    } else {
        for stop, i in stops {
            if stop == t.caret_byte {
                t.caret_byte = stops[clamp(i + (if back { -1 } else { 1 }),0,stops.len-1)];
                break;
            }
        }
    }
    if !extend && !erase { t.anchor_byte = t.caret_byte; }
    let old = ws.tabs[ws.active_tab];
    ws.tabs[ws.active_tab] = t;
    if erase && !edit_selection(ws,doc,sheet,calc,deck,md,pdoc,"",old.caret_byte) {
        ws.tabs[ws.active_tab] = old;
        return false;
    }
    return true;
}

// The public selection is in UTF-16. History stores only the changed UTF-8
// bytes plus both selections, so branch replay never reapplies a shortcut.
fn md_open_prompt(ws: DesktopWorkspace&, image: bool, toolbar: bool = false) -> bool {
    let t = ws.tabs[ws.active_tab];
    if t.ime_composing || ws.session.port != 0 { return false; }
    var p = koffice_surface::MarkdownPrompt { .. };
    let sb = grapheme::utf16_to_byte_offset(ws.md_source[..],min(t.md_anchor,t.md_head));
    let eb = grapheme::utf16_to_byte_offset(ws.md_source[..],max(t.md_anchor,t.md_head));
    if sb >= 0 && eb > sb {
        let selected = ws.md_source[sb..eb];
        let cut = find(selected,"](");
        if !image && starts_with(selected,"[") && ends_with(selected,")") && cut > 0 {
            p.kind.append("link-edit");
            koffice_surface::review_insert(p.label,selected[1..cut],false);
            koffice_surface::review_insert(p.url,selected[cut+2..selected.len-1],false);
        } else { koffice_surface::review_insert(p.label,selected,false); }
    }
    if p.label.invalid || p.url.invalid { return fail(ws,"markdown_link_too_long"); }
    if p.kind.len == 0 { p.kind.append(if image { "image" } else { "link" }); }
    koffice_surface::prompt_focus(p,true);
    ws.tabs[ws.active_tab].md_invoker = if !toolbar { 0 } else if image { 14 } else { 12 };
    ws.tabs[ws.active_tab].md_prompt = p;
    return true;
}

fn md_prompt_input(ws: DesktopWorkspace&, ev: const kgpui_input::UiEvent&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&,
    canvas: const raster::Canvas&, native_clipboard: bool) -> bool {
    var p = ws.tabs[ws.active_tab].md_prompt;
    var input = ev;
    if input.kind == kgpui_input::EVT_KEY_DOWN && (input.mods == kgpui_input::MOD_CMD || input.mods == kgpui_input::MOD_CTRL) {
        let key = input.key[..];
        let paste = key == "v" || key == "V";
        let cut = key == "x" || key == "X";
        if paste || cut || key == "c" || key == "C" {
            if !native_clipboard || p.label.composing || p.url.composing { return true; }
            if paste {
                var text: u8[>..] = [];
                if !kgpui_native::read_host_clipboard(text) || text.len == 0 { return true; }
                if text.len > 256 {
                    p.invalid = true;
                    if p.on_url { p.url.invalid = true; } else { p.label.invalid = true; }
                    ws.tabs[ws.active_tab].md_prompt = p;
                    return true;
                }
                input.kind = kgpui_input::EVT_TEXT_INPUT;
                input.text.append(text[..]);
            } else {
                let field = if p.on_url { p.url } else { p.label };
                let lo = min(p.anchor,p.caret);
                let hi = max(p.anchor,p.caret);
                if hi == lo || !kgpui_native::write_host_clipboard(field.draft[lo..hi]) || !cut { return true; }
                input.key.clear();
                input.key.append("Delete");
            }
        }
    }
    let action = koffice_surface::md_prompt_event(p,input,ws.width,editor_height(ws),canvas);
    if action == 1 { p = koffice_surface::MarkdownPrompt { .. }; }
    if action == 2 && !p.label.composing && !p.url.composing {
        if !p.label.invalid && !p.url.invalid && markdown::validate_url(p.url.draft[..]) &&
           md_format(ws,doc,sheet,calc,deck,md,pdoc,p.kind[..],p.url.draft[..],p.label.draft[..]) {
            p = koffice_surface::MarkdownPrompt { .. };
        } else { p.invalid = true; }
    }
    ws.tabs[ws.active_tab].md_prompt = p;
    return true;
}

fn md_select(ws: DesktopWorkspace&, anchor: i64, head: i64) -> bool {
    if ws.session.port != 0 || grapheme::utf16_to_byte_offset(ws.md_source[..],anchor) < 0 ||
       grapheme::utf16_to_byte_offset(ws.md_source[..],head) < 0 { return fail(ws,"invalid_markdown_selection"); }
    ws.tabs[ws.active_tab].md_preview_focused = false;
    ws.tabs[ws.active_tab].md_anchor = anchor;
    ws.tabs[ws.active_tab].md_head = head;
    return true;
}

fn md_format(ws: DesktopWorkspace&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&,
    name: const u8[:], arg: const u8[:], label: const u8[:]) -> bool {
    let t = ws.tabs[ws.active_tab];
    if t.surface != kgpui_theme::SURFACE_MARKDOWN || t.ime_composing ||
        t.overlay.active_dialog != ui_dialogs::DIALOG_NONE || ws.session.port != 0 { return fail(ws,"markdown_edit_unavailable"); }
    let n = ws.md_source.len;
    let caret = if t.md_head < 0 { grapheme::utf16_len(ws.md_source[..]) } else { t.md_head };
    let anchor = if t.md_anchor < 0 { caret } else { t.md_anchor };
    var next: u8[>..] = [];
    var cell_text: u8[>..] = [];
    let in_cell = name == "replace" && t.md_mode == markdown::MODE_VISUAL &&
        markdown::cell_input(md,ws.md_source[..],anchor,caret,arg,cell_text);
    let a,b,ok = markdown::apply_editor_command(ws.md_source[..],anchor,caret,t.md_mode,name,
        if in_cell { cell_text[..] } else { arg },label,next);
    if !ok || next.len > 20971520 { return fail(ws,"invalid_markdown_edit"); }
    if next[..] == ws.md_source[..] { return md_select(ws,a,b); }
    var left = 0;
    while left < min(n,next.len) && ws.md_source[left] == next[left] { left++; }
    while left > 0 && left < n && (ws.md_source[left]&192) == 128 { left--; }
    var tail = 0;
    while tail < min(n,next.len)-left && ws.md_source[n-tail-1] == next[next.len-tail-1] { tail++; }
    while tail > 0 && (ws.md_source[n-tail]&192) == 128 { tail--; }
    let ed = Edit { before_anchor: anchor, before_head: caret, after_anchor: a, after_head: b,
        kind: EDIT_MARKDOWN, row: left, col: n-tail, .. };
    if !commit_local(ws,doc,sheet,calc,deck,md,pdoc,ed,next[left..next.len-tail]) { return false; }
    ws.tabs[ws.active_tab].md_anchor = a;
    ws.tabs[ws.active_tab].md_head = b;
    return true;
}

fn md_shortcut(key: const u8[:], mods: i64) -> const u8[:] {
    if mods == ui_shortcuts::MOD_CMD {
        if key == "b" || key == "B" { return "bold"; }
        if key == "i" || key == "I" { return "italic"; }
        if key == "e" || key == "E" { return "code"; }
    }
    if mods == (ui_shortcuts::MOD_CMD | ui_shortcuts::MOD_SHIFT) {
        if key == "s" || key == "S" || key == "x" || key == "X" { return "strike"; }
        if key == "b" || key == "B" { return "quote"; }
        if key == "8" || key == "*" { return "bullet"; }
        if key == "7" || key == "&" { return "ordered"; }
        if key == "9" || key == "(" { return "task"; }
    }
    if mods == (ui_shortcuts::MOD_CMD | ui_shortcuts::MOD_ALT) {
        if key == "c" || key == "C" { return "code_block"; }
        if key == "0" { return "paragraph"; }
        if key == "1" { return "h1"; }
        if key == "2" { return "h2"; }
        if key == "3" { return "h3"; }
        if key == "4" { return "h4"; }
        if key == "5" { return "h5"; }
        if key == "6" { return "h6"; }
    }
    return "";
}

fn md_move(ws: DesktopWorkspace&, md: const markdown::MdDocument&, backwards: bool, extend: bool) -> bool {
    let t = ws.tabs[ws.active_tab];
    let end = grapheme::utf16_len(ws.md_source[..]);
    let head = if t.md_head < 0 { end } else { t.md_head };
    let anchor = if t.md_anchor < 0 { end } else { t.md_anchor };
    if !extend && anchor != head {
        let edge = if backwards { min(anchor,head) } else { max(anchor,head) };
        return md_select(ws,edge,edge);
    }
    let here = grapheme::utf16_to_byte_offset(ws.md_source[..],head);
    var stops: i64[>..] = [];
    var base = 0;
    if t.md_mode == markdown::MODE_VISUAL {
        let first,last = markdown::cell_at(md,here);
        if first >= 0 {
            base = first;
            markdown::cell_offsets(ws.md_source[first..last],stops);
        }
    }
    if stops.len == 0 { grapheme::offsets(ws.md_source[..],stops); }
    var next = here;
    for p in stops {
        if backwards && base+p < here { next = base+p; }
        if !backwards && base+p > here { next = base+p; break; }
    }
    let to = grapheme::utf16_len(ws.md_source[..next]);
    return md_select(ws,if extend { anchor } else { to },to);
}

fn pdf_after_page_edit(t: TabEntry&, page: i64) {
    pdf_leave_text(t);
    t.pdf_search = koffice_surface::PdfSearch { .. };
    t.active_page = page;
    t.pdf_organizer = false;
    t.pdf_confirm = false;
}

fn insert_pdf_blank(ws: DesktopWorkspace&, doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&,
    calc: formula::Workbook&, deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&) -> bool {
    if ws.session.port != 0 || ws.tabs[ws.active_tab].pdf_confirm { return false; }
    let page = pdoc.active_page;
    return commit_local(ws,doc,sheet,calc,deck,md,pdoc,Edit { kind: EDIT_PDF_INSERT, row: page, col: page+1, .. },"");
}

fn pdf_organizer_action(ws: DesktopWorkspace&, action: i64,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&) -> bool {
    var t = ws.tabs[ws.active_tab];
    if ws.session.port != 0 || !t.pdf_organizer { return false; }
    let page = pdoc.active_page;
    if !koffice_surface::pdf_organizer_enabled(action,pdoc,t.pdf_confirm) { return true; }
    if action == koffice_surface::PDF_ORG_INSERT {
        return insert_pdf_blank(ws,doc,sheet,calc,deck,md,pdoc);
    } else if action == koffice_surface::PDF_ORG_ROTATE {
        if !commit_local(ws,doc,sheet,calc,deck,md,pdoc,Edit { kind: EDIT_ROTATE, row: page, delta: 90, .. },"") { return false; }
        ws.tabs[ws.active_tab].pdf_organizer = false;
        return true;
    } else if action == koffice_surface::PDF_ORG_DELETE {
        if t.pdf_confirm {
            return commit_local(ws,doc,sheet,calc,deck,md,pdoc,Edit { kind: EDIT_PDF_DELETE, row: page, .. },"");
        }
        t.pdf_confirm = true;
    } else if action == koffice_surface::PDF_ORG_EARLIER || action == koffice_surface::PDF_ORG_LATER {
        let to = if action == koffice_surface::PDF_ORG_EARLIER { page-1 } else { page+1 };
        return commit_local(ws,doc,sheet,calc,deck,md,pdoc,Edit { kind: EDIT_PDF_SWAP, row: page, col: to, .. },"");
    } else if action == koffice_surface::PDF_ORG_CLOSE || action == koffice_surface::PDF_ORG_NAV {
        if action == koffice_surface::PDF_ORG_NAV { pdoc.nav_open = !pdoc.nav_open; }
        t.pdf_organizer = false;
        t.pdf_confirm = false;
    } else {
        pdf_go_to(t,pdoc,if action == koffice_surface::PDF_ORG_PREV { page-1 } else { page+1 });
    }
    ws.tabs[ws.active_tab] = t;
    return true;
}

fn pdf_leave_text(t: TabEntry&) {
    t.pdf_id = 0;
    t.pdf_anchor = -1;
    t.pdf_caret = -1;
    t.pdf_x = 0.15;
    t.pdf_y = 0.25;
}

fn pdf_go_to(t: TabEntry&, pdoc: pdf::PdfDocument&, page: i64) {
    pdf_leave_text(t);
    pdoc.active_page = page;
    t.active_page = page;
}

fn pdf_find(t: TabEntry&, pdoc: pdf::PdfDocument&, backwards: bool) {
    var s = t.pdf_search;
    var hits: pdf::PdfSearchHit[>..] = [];
    var index = s.current;
    if s.count > 0 {
        if backwards { index = (s.current + s.count - 2) % s.count; }
        else { index %= s.count; }
    }
    s.count = pdf::search_window(pdoc,trim(s.query[..]),hits,index,1);
    if hits.len > 0 {
        s.hit = hits[0];
        s.current = index+1;
        pdf_go_to(t,pdoc,s.hit.page_index);
    } else { s.current = 0; }
    t.pdf_search = s;
}

fn pdf_click(t: TabEntry&, pdoc: pdf::PdfDocument&, width: i64, height: i64, x: i64, y: i64, local: bool) -> bool,bool {
    let left,top,w = koffice_surface::pdf_search_rect(width,t.pdf_search);
    if x >= left && x < left+w && y >= top && y < top+30 {
        pdf_leave_text(t);
        pdoc.active_tool = pdf::TOOL_SELECT;
        t.pdf_search.focused = true;
        let dx = left+w-x;
        if w >= 40 && dx <= 48 {
            if t.pdf_search.count > 0 { pdf_find(t,pdoc,dx > 24); }
        } else if w >= 40 && dx <= 72 {
            t.pdf_search = koffice_surface::PdfSearch { focused: true, .. };
        }
        return true,false;
    }
    let select = if width > 960 { 262 } else { 203 };
    if local && width > 480 && y >= 3 && y < 33 && x >= select && x < select+30 {
        pdf_leave_text(t);
        t.pdf_search.focused = false;
        pdoc.active_tool = pdf::TOOL_SELECT;
        return true,false;
    }
    let tool = select+160;
    if local && width > 554 && y >= 3 && y < 33 && x >= tool && x < tool+30 {
        pdf_leave_text(t);
        t.pdf_search.focused = false;
        pdoc.active_tool = pdf::TOOL_FREETEXT;
        return true,false;
    }
    if y < 40 || (width <= 480 && y < 76) { return false,false; }
    t.pdf_search.focused = false;
    let spec = koffice_surface::PdfSurfaceSpec { width: width, height: height, .. };
    let rail = koffice_surface::pdf_rail(spec,pdoc);
    if x < rail.width {
        let page = koffice_surface::pdf_thumbnail_hit(rail,x,y);
        if page >= 0 { pdf_go_to(t,pdoc,page); }
        return true,false;
    }
    if !local { return true,false; }
    let u,v = koffice_surface::pdf_point(spec,pdoc,x,y);
    pdf_leave_text(t);
    if u < 0 || u >= 1 || v < 0 || v >= 1 { return true,false; }
    if pdoc.active_tool != pdf::TOOL_FREETEXT {
        for a in pdoc.annotations {
            if a.page_index == pdoc.active_page && a.kind == pdf::TOOL_FREETEXT && !a.deleted &&
               u >= a.x && u < a.x+a.w && v >= a.y && v < a.y+a.h { t.pdf_id = a.id; }
        }
    }
    t.pdf_x = min(u,0.55);
    t.pdf_y = min(v,0.92);
    let place = pdoc.active_tool == pdf::TOOL_FREETEXT;
    pdoc.active_tool = pdf::TOOL_SELECT;
    return true,place;
}

// UTF-8 byte positions. Reopening an annotation without an explicit
// selection places the insertion point after the last grapheme.
fn pdf_step_caret(anchor: i64, head: i64, adjacent: i64, forward: bool, extend: bool) -> i64
    requires positions: anchor >= 0 && anchor <= 256 && head >= 0 && head <= 256 && adjacent >= 0 && adjacent <= 256
    requires neighbor: (forward && adjacent >= head) || (!forward && adjacent <= head)
    ensures bounded: result >= 0 && result <= 256
    ensures move: (!extend && anchor != head) || result == adjacent
    ensures left: extend || forward || anchor == head || (result <= anchor && result <= head && (result == anchor || result == head))
    ensures right: extend || !forward || anchor == head || (result >= anchor && result >= head && (result == anchor || result == head))
{
    if extend || anchor == head { return adjacent; }
    if forward { return max(anchor,head); }
    return min(anchor,head);
}

fn pdf_positions(t: const TabEntry&, text: const u8[:]) -> i64,i64,i64,i64 {
    var anchor = text.len;
    var head = text.len;
    var prev = 0;
    var next = text.len;
    var stops: i64[>..] = [];
    grapheme::offsets(text,stops);
    for pos in stops {
        if pos == t.pdf_anchor { anchor = pos; }
        if pos == t.pdf_caret { head = pos; }
    }
    for pos in stops {
        if pos < head { prev = pos; }
        if pos > head { next = pos; break; }
    }
    return anchor,head,prev,next;
}

fn pdf_move(t: TabEntry&, pdoc: const pdf::PdfDocument&, key: const u8[:], mods: i64) -> bool {
    let index = pdf::free_text_index(pdoc,pdoc.active_page,t.pdf_id);
    if index < 0 || t.pdf_search.focused { return false; }
    let a = pdoc.annotations[index];
    let text = if a.placeholder { "" } else { a.text[..] };
    let anchor,head,prev,next = pdf_positions(t,text);
    let extend = (mods & ui_shortcuts::MOD_SHIFT) != 0;
    let command = (mods & ui_shortcuts::MOD_CMD) != 0;
    if command && (key == "a" || key == "A") {
        t.pdf_anchor = 0;
        t.pdf_caret = text.len;
        return true;
    }
    if key == "Home" || (command && key == "ArrowLeft") { t.pdf_caret = 0; }
    else if key == "End" || (command && key == "ArrowRight") { t.pdf_caret = text.len; }
    else if key == "ArrowLeft" { t.pdf_caret = pdf_step_caret(anchor,head,prev,false,extend); }
    else if key == "ArrowRight" { t.pdf_caret = pdf_step_caret(anchor,head,next,true,extend); }
    else { return false; }
    t.pdf_anchor = if extend { anchor } else { t.pdf_caret };
    return true;
}

fn pdf_input(ws: DesktopWorkspace&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&, insert: const u8[:], back: bool, forward_delete: bool = false) -> bool {
    var t = ws.tabs[ws.active_tab];
    if t.pdf_organizer { return true; }
    if t.pdf_search.focused {
        update_search_field(t.pdf_search.query,insert,back);
        t.pdf_search.count = 0;
        t.pdf_search.current = 0;
        ws.tabs[ws.active_tab] = t;
        return true;
    }
    let index = pdf::free_text_index(pdoc,pdoc.active_page,t.pdf_id);
    if index < 0 && (back || forward_delete) { return false; }
    var original: u8[..256] = [];
    if index >= 0 && !pdoc.annotations[index].placeholder { original.append(pdoc.annotations[index].text[..]); }
    let anchor,head,prev,next = pdf_positions(t,original[..]);
    var lo = min(anchor,head);
    var hi = max(anchor,head);
    if lo == hi {
        if back { lo = prev; }
        if forward_delete { hi = next; }
    }
    if hi == lo && insert.len == 0 { return true; }
    if insert.len > 256 || !unicode::valid_utf8(insert) ||
       koffice_surface::prompt_replacement(original.len,lo,hi,insert.len) < 0 { return fail(ws,"invalid_pdf_text"); }
    var text: u8[..256] = [];
    text.append(original[..lo]);
    text.append(insert);
    text.append(original[hi..]);
    var stops: i64[>..] = [];
    grapheme::offsets(text[..],stops);
    var caret = text.len;
    for pos in stops { if pos >= lo+insert.len { caret = pos; break; } }
    let ed = Edit { pdf_id: if index >= 0 { t.pdf_id } else { 0 },
        before_anchor: anchor, before_head: head, after_anchor: caret, after_head: caret,
        pdf_x: t.pdf_x, pdf_y: t.pdf_y, row: pdoc.active_page, .. };
    return commit_edit(ws,doc,sheet,calc,deck,md,pdoc,ed,text[..]);
}

fn commit_text(ws: DesktopWorkspace&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&, text: const u8[:]) -> bool {
    var t = ws.tabs[ws.active_tab];
    t.ime_composing = false;
    t.ribbon.ime_composing = false;
    ws.tabs[ws.active_tab] = t;
    if text.len == 0 { return true; }
    if t.surface == kgpui_theme::SURFACE_MARKDOWN && t.md_head >= 0 {
        return md_format(ws,doc,sheet,calc,deck,md,pdoc,"replace",text,"");
    }
    if t.surface == kgpui_theme::SURFACE_DOCUMENT && t.caret_paragraph > 0 {
        return edit_selection(ws,doc,sheet,calc,deck,md,pdoc,text);
    }
    var ed = Edit { row: t.active_row, col: t.active_col, .. };
    if t.surface == kgpui_theme::SURFACE_PRESENTATION {
        ed.row = deck.active_slide;
        if t.notes_focused { return notes_input(ws,doc,sheet,calc,deck,md,pdoc,text,false); }
    }
    if t.surface == kgpui_theme::SURFACE_PDF {
        return pdf_input(ws,doc,sheet,calc,deck,md,pdoc,text,false);
    }
    if t.surface == kgpui_theme::SURFACE_SPREADSHEET && t.text_format == 0 {
        if starts_with(text, "=") {
            ed.kind = EDIT_FORMULA;
            return commit_edit(ws, doc, sheet, calc, deck, md, pdoc, ed, text[1..]);
        }
        let _, number = formula::parse_f64_strict(text);
        if number { ed.kind = EDIT_NUMBER; }
    }
    return commit_edit(ws, doc, sheet, calc, deck, md, pdoc, ed, text);
}

fn move_history(ws: DesktopWorkspace&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&, redo: bool) -> bool {
    var t = ws.tabs[ws.active_tab];
    if ws.session.port != 0 { return fail(ws,"room_use_version_restore"); }
    if t.path_len == 0 { return false; }
    if redo {
        if t.redo_depth == 0 { return true; }
        t.cursor = if t.cursor < 0 { t.first } else { ws.edits[t.cursor].next };
        t.undo_depth++;
        t.redo_depth--;
    } else {
        if t.undo_depth == 0 { return true; }
        t.cursor = ws.edits[t.cursor].previous;
        t.undo_depth--;
        t.redo_depth++;
    }
    t.content_gen++;
    t.dirty = t.cursor != t.saved_cursor;
    if t.surface == kgpui_theme::SURFACE_MARKDOWN {
        let ed = ws.edits[if redo { t.cursor } else { ws.tabs[ws.active_tab].cursor }];
        t.md_head = if redo { ed.after_head } else { ed.before_head };
        t.md_anchor = if redo { ed.after_anchor } else { ed.before_anchor };
    }
    if t.surface == kgpui_theme::SURFACE_PDF {
        let ed = ws.edits[if redo { t.cursor } else { ws.tabs[ws.active_tab].cursor }];
        if ed.kind == EDIT_PDF_SWAP || ed.kind == EDIT_PDF_DELETE || ed.kind == EDIT_PDF_INSERT || ed.kind == EDIT_PDF_MERGE || pdf_page_edit(ed.kind) {
            pdf_after_page_edit(t,if redo && ed.kind != EDIT_PDF_DELETE { ed.col } else { ed.row });
        }
    }
    if t.surface == kgpui_theme::SURFACE_PRESENTATION {
        let ed = ws.edits[if redo { t.cursor } else { ws.tabs[ws.active_tab].cursor }];
        if ed.kind == EDIT_SLIDE || slide_order_edit(ed.kind) {
            t.active_page = if redo { ed.col } else { ed.row };
            t.notes_focused = false;
        }
    }
    clear_selection(t);
    if t.surface == kgpui_theme::SURFACE_DOCUMENT {
        let ed = ws.edits[if redo { t.cursor } else { ws.tabs[ws.active_tab].cursor }];
        if ed.local_word {
            t.caret_paragraph = if redo { paragraph_after_edit(ed) } else { ed.row };
            t.anchor_byte = if redo { ed.after_anchor } else { ed.before_anchor };
            t.caret_byte = if redo { ed.after_head } else { ed.before_head };
        }
    }
    if !project(ws, t, doc, sheet, calc, deck, md, pdoc) {
        project(ws, ws.tabs[ws.active_tab], doc, sheet, calc, deck, md, pdoc);
        return fail(ws, "history_failed");
    }
    if t.surface == kgpui_theme::SURFACE_PRESENTATION { reveal_slide(t,deck,ws.width,editor_height(ws)); }
    if t.surface == kgpui_theme::SURFACE_PDF {
        t.active_page = pdoc.active_page;
        if pdf::free_text_index(pdoc,pdoc.active_page,t.pdf_id) < 0 { pdf_leave_text(t); }
        if !t.pdf_search.focused {
            let ed = ws.edits[if redo { t.cursor } else { ws.tabs[ws.active_tab].cursor }];
            if ed.kind == EDIT_TEXT && ed.row == pdoc.active_page {
                if ed.pdf_id > 0 || redo {
                    t.pdf_id = if ed.pdf_id > 0 { ed.pdf_id } else { pdoc.annotations[pdoc.annotations.len-1].id };
                    t.pdf_anchor = if redo { ed.after_anchor } else { ed.before_anchor };
                    t.pdf_caret = if redo { ed.after_head } else { ed.before_head };
                }
            }
        }
    }
    ws.tabs[ws.active_tab] = t;
    return true;
}

// Rebuild from the immutable open-time bytes and exactly the applied prefix.
// Saving twice never appends the last edit twice. Undo can cross a save.
// Byte ranges reference the immediately preceding version. Replay in
// chronological order, including comments and appends between replacements.
fn review_bytes(kind: const u8[:], source: const u8[:], text: const u8[:]) -> u8[>..] {
    if text.len <= 65 || text[64] != '\n' { return []; }
    let result = session_engine::edit_batch(kind,source,text[65..],2);
    if result.len == 0 || collab::sha256_hex_bytes(result[..])[..] != text[..64] { return []; }
    return result;
}

fn replay_review(book: opc::Book&, kind: const u8[:], text: const u8[:]) -> bool {
    var source: u8[>..] = [];
    if !opc::save_book(book,source) { return false; }
    let bytes = review_bytes(kind,source[..],text);
    var staged = opc::Book { .. };
    if bytes.len == 0 || !opc::open(bytes[..],staged) { return false; }
    opc::clone_book(staged,book);
    return true;
}

fn mutate_docx(book: opc::Book&, ed: Edit, text: const u8[:]) -> i64 {
    if ed.kind == room::REVIEW_BATCH {
        return if replay_review(book,"docx",text) { 1 } else { -1 };
    }
    if ed.kind == EDIT_FONT {
        if text.len == 0 { return -1; }
        var state = docx_format::LanguageSelection { .. };
        return docx_format::edit_selection(book,ed.row,ed.col,ed.delta,0,false,"",state,false,text);
    }
    if ed.kind == EDIT_PROOFING {
        var state = docx_format::LanguageSelection { .. };
        return docx_format::edit_selection(book,ed.row,ed.col,ed.delta,0,false,text,state,text.len == 0);
    }
    if ed.kind == EDIT_HEADING { return docx_heading::apply(book,ed.row,ed.delta); }
    if ed.kind >= EDIT_SPLIT_PARAGRAPH && ed.kind <= EDIT_JOIN_NEXT {
        let row = if ed.kind == EDIT_JOIN_PREVIOUS { ed.row-1 } else { ed.row };
        return if docx_breaks::paragraph_edit(book,row,ed.col,ed.delta,ed.kind == EDIT_SPLIT_PARAGRAPH) { 1 } else { -1 };
    }
    if ed.kind == room::FORMAT {
        if text.len != 2 || text[0] < '1' || text[0] > '4' || (text[1] != '0' && text[1] != '1') { return -1; }
        return if docx_format::apply(book,ed.row,ed.col,ed.delta,text[0] as i64 - 48,text[1] == '1') { 1 } else { -1 };
    }
    if ed.kind == room::REPLACE {
        if ed.col <= 0 || ed.col > text.len { return -1; }
        if text[..ed.col] == text[ed.col..] { return 0; }
        return docx_search::replace_all(book,text[..ed.col],text[ed.col..]);
    }
    if ed.kind == room::SPLICE {
        return if docx_splice::apply(book,ed.row,ed.col,ed.delta,text,ed.local_word) { 1 } else { -1 };
    }
    if ed.kind == EDIT_COMMENT {
        return if docx_review::add(book,ed.row,ed.author[..],text) >= 0 { 1 } else { -1 };
    }
    if ed.kind == EDIT_REPLY {
        return if docx_review::reply(book,ed.row,ed.author[..],text) { 1 } else { -1 };
    }
    if ed.kind == EDIT_RESOLVE {
        return if docx_review::resolve(book,ed.row,ed.delta == 1) { 1 } else { -1 };
    }
    return -1;
}

fn write_docx(ws: const DesktopWorkspace&, t: TabEntry, book: opc::Book&) -> bool {
    if t.cursor < 0 { return true; }
    var paragraphs = ooxml_edit::WordParagraphs { .. };
    var i = t.first;
    while i >= 0 {
        let ed = ws.edits[i];
        let text = ws.payloads[ed.off..ed.off + ed.size];
        if ed.kind == EDIT_TEXT {
            if !ooxml_edit::queue_paragraph(book,paragraphs,text) { return false; }
        } else if !ooxml_edit::flush_paragraphs(book,paragraphs) || mutate_docx(book,ed,text) < 0 {
            return false;
        }
        if i == t.cursor {
            return ooxml_edit::flush_paragraphs(book,paragraphs) &&
                   ooxml_edit::main_xml_error(opc::KIND_WORD,opc::read(book,"word/document.xml"),false).len == 0;
        }
        i = ed.next;
    }
    return false;
}

// Keep only the rectangle and command in the history. Every replay derives
// new style IDs from the workbook at that point, including previous changes.
fn apply_sheet_alignment(book: opc::Book&, ed: Edit, address: const u8[:]) -> bool {
    var sheets = ooxml::SheetList { .. };
    if !ooxml::list_sheets(book,sheets) || ed.sheet_id < 0 || ed.sheet_id >= sheets.items.len { return false; }
    let src = opc::read(book,ooxml::sheet_part(sheets,ed.sheet_id));
    var protection: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"sheetProtection",2,protection) || protection.len > 0 { return false; }
    let values: const u8[:][6] = ["left","center","right","top","center","bottom"];
    if ed.delta < 1 || ed.delta > values.len { return false; }
    var patch = xlsx_ops::CellFormat { .. };
    if ed.delta <= 3 { patch.horizontal.append(values[ed.delta-1]); }
    else { patch.vertical.append(values[ed.delta-1]); }
    let path = str("/",ooxml::sheet_name(sheets,ed.sheet_id),"/",address);
    var node: u8[>..] = [];
    return xlsx_ops::format_cell(book,path[..],patch,node).len == 0;
}

fn write_xlsx(ws: const DesktopWorkspace&, t: TabEntry, book: opc::Book&) -> bool {
    if t.cursor < 0 { return true; }
    var first = t.first;
    var i = first;
    while i >= 0 {
        let ed = ws.edits[i];
        if ed.kind == room::REVIEW_BATCH || ed.kind == EDIT_ALIGNMENT {
            // Flush ordinary grid edits in their historical order. A later
            // edit must not influence the values in a previously approved file.
            if first != i && !write_grid(ws,first,ed.previous,book) { return false; }
            let text = ws.payloads[ed.off..ed.off+ed.size];
            if ed.kind == EDIT_ALIGNMENT {
                if !apply_sheet_alignment(book,ed,text) { return false; }
            } else if !replay_review(book,"xlsx",text) { return false; }
            if i == t.cursor { return true; }
            first = ed.next;
        }
        if i == t.cursor { return write_grid(ws,first,i,book); }
        i = ed.next;
    }
    return false;
}

fn write_grid(ws: const DesktopWorkspace&, first: i64, last: i64, book: opc::Book&) -> bool {
    var sl = ooxml::SheetList { .. };
    if !ooxml::list_sheets(book, sl) || sl.items.len == 0 { return false; }
    // Project once into a fresh workbook so a formula uses the final value
    // of a later edit on another sheet. Leave untouched XML parts intact.
    var model = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    if !read_xlsx(book,model,calc) { return false; }
    var changed: bool[>..] = [];
    var formulas: i64[>..] = [];
    var previous: formula::Value[>..] = [];
    for cell, index in calc.cells {
        if cell.has_formula {
            formulas.push(index);
            previous.push(cell.cached);
        }
    }
    var i = first;
    while i >= 0 {
        let ed = ws.edits[i];
        if !apply_sheet_value(ed, ws.payloads[ed.off..ed.off + ed.size], calc) { return false; }
        let rows,cols = room::extent(ed.kind,ed.delta);
        for dr in rows {
            for dc in cols {
                let idx = formula::find_cell(calc,ed.sheet_id,ed.row+dr,ed.col+dc);
                if idx < 0 { return false; }
                if changed.len <= idx { changed.resize(idx + 1, false); }
                changed[idx] = true;
            }
        }
        if i == last { break; }
        i = ed.next;
    }
    if i != last { return false; }
    let _ = xlsx_ops::derived_calculation(book,sl,calc);
    var out: u8[>..] = [];
    // A read-only worksheet should be byte-identical unless a dependent
    // formula actually changed its result. Never reserialize unrelated cells.
    for index, n in formulas {
        if index < changed.len && changed[index] { continue; }
        let before = previous[n];
        let after = calc.cells[index].cached;
        if after.kind == formula::VAL_ERROR && after.text[..] == "#NAME?" { continue; }
        if before.kind == after.kind && before.num == after.num &&
           before.flag == after.flag && before.text[..] == after.text[..] { continue; }
        let path = ooxml::sheet_part(sl, calc.cells[index].sheet);
        out.clear();
        if !xlsx_io::patch_cell(opc::read(book, path), calc, index, true, out) ||
           !xml_dom::validate(out[..]) || !opc::set_part(book, path, out[..]) { return false; }
    }
    for index in changed.len {
        if !changed[index] { continue; }
        let path = ooxml::sheet_part(sl, calc.cells[index].sheet);
        out.clear();
        if !xlsx_io::patch_cell(opc::read(book, path), calc, index, false, out) ||
           !xml_dom::validate(out[..]) || !opc::set_part(book, path, out[..]) { return false; }
    }
    return true;
}

fn serialize(ws: const DesktopWorkspace&, t: TabEntry,
    deck: const pptx::PresentationDeck&, pdoc: const pdf::PdfDocument&, out: u8[>..]&) -> bool {
    let raw = tab_source(ws, t);
    if t.cursor == -1 { out.append(raw); return true; }
    if t.text_format != 0 { out.append(ws.local_bytes[..]); return true; }
    if t.surface == kgpui_theme::SURFACE_MARKDOWN {
        out.append(ws.md_source[..]);
        return true;
    }
    if t.surface == kgpui_theme::SURFACE_PDF {
        var check = pdf::PdfDocument { .. };
        return pdf::export_organized_pdf(pdoc, out) && pdf::open_bytes(out[..], check);
    }
    var verify = opc::Book { .. };
    var book = opc::Book { .. };
    if !opc::open(raw, book) { return false; }
    if t.surface == kgpui_theme::SURFACE_PRESENTATION {
        if !write_slides(ws,t,book) { return false; }
        var slides = ooxml::SheetList { .. };
        if !ooxml::list_slides(book, slides) || slides.items.len != deck.slides.len { return false; }
    } else if t.surface == kgpui_theme::SURFACE_DOCUMENT {
        if !write_docx(ws, t, book) { return false; }
    } else if !write_xlsx(ws, t, book) { return false; }
    return opc::save_book(book, out) && opc::open(out[..], verify);
}

fn save_active_to_disk(ws: DesktopWorkspace&,
    sheet: xlsx::SpreadsheetModel&, deck: pptx::PresentationDeck&, pdoc: pdf::PdfDocument&) -> bool {
    if !policy::tab_index_valid(ws.active_tab, ws.tabs.len) { return false; }
    let idx = ws.active_tab;
    let t = ws.tabs[idx];
    if t.cell_input.active { return fail(ws,"uncommitted_cell_edit"); }
    if !t.open || t.path_len == 0 { return fail(ws, "missing_path"); }
    let path = tab_path(ws, t);
    if !room::may_export(ws.session,path) { return fail(ws,"protected_room_source"); }
    var out: u8[>..] = [];
    if t.dirty && !serialize(ws, t, deck, pdoc, out) { return fail(ws, "export_failed"); }
    var persist = t.dirty;
    // A clean explicit first save or undo back to the imported version can
    // still have derived data to persist. Never bind this to undo history.
    if t.text_format == 0 && t.surface == kgpui_theme::SURFACE_SPREADSHEET && ws.session.port == 0 &&
       (t.dirty || t.save_count == 0) {
        var book = opc::Book { .. };
        if !opc::open(if t.dirty { out[..] } else { tab_source(ws,t) },book) { return fail(ws,"export_failed"); }
        let count,ok = xlsx_ops::recalculate_book(book,true);
        if ok && count > 0 {
            var verify = opc::Book { .. };
            out.clear();
            if !opc::save_book(book,out) || !opc::open(out[..],verify) { return fail(ws,"export_failed"); }
            persist = true;
        }
    }
    let resolved = save_recovery::location(path);
    if resolved.len == 0 { return fail(ws,"file_read_failed"); }
    if stat_kind(path,false) != 1 || !save_recovery::digest_matches(resolved[..],t.disk_path[..]) {
        return fail(ws,"file_changed_on_disk");
    }
    let error = save_recovery::save(resolved[..],t.disk_revision[..],out[..],persist);
    if error.len > 0 { return fail(ws,error); }
    if persist { ws.tabs[idx].disk_revision = crypto::sha256(out[..]); }
    ws.tabs[idx].save_count++;
    ws.tabs[idx].saved_cursor = t.cursor;
    if policy::clear_dirty_after_save(true, t.content_gen, ws.tabs[idx].content_gen) {
        ws.tabs[idx].saved_gen = t.content_gen;
        ws.tabs[idx].dirty = false;
        if t.surface == kgpui_theme::SURFACE_SPREADSHEET { sheet.dirty = false; }
        if t.surface == kgpui_theme::SURFACE_PRESENTATION { deck.dirty = false; }
        if t.surface == kgpui_theme::SURFACE_PDF { pdoc.dirty = false; }
    }
    ws.last_error.clear();
    return true;
}

fn j_int(n: json::Node?, fb: i64) -> i64 {
    guard n else { return fb; }
    match n.val {
        Int v => { return v.v; },
        _ => { return fb; },
    }
}

fn set_composition(ws: DesktopWorkspace&, composing: bool) -> bool {
    ws.tabs[ws.active_tab].ime_composing = composing;
    ws.tabs[ws.active_tab].ribbon.ime_composing = composing;
    return true;
}

fn command(ws: DesktopWorkspace&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&, cm: ui_context::ContextMenu&, cmd: i64) -> bool {
    let height = editor_height(ws);
    var t = ws.tabs[ws.active_tab];
    if t.cell_input.active {
        if cmd == ui_shortcuts::CMD_ESCAPE && !t.ime_composing { return finish_cell(ws,doc,sheet,calc,deck,md,pdoc,true); }
        if cmd == ui_shortcuts::CMD_SAVE { return save_cell(ws,doc,sheet,calc,deck,md,pdoc); }
        if cmd != ui_shortcuts::CMD_NONE && cmd != ui_shortcuts::CMD_ESCAPE {
            if !finish_cell(ws,doc,sheet,calc,deck,md,pdoc) { return false; }
            t = ws.tabs[ws.active_tab];
        }
    }
    if t.surface == kgpui_theme::SURFACE_DOCUMENT && cmd >= ui_shortcuts::CMD_BOLD && cmd <= ui_shortcuts::CMD_UNDERLINE {
        return format_selection(ws,doc,sheet,calc,deck,md,pdoc,cmd-ui_shortcuts::CMD_BOLD+1,true,false);
    }
    if cmd == ui_shortcuts::CMD_UNDO || cmd == ui_shortcuts::CMD_REDO {
        return move_history(ws, doc, sheet, calc, deck, md, pdoc, cmd == ui_shortcuts::CMD_REDO);
    } else if cmd == ui_shortcuts::CMD_SAVE {
        let saved = save_active_to_disk(ws, sheet, deck, pdoc);
        if t.surface == kgpui_theme::SURFACE_PDF { ws.tabs[ws.active_tab].pdf_save_failed = !saved; }
        return saved;
    } else if cmd == ui_shortcuts::CMD_FIND || cmd == ui_shortcuts::CMD_REPLACE {
        if t.surface == kgpui_theme::SURFACE_PDF {
            if cmd == ui_shortcuts::CMD_REPLACE { return false; }
            pdf_leave_text(t);
            pdoc.active_tool = pdf::TOOL_SELECT;
            t.pdf_search.focused = true;
            ws.tabs[ws.active_tab] = t;
            return true;
        }
        ui_dialogs::open_dialog(t.overlay, ui_dialogs::DIALOG_FIND_REPLACE);
        t.ribbon.dialog_open = true;
    } else if cmd == ui_shortcuts::CMD_TOGGLE_RIBBON {
        ui_chrome::toggle_collapsed_shortcut(t.ribbon);
        if t.surface == kgpui_theme::SURFACE_PRESENTATION { reveal_slide(t,deck,ws.width,height); }
    } else if cmd == ui_shortcuts::CMD_ESCAPE {
        if t.ime_composing { return set_composition(ws, false); }
        ui_dialogs::dismiss_top_layer(t.overlay, false);
        if !t.overlay.context_menu_open { cm.open = false; }
        t.ribbon.dialog_open = t.overlay.active_dialog != ui_dialogs::DIALOG_NONE;
    } else if cmd == ui_shortcuts::CMD_MD_VISUAL {
        t.md_preview_focused = false;
        t.md_mode = markdown::MODE_VISUAL;
    } else if cmd == ui_shortcuts::CMD_MD_SOURCE {
        t.md_preview_focused = false;
        t.md_mode = markdown::MODE_SOURCE;
    } else if cmd == ui_shortcuts::CMD_MD_SPLIT {
        t.md_preview_focused = false;
        t.md_mode = markdown::MODE_SPLIT;
    } else if cmd == ui_shortcuts::CMD_ZOOM_IN || cmd == ui_shortcuts::CMD_ZOOM_OUT {
        let delta = if cmd == ui_shortcuts::CMD_ZOOM_IN { 10 } else { -10 };
        if policy::zoom_pct_bounded(t.zoom_pct + delta) { t.zoom_pct += delta; }
    } else if cmd == ui_shortcuts::CMD_ZOOM_RESET {
        t.zoom_pct = 100;
    } else {
        return false;
    }
    if t.surface == kgpui_theme::SURFACE_PDF { pdoc.zoom_pct = t.zoom_pct; }
    if t.surface == kgpui_theme::SURFACE_PRESENTATION && t.slide_view == pptx::VIEW_SORTER &&
       (cmd == ui_shortcuts::CMD_ZOOM_IN || cmd == ui_shortcuts::CMD_ZOOM_OUT || cmd == ui_shortcuts::CMD_ZOOM_RESET) {
        reveal_slide(t,deck,ws.width,height);
    }
    ws.tabs[ws.active_tab] = t;
    if t.surface == kgpui_theme::SURFACE_SPREADSHEET && (cmd == ui_shortcuts::CMD_ZOOM_IN ||
        cmd == ui_shortcuts::CMD_ZOOM_OUT || cmd == ui_shortcuts::CMD_ZOOM_RESET || cmd == ui_shortcuts::CMD_TOGGLE_RIBBON) {
        reveal_grid_selection(ws,sheet);
    }
    return true;
}

fn shortcut(ws: DesktopWorkspace&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&, cm: ui_context::ContextMenu&, key: const u8[:], mods: i64) -> bool {
    let height = editor_height(ws);
    let t = ws.tabs[ws.active_tab];
    let modal = t.overlay.active_dialog != ui_dialogs::DIALOG_NONE;
    if !modal && !t.ime_composing && !cm.open && !t.notes_focused &&
       t.surface == kgpui_theme::SURFACE_PRESENTATION {
        if mods == 0 && key == "Enter" && t.slide_view == pptx::VIEW_SORTER {
            show_slide_view(ws.tabs[ws.active_tab],deck,ws.width,height,pptx::VIEW_NORMAL);
            return true;
        }
        if mods == 0 && deck.slides.len > 0 && (key == "ArrowUp" || key == "ArrowDown" ||
           key == "ArrowLeft" || key == "ArrowRight" || key == "Home" || key == "End") {
            let delta = if key == "ArrowUp" || key == "ArrowLeft" { -1 } else { 1 };
            let last = deck.slides.len - 1;
            let index = if key == "Home" { 0 } else if key == "End" { last } else { clamp(deck.active_slide+delta,0,last) };
            select_slide(ws.tabs[ws.active_tab],deck,index,ws.width,height);
            return true;
        }
        if t.slide_press >= 0 && (key == "Escape" || key == "Esc") {
            ws.tabs[ws.active_tab].slide_press = -1;
            ws.tabs[ws.active_tab].slide_drop = -1;
            return true;
        }
    }
    if !modal && !t.ime_composing && !cm.open && !t.notes_focused &&
       t.surface == kgpui_theme::SURFACE_PRESENTATION && ws.session.port == 0 {
        if mods == ui_shortcuts::MOD_CMD {
            let action = if key == "c" || key == "C" { "copy_slide" } else if key == "x" || key == "X" { "cut_slide" }
                         else if key == "v" || key == "V" { "paste_slide" } else { "" };
            if action.len != 0 { return slide_clipboard(ws,doc,sheet,calc,deck,md,pdoc,action); }
        }
        if mods == ui_shortcuts::MOD_CMD && (key == "d" || key == "D") {
            return commit_local(ws,doc,sheet,calc,deck,md,pdoc,Edit { kind: EDIT_DUPLICATE_SLIDE, .. },"");
        }
        if mods == 0 && (key == "Delete" || key == "Backspace") {
            if deck.slides.len <= 1 { return true; }
            return commit_local(ws,doc,sheet,calc,deck,md,pdoc,Edit { kind: EDIT_DELETE_SLIDE, .. },"");
        }
    }
    if !modal && !t.ime_composing && t.surface == kgpui_theme::SURFACE_PDF {
        if t.pdf_organizer {
            let action = if key == "Escape" || key == "Esc" { koffice_surface::PDF_ORG_CLOSE }
                else if key == "ArrowLeft" { koffice_surface::PDF_ORG_PREV }
                else if key == "ArrowRight" { koffice_surface::PDF_ORG_NEXT }
                else if (!t.pdf_confirm && key == "Delete") || (t.pdf_confirm && key == "Enter") { koffice_surface::PDF_ORG_DELETE }
                else { 0 };
            return pdf_organizer_action(ws,action,doc,sheet,calc,deck,md,pdoc);
        }
        if t.pdf_search.focused && key == "Enter" {
            pdf_find(ws.tabs[ws.active_tab],pdoc,(mods & ui_shortcuts::MOD_SHIFT) != 0);
            return true;
        }
        if pdf_move(ws.tabs[ws.active_tab],pdoc,key,mods) { return true; }
        if mods == 0 && key == "Delete" && !t.pdf_search.focused && t.pdf_id != 0 {
            return pdf_input(ws,doc,sheet,calc,deck,md,pdoc,"",false,true);
        }
        if mods == 0 && key == "Backspace" {
            return pdf_input(ws,doc,sheet,calc,deck,md,pdoc,"",true);
        }
        if key == "Escape" || key == "Esc" {
            pdf_leave_text(ws.tabs[ws.active_tab]);
            ws.tabs[ws.active_tab].pdf_search = koffice_surface::PdfSearch { .. };
            pdoc.active_tool = pdf::TOOL_SELECT;
        }
    }
    if !modal && !t.ime_composing && t.surface == kgpui_theme::SURFACE_MARKDOWN {
        if mods == ui_shortcuts::MOD_CMD && (key == "a" || key == "A") {
            return md_select(ws,0,grapheme::utf16_len(ws.md_source[..]));
        }
        if (mods == 0 || mods == ui_shortcuts::MOD_SHIFT) && (key == "ArrowLeft" || key == "ArrowRight") {
            return md_move(ws,md,key == "ArrowLeft",mods != 0);
        }
        if key == "Tab" && (mods == 0 || mods == ui_shortcuts::MOD_SHIFT) &&
           t.md_mode == markdown::MODE_VISUAL && t.md_head >= 0 && !t.md_preview_focused &&
           !cm.open && ws.session.port == 0 {
            var row: u8[>..] = [];
            let move = markdown::cell_move(md,ws.md_source[..],t.md_anchor,t.md_head,mods != 0,row);
            if move.anchor < 0 { return false; }
            if move.insert_at >= 0 {
                let ed = Edit { before_anchor: t.md_anchor, before_head: t.md_head,
                    after_anchor: move.anchor, after_head: move.head, kind: EDIT_MARKDOWN,
                    row: move.insert_at, col: move.insert_at, .. };
                if !commit_local(ws,doc,sheet,calc,deck,md,pdoc,ed,row[..]) { return false; }
            }
            return md_select(ws,move.anchor,move.head);
        }
        if mods == 0 && t.md_head >= 0 && (key == "Enter" || key == "Backspace") {
            if key == "Backspace" && t.md_head == t.md_anchor && !md_move(ws,md,true,true) { return false; }
            return md_format(ws,doc,sheet,calc,deck,md,pdoc,"replace",if key == "Enter" { "\n" } else { "" },"");
        }
        if mods == ui_shortcuts::MOD_CMD && (key == "k" || key == "K") { return md_open_prompt(ws,false); }
        let op = md_shortcut(key,mods);
        if op.len > 0 { return md_format(ws,doc,sheet,calc,deck,md,pdoc,op,"",""); }
    }
    if !modal && !t.ime_composing && t.surface == kgpui_theme::SURFACE_DOCUMENT && t.text_format == 0 &&
        doc.blocks.len == 1 && mods == ui_shortcuts::MOD_CMD && (key == "a" || key == "A") {
        ws.tabs[ws.active_tab].caret_paragraph = 1;
        ws.tabs[ws.active_tab].anchor_byte = 0;
        ws.tabs[ws.active_tab].caret_byte = doc.blocks[0].text_len;
        return true;
    }
    let cmd = ui_shortcuts::dispatch_shortcut(t.surface, key, mods, t.ime_composing, modal);
    if !modal && !t.ime_composing && t.surface == kgpui_theme::SURFACE_DOCUMENT &&
        mods == (ui_shortcuts::MOD_CMD | ui_shortcuts::MOD_SHIFT) && (key == "x" || key == "X") {
        return format_selection(ws,doc,sheet,calc,deck,md,pdoc,4,true,false);
    }
    if cmd == ui_shortcuts::CMD_NONE && (modal || t.ime_composing) { return true; }
    return command(ws, doc, sheet, calc, deck, md, pdoc, cm, cmd);
}

fn first_grid_cell(ws: const DesktopWorkspace&, t: TabEntry&, sheet: xlsx::SpreadsheetModel&) {
    let lo = koffice_surface::office_layout(ws.width,editor_height(ws),t.ribbon.collapsed,t.surface);
    let y,x = koffice_surface::sheet_axes(lo,sheet,t.zoom_pct,t.sheet_origin);
    let row = koffice_surface::initial_grid_index(y,sheet.row_dimensions[..]);
    let col = koffice_surface::initial_grid_index(x,sheet.column_dimensions[..]);
    if row < 0 || col < 0 { return; }
    t.active_row = row;
    t.active_col = col;
    t.range_row = row;
    t.range_col = col;
    t.sheet_origin.through_col = col;
    sheet.active_row = row;
    sheet.active_col = col;
}

fn switch_sheet(ws: DesktopWorkspace&, sheet: xlsx::SpreadsheetModel&, index: i64) -> bool {
    if !policy::tab_index_valid(ws.active_tab, ws.tabs.len) { return false; }
    var t = ws.tabs[ws.active_tab];
    if t.surface != kgpui_theme::SURFACE_SPREADSHEET || index < 0 || index >= sheet.sheet_count {
        return fail(ws, "invalid_sheet");
    }
    if index == t.active_sheet { return true; }
    // Store each worksheet's cursor independently, including across file switches.
    var found = false;
    var restored = false;
    let current = SheetCursor { tab:ws.active_tab,sheet_id:t.active_sheet,row:t.active_row,col:t.active_col,
        range_row:t.range_row,range_col:t.range_col,sheet_origin:t.sheet_origin };
    var next = SheetCursor { tab:ws.active_tab,sheet_id:index,row:0,col:0,.. };
    for i in ws.sheet_cursors.len {
        let spot = ws.sheet_cursors[i];
        if spot.tab != ws.active_tab { continue; }
        if spot.sheet_id == index { next = spot; restored = true; }
        if spot.sheet_id == t.active_sheet {
            ws.sheet_cursors[i] = current;
            found = true;
        }
    }
    if !found { ws.sheet_cursors.push(current); }
    t.active_sheet = index;
    t.active_row = next.row;
    t.active_col = next.col;
    t.range_row = next.range_row;
    t.range_col = next.range_col;
    t.sheet_origin = next.sheet_origin;
    sheet.active_sheet = index;
    sheet.active_row = next.row;
    sheet.active_col = next.col;
    if !restored { first_grid_cell(ws,t,sheet); }
    ws.tabs[ws.active_tab] = t;
    return true;
}

fn requested_sheet(step: json::Node&, calc: const formula::Workbook&, switching: bool, current: i64) -> i64 {
    let ikey = if switching { "index" } else { "sheetIndex" };
    let nkey = if switching { "name" } else { "sheetName" };
    let name, named = json::as_string(json::member(step, nkey));
    let idx = j_int(json::member(step, ikey), -1);
    if named {
        let hit = formula::find_sheet(calc, name);
        if json::member(step, ikey) != null && hit != idx { return -1; }
        return hit;
    }
    if json::member(step, nkey) != null { return -1; }
    if !switching && json::member(step, ikey) == null { return current; }
    return idx;
}

fn select_cell(ws: DesktopWorkspace&,
    sheet: xlsx::SpreadsheetModel&, row: i64, col: i64) -> bool {
    if !policy::spreadsheet_coord_ok(row, col) { return false; }
    ws.tabs[ws.active_tab].active_row = row;
    ws.tabs[ws.active_tab].active_col = col;
    ws.tabs[ws.active_tab].range_row = row;
    ws.tabs[ws.active_tab].range_col = col;
    sheet.active_row = row;
    sheet.active_col = col;
    reveal_grid_selection(ws,sheet);
    return true;
}

fn reveal_grid_selection(ws: DesktopWorkspace&, sheet: const xlsx::SpreadsheetModel&) {
    var t = ws.tabs[ws.active_tab];
    let lo = koffice_surface::office_layout(ws.width,editor_height(ws),t.ribbon.collapsed,t.surface);
    let y,x = koffice_surface::sheet_axes(lo,sheet,t.zoom_pct,t.sheet_origin);
    t.sheet_origin.row = koffice_surface::reveal_band(y,sheet.row_dimensions[..],t.range_row);
    t.sheet_origin.col = koffice_surface::reveal_band(x,sheet.column_dimensions[..],t.range_col);
    t.sheet_origin.through_col = max(t.sheet_origin.through_col,t.range_col);
    ws.tabs[ws.active_tab] = t;
}

fn extend_grid_selection(ws: DesktopWorkspace&, sheet: const xlsx::SpreadsheetModel&, row: i64, col: i64) -> bool {
    if !select_range(ws,row,col) { return false; }
    reveal_grid_selection(ws,sheet);
    return true;
}

fn select_range(ws: DesktopWorkspace&, row: i64, col: i64) -> bool {
    var t = ws.tabs[ws.active_tab];
    if !policy::spreadsheet_coord_ok(row,col) { return false; }
    let rows = max(row,t.active_row)-min(row,t.active_row)+1;
    let cols = max(col,t.active_col)-min(col,t.active_col)+1;
    if rows*cols > xlsx_range::MAX_CELLS { return false; }
    t.range_row = row;
    t.range_col = col;
    ws.tabs[ws.active_tab] = t;
    return true;
}

fn write_range(ws: DesktopWorkspace&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&,
    kind: i64, row: i64, col: i64, rows: i64, cols: i64, text: const u8[:]) -> bool {
    if rows < 1 || cols < 1 || rows > 1024 || cols > 1024 || rows*cols > 1024 ||
        !policy::spreadsheet_coord_ok(row,col) || !policy::spreadsheet_coord_ok(row+rows-1,col+cols-1) {
        return fail(ws,"invalid_range");
    }
    if kind != 0 && !commit_edit(ws,doc,sheet,calc,deck,md,pdoc,Edit {
        kind: kind, row: row, col: col, delta: (rows-1)*1024+cols, .. },text) { return false; }
    return select_cell(ws,sheet,row,col) && extend_grid_selection(ws,sheet,row+rows-1,col+cols-1);
}

const NO_RESERVED_OUTPUTS: const u8[:][0] = [];

fn run_step(ws: DesktopWorkspace&, step: json::Node&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&, cm: ui_context::ContextMenu&,
    reserved: const u8[:][:], explicit_files: dictionary<u8[32],bool>&, new_export: bool) -> bool {
    let height = editor_height(ws);
    let act, valid = json::as_string(json::member(step, "action"));
    if !valid { return false; }
    if act == "input" {
        var q = kgpui_input::EventQueue { .. };
        kgpui_input::push_json_event(step,q);
        if q.events.len != 1 { return false; }
        let event = q.events[0];
        let handled = dispatch_ui_event(ws,event,doc,sheet,calc,deck,md,pdoc,cm);
        if policy::tab_index_valid(ws.active_tab,ws.tabs.len) &&
           ws.tabs[ws.active_tab].surface == kgpui_theme::SURFACE_PRESENTATION {
            // A scripted click is complete. Only an explicit mousedown can begin a drag.
            let name,_ = json::as_string(json::member(step,"type"));
            if name == "click" { ws.tabs[ws.active_tab].slide_press = -1; }
            if event.kind == kgpui_input::EVT_MOUSE_MOVE && ws.tabs[ws.active_tab].slide_press < 0 { return true; }
        }
        return handled;
    }
    if policy::tab_index_valid(ws.active_tab,ws.tabs.len) && (ws.tabs[ws.active_tab].md_prompt.kind.len > 0 ||
       ws.tabs[ws.active_tab].font_picker.open || ws.tabs[ws.active_tab].overlay.active_dialog == word_proofing::DIALOG ||
       (ws.tabs[ws.active_tab].surface == kgpui_theme::SURFACE_SPREADSHEET &&
        ws.tabs[ws.active_tab].overlay.active_dialog == ui_dialogs::DIALOG_FORMAT_CELLS)) {
        if act != "shortcut" && act != "dismiss_escape" { return false; }
        var ev = kgpui_input::UiEvent { kind: kgpui_input::EVT_KEY_DOWN, .. };
        let key, _ = json::as_string(json::member(step,"key"));
        if key.len > 32 { return false; }
        ev.key.append(if act == "dismiss_escape" { "Escape" } else { key });
        ev.mods = j_int(json::member(step,"mods"),ui_shortcuts::MOD_CMD);
        return dispatch_ui_event(ws,ev,doc,sheet,calc,deck,md,pdoc,cm);
    }
    ws.events_processed++;
    if act == "switch_tab" { return switch_tab(ws, j_int(json::member(step, "index"), -1), doc, sheet, calc, deck, md, pdoc, cm); }
    if act == "close_tab" {
        if !multiple_files(ws) { return fail(ws,"last_tab_close_blocked"); }
        let discard, _ = json::as_bool(json::member(step,"confirmDiscard"));
        return close_tab(ws,j_int(json::member(step,"index"),-1),discard,doc,sheet,calc,deck,md,pdoc,cm);
    }
    if act == "toggle_theme" {
        ws.theme_mode = if ws.theme_mode == kgpui_theme::THEME_LIGHT { kgpui_theme::THEME_DARK } else { kgpui_theme::THEME_LIGHT };
        return true;
    }
    if act == "set_locale" {
        let loc, ok = json::as_string(json::member(step, "locale"));
        if !ok { return false; }
        ws.locale = i18n::resolve_locale(loc);
        return true;
    }
    if !policy::tab_index_valid(ws.active_tab, ws.tabs.len) { return false; }
    if ws.tabs[ws.active_tab].cell_input.active && (act == "type_text" || act == "ime_commit" || act == "set_cell" ||
        act == "select_cell" || act == "select_range" || act == "switch_sheet" || act == "fill_range" ||
        act == "paste_range" || act == "recover_copy") && !finish_cell(ws,doc,sheet,calc,deck,md,pdoc) { return false; }
    var t = ws.tabs[ws.active_tab];
    ws.session.next_id.clear();
    let op, specified = json::as_string(json::member(step,"operationId"));
    if specified { ws.session.next_id.append(op); }
    if act == "sync" || act == "restore_version" {
        let rev = if act == "sync" { 0 } else { j_int(json::member(step,"version"),-1) };
        if rev < 0 { return fail(ws,"missing_version"); }
        return exchange_edits(ws,doc,sheet,calc,deck,md,pdoc,Edit { kind: if act == "sync" { room::SYNC } else { room::RESTORE }, row: rev, .. },"");
    }
    if t.surface == kgpui_theme::SURFACE_MARKDOWN && (act == "select_markdown" || act == "markdown_command") {
        if t.ime_composing || t.overlay.active_dialog != ui_dialogs::DIALOG_NONE { return false; }
        if act == "select_markdown" {
            let start = j_int(json::member(step,"start"),-1);
            return md_select(ws,start,j_int(json::member(step,"end"),start));
        }
        let name, ok = json::as_string(json::member(step,"command"));
        let arg, _ = json::as_string(json::member(step,"argument"));
        let label, _ = json::as_string(json::member(step,"label"));
        return ok && md_format(ws,doc,sheet,calc,deck,md,pdoc,name,arg,label);
    }
    if act == "select_text" && t.surface == kgpui_theme::SURFACE_DOCUMENT {
        let para = j_int(json::member(step,"paragraph"),0);
        let start = j_int(json::member(step,"start"),-1);
        let end = j_int(json::member(step,"end"),start);
        if !select_text(t,doc,para,start,end) { return fail(ws,"invalid_selection"); }
        ws.tabs[ws.active_tab] = t;
        return true;
    }
    if act == "set_proofing_language" {
        let language,_ = json::as_string(json::member(step,"language"));
        return set_proofing_language(ws,doc,sheet,calc,deck,md,pdoc,language);
    }
    if act == "set_heading" {
        return set_heading(ws,doc,sheet,calc,deck,md,pdoc,cm,j_int(json::member(step,"level"),-1));
    }
    if act == "format_text" && t.surface == kgpui_theme::SURFACE_DOCUMENT {
        let name, ok = json::as_string(json::member(step,"style"));
        let enabled, given = json::as_bool(json::member(step,"enabled"));
        if !ok || (!given && json::member(step,"enabled") != null) { return fail(ws,"invalid_format"); }
        let style = if name == "bold" { 1 } else if name == "italic" { 2 } else if name == "underline" { 3 }
            else if name == "strike" { 4 } else { 0 };
        return format_selection(ws,doc,sheet,calc,deck,md,pdoc,style,!given,enabled);
    }
    if act == "replace_all" && t.surface == kgpui_theme::SURFACE_DOCUMENT {
        let search, a = json::as_string(json::member(step,"find"));
        let replacement, b = json::as_string(json::member(step,"replace"));
        return a && b && replace_all(ws,doc,sheet,calc,deck,md,pdoc,search,replacement);
    }
    if act == "add_comment" || act == "reply_comment" || act == "resolve_comment" {
        if t.surface != kgpui_theme::SURFACE_DOCUMENT { return fail(ws,"review_requires_docx"); }
        let name, has_name = json::as_string(json::member(step,"author"));
        let who = if ws.session.port > 0 { ws.session.account[..] } else if has_name { name } else { "KOffice" };
        if !room::valid_string(who,1,64) { return fail(ws,"invalid_author"); }
        let body, _ = json::as_string(json::member(step,"text"));
        let done, has_done = json::as_bool(json::member(step,"resolved"));
        let kind = if act == "add_comment" { EDIT_COMMENT } else if act == "reply_comment" { EDIT_REPLY } else { EDIT_RESOLVE };
        let anchor = if kind == EDIT_COMMENT { j_int(json::member(step,"paragraph"),1) } else { j_int(json::member(step,"id"),-1) };
        if anchor < 0 { return fail(ws,"invalid_anchor"); }
        var review = Edit { kind: kind, row: anchor, delta: if has_done && !done { 0 } else { 1 }, .. };
        review.author.append(who);
        return commit_edit(ws,doc,sheet,calc,deck,md,pdoc,review,body);
    }
    if act == "ime_start" || act == "ime_update" { return set_composition(ws, true); }
    if act == "ime_cancel" { return set_composition(ws, false); }
    if act == "ime_commit" || act == "type_text" {
        let text, ok = json::as_string(json::member(step, "text"));
        return ok && commit_text(ws, doc, sheet, calc, deck, md, pdoc, text);
    }
    if act == "shortcut" {
        let key, ok = json::as_string(json::member(step, "key"));
        let mods = j_int(json::member(step,"mods"),ui_shortcuts::MOD_CMD);
        if key == "Tab" && (mods == ui_shortcuts::MOD_CMD || mods == (ui_shortcuts::MOD_CMD | ui_shortcuts::MOD_SHIFT)) {
            if !can_navigate_files(ws,t) { return false; }
            let index = adjacent_file(ws,if mods == ui_shortcuts::MOD_CMD { 1 } else { -1 });
            return switch_tab(ws,index,doc,sheet,calc,deck,md,pdoc,cm);
        }
        return ok && shortcut(ws, doc, sheet, calc, deck, md, pdoc, cm, key, mods);
    }
    if act == "recover_copy" {
        let dest, ok = json::as_string(json::member(step,"path"));
        if ws.session.port != 0 { return fail(ws,"protected_room_source"); }
        if !ok || dest.len == 0 || contains(dest,0) || text_files::kind(dest) != t.text_format ||
           (t.text_format == 0 && detect_surface_from_path(dest) != t.surface) {
            return fail(ws,"recovery_destination_invalid");
        }
        let source = tab_path(ws,t);
        let file = save_recovery::location(source);
        if stat_kind(source,false) != 1 || !save_recovery::digest_matches(file[..],t.disk_path[..]) {
            return fail(ws,"file_changed_on_disk");
        }
        let reason = save_recovery::recover(file[..],t.disk_revision[..],dest);
        if reason.len != 0 { return fail(ws,reason); }
        ws.last_error.clear();
        return true;
    }
    if act == "save" { return command(ws, doc, sheet, calc, deck, md, pdoc, cm, ui_shortcuts::CMD_SAVE); }
    if act == "dismiss_escape" { return command(ws, doc, sheet, calc, deck, md, pdoc, cm, ui_shortcuts::CMD_ESCAPE); }
    if (act == "set_cell" || act == "select_cell" || act == "switch_sheet" ||
        act == "select_range" || act == "fill_range" || act == "paste_range") && t.surface == kgpui_theme::SURFACE_SPREADSHEET {
        let target = requested_sheet(step, calc, act == "switch_sheet", t.active_sheet);
        if !switch_sheet(ws, sheet, target) { return false; }
        if act == "switch_sheet" { return true; }
        t = ws.tabs[ws.active_tab];
        let row = j_int(json::member(step, "row"), t.active_row);
        let col = j_int(json::member(step, "col"), t.active_col);
        if act == "select_range" || act == "fill_range" || act == "paste_range" {
            let value, has_value = json::as_string(json::member(step,"text"));
            if act != "select_range" && !has_value { return fail(ws,"missing_range_value"); }
            if act == "paste_range" {
                let rows,cols = xlsx_range::dimensions(value);
                return write_range(ws,doc,sheet,calc,deck,md,pdoc,room::PASTE,row,col,rows,cols,value);
            }
            return write_range(ws,doc,sheet,calc,deck,md,pdoc,if act == "select_range" { 0 } else { room::FILL },
                row,col,j_int(json::member(step,"rows"),0),j_int(json::member(step,"cols"),0),value);
        }
        if !select_cell(ws, sheet, row, col) { return false; }
        if act == "select_cell" { return true; }
        let expr, has_formula = json::as_string(json::member(step, "formula"));
        let txt, has_text = json::as_string(json::member(step, "text"));
        let num, has_number = json::as_string(json::member(step, "number"));
        if has_formula { return commit_edit(ws, doc, sheet, calc, deck, md, pdoc, Edit { kind: EDIT_FORMULA, row: row, col: col, .. }, expr); }
        if has_number { return commit_edit(ws, doc, sheet, calc, deck, md, pdoc, Edit { kind: EDIT_NUMBER, row: row, col: col, .. }, num); }
        return has_text && commit_edit(ws, doc, sheet, calc, deck, md, pdoc, Edit { row: row, col: col, .. }, txt);
    }
    if act == "set_slide_view" && t.surface == kgpui_theme::SURFACE_PRESENTATION {
        if t.ime_composing || cm.open || t.overlay.active_dialog != ui_dialogs::DIALOG_NONE {
            return fail(ws,"slide_view_unavailable");
        }
        let mode,_ = json::as_string(json::member(step,"mode"));
        show_slide_view(ws.tabs[ws.active_tab],deck,ws.width,height,
            if mode == "sorter" { pptx::VIEW_SORTER } else { pptx::VIEW_NORMAL });
        return true;
    }
    if (act == "set_notes" || act == "select_slide") && t.surface == kgpui_theme::SURFACE_PRESENTATION {
        let idx = j_int(json::member(step,"index"),deck.active_slide);
        if idx < 0 || idx >= deck.slides.len { return fail(ws,"invalid_slide"); }
        if act == "select_slide" {
            select_slide(ws.tabs[ws.active_tab],deck,idx,ws.width,height);
            return true;
        }
        let note, ok = json::as_string(json::member(step,"text"));
        return ok && commit_edit(ws,doc,sheet,calc,deck,md,pdoc,Edit { kind: room::NOTES, row: idx, .. },note);
    }
    if act == "copy_slide" || act == "cut_slide" || act == "paste_slide" {
        return slide_clipboard(ws,doc,sheet,calc,deck,md,pdoc,act,true);
    }
    if (act == "duplicate_slide" || act == "delete_slide" || act == "move_slide") &&
       t.surface == kgpui_theme::SURFACE_PRESENTATION {
        let kind = if act == "duplicate_slide" { EDIT_DUPLICATE_SLIDE } else if act == "delete_slide" { EDIT_DELETE_SLIDE }
                   else { EDIT_MOVE_SLIDE };
        let target = j_int(json::member(step,"index"),-1);
        return commit_local(ws,doc,sheet,calc,deck,md,pdoc,Edit { kind: kind, col: target, .. },"");
    }
    if act == "add_slide" && t.surface == kgpui_theme::SURFACE_PRESENTATION {
        let title, _ = json::as_string(json::member(step, "text"));
        return commit_edit(ws, doc, sheet, calc, deck, md, pdoc, Edit { kind: EDIT_SLIDE, .. }, title);
    }
    if act == "merge_pdf" {
        let file,_ = json::as_string(json::member(step,"path"));
        return commit_pdf_merge(ws,pdoc,file);
    }
    if act == "select_pdf_page" || act == "extract_pdf_page" || act == "split_pdf_after_page" ||
       act == "reorder_pdf_pages" || act == "delete_pdf_pages" || act == "rotate_pdf_pages" || act == "extract_pdf_pages" {
        return script_pdf_pages(ws,pdoc,act,step,reserved,explicit_files);
    }
    if act == "insert_blank_page" && t.surface == kgpui_theme::SURFACE_PDF {
        return insert_pdf_blank(ws,doc,sheet,calc,deck,md,pdoc);
    }
    if act == "rotate_pdf" && t.surface == kgpui_theme::SURFACE_PDF {
        let delta = j_int(json::member(step, "delta"), 90);
        return commit_edit(ws, doc, sheet, calc, deck, md, pdoc, Edit { kind: EDIT_ROTATE, row: pdoc.active_page, delta: delta, .. }, "");
    }
    if act == "open_dialog" {
        let kind = j_int(json::member(step, "kind"), ui_dialogs::DIALOG_FIND_REPLACE);
        if kind == ui_dialogs::DIALOG_FORMAT_CELLS && t.surface == kgpui_theme::SURFACE_SPREADSHEET {
            return open_sheet_format(ws,false);
        }
        if !ui_dialogs::open_dialog(t.overlay,kind) { return fail(ws,"invalid_dialog"); }
        t.ribbon.dialog_open = true;
    } else if act == "open_pane" {
        let pane = j_int(json::member(step, "pane"), ui_dialogs::PANE_REVIEW_COMMENTS);
        if !ui_dialogs::open_pane(t.overlay,pane) { return fail(ws,"invalid_pane"); }
    } else if act == "open_context_menu" {
        let rx = j_int(json::member(step, "x"), 240);
        let ry = j_int(json::member(step, "y"), 220);
        ui_context::open_for_surface(cm, t.surface, rx, ry, ws.width, height);
        t.overlay.context_menu_open = true;
    } else if act == "export_pdf" {
        let path, ok = json::as_string(json::member(step, "output"));
        if !ok || path.len == 0 { return false; }
        if !room::may_export(ws.session,path) { return fail(ws,"protected_room_source"); }
        var data: u8[>..] = [];
        var exported = false;
        if t.surface == kgpui_theme::SURFACE_DOCUMENT {
            exported = writer::export_searchable_pdf(doc, data);
        } else if t.surface == kgpui_theme::SURFACE_PDF {
            exported = pdf::export_organized_pdf(pdoc, data);
        } else if t.surface == kgpui_theme::SURFACE_MARKDOWN {
            var tmp = writer::WriterDocument { .. };
            writer::doc_init(tmp, "KOffice Export", "KOffice");
            writer::add_paragraph(tmp, ws.md_source[..], 24);
            exported = writer::export_searchable_pdf(tmp, data);
        }
        if file_output::output_appeared(path,new_export) { return fail(ws,"conflicting_script_output"); }
        if !exported || !write_file_atomic(path, data[..]) { return fail(ws, "export_failed"); }
        ws.last_pdf_exports.clear();
        pdf_output::receipt(ws.last_pdf_exports,path,data[..]);
        ws.last_pdf_export_bytes = data.len;
        return true;
    } else {
        return fail(ws, "unknown_or_inapplicable_action");
    }
    ws.tabs[ws.active_tab] = t;
    return true;
}

fn exec_script_json(ws: DesktopWorkspace&, script_json: const u8[:],
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&, cm: ui_context::ContextMenu&,
    reserved: const u8[:][:] = NO_RESERVED_OUTPUTS[..]) -> bool {
    // Keep byte ranges only. A script can be much larger than one action.
    var starts: i64[>..] = [];
    var ends: i64[>..] = [];
    var files = dictionary<u8[32],bool> { .. };
    var first_exports = dictionary<u8[32],i64> { .. };
    var new_exports: bool[>..] = [];
    var choices: desktop_script::Step[>..] = [];
    desktop_script::describe(choices);
    var reader = json::reader(script_json);
    ws.script_step = -1;
    ws.script_validated = false;
    ws.last_error.clear();
    json::each_element(reader) {
        ws.script_step = starts.len;
        if starts.len >= desktop_script::MAX_STEPS { return fail(ws,"script_too_long"); }
        let start = reader.pos;
        json::skip(reader);
        var nodes: json::Node[>..] = [];
        var buf: u8[>..] = [];
        let step,err = json::parse(script_json[start..reader.pos],nodes,buf);
        if err.len > 0 { return fail(ws,"invalid_script"); }
        guard step else { return fail(ws,"invalid_script"); }
        if !desktop_script::valid(step,choices[..]) { return fail(ws,"invalid_script_action"); }
        let action,_ = json::as_string(json::member(step,"action"));
        // Check the area after field validation, before any step can save.
        if action == "select_range" || action == "fill_range" {
            let rows,_ = json::as_i64(json::member(step,"rows"));
            let cols,_ = json::as_i64(json::member(step,"cols"));
            if !desktop_script::range_area_ok(rows*cols) { return fail(ws,"invalid_range"); }
        }
        let merging = action == "merge_pdf";
        var new_export = false;
        if merging || action == "export_pdf" || action == "recover_copy" {
            let key = if action == "export_pdf" { "output" } else { "path" };
            let output,_ = json::as_string(json::member(step,key));
            if output.len == 0 || contains(output,0) { return fail(ws,"invalid_export_path"); }
            for path in reserved {
                if file_output::output_conflict(output,path) { return fail(ws,"conflicting_script_output"); }
            }
            let target = save_recovery::location(output);
            if merging && (target.len == 0 || ws.session.port != 0) { return fail(ws,"invalid_pdf_input"); }
            for tab in ws.tabs {
                if tab.open && (tab_path(ws,tab) == output ||
                   (target.len > 0 && save_recovery::digest_matches(target[..],tab.disk_path[..]))) {
                    return fail(ws,if merging { "merge_from_open_file" } else { "export_over_open_file" });
                }
            }
            let identity = if target.len > 0 { crypto::sha256(target[..]) }
                           else { crypto::sha256(file_output::resolved_output_path(output)[..]) };
            let missing_export = action == "export_pdf" && file_output::output_missing(output);
            let prior = get_or_insert(files,identity,merging);
            if prior != merging { return fail(ws,"conflicting_script_output"); }
            // An explicit export may overwrite its own earlier publication.
            // A recovered copy at the same destination is never such an export.
            if missing_export {
                new_export = get_or_insert(first_exports,identity,starts.len) == starts.len;
            }
        }
        new_exports.push(new_export);
        starts.push(start);
        ends.push(reader.pos);
    }
    if !json::finish(reader) {
        ws.script_step = -1;
        return fail(ws,"invalid_script");
    }
    ws.script_validated = true;
    for i in starts.len {
        ws.script_step = i;
        ws.last_error.clear();
        var nodes: json::Node[>..] = [];
        var buf: u8[>..] = [];
        let step, err = json::parse(script_json[starts[i]..ends[i]], nodes, buf);
        if err.len > 0 { return fail(ws, "invalid_script"); }
        guard step else { return fail(ws, "invalid_script"); }
        if !run_step(ws, step, doc, sheet, calc, deck, md, pdoc, cm, reserved, files, new_exports[i]) { return false; }
    }
    ws.script_step = -1;
    return true;
}

// Render the active workspace tab's real loaded surface + any open modal dialog / pane / context menu.
fn modal_id(ws: const DesktopWorkspace&) -> i64 {
    if !policy::tab_index_valid(ws.active_tab,ws.tabs.len) { return 0; }
    if ws.tabs[ws.active_tab].font_picker.open { return 101; }
    if ws.tabs[ws.active_tab].md_prompt.kind.len > 0 { return 100; }
    return ws.tabs[ws.active_tab].overlay.active_dialog;
}

fn render_active_frame(ws: const DesktopWorkspace&, frame: raster::Canvas&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&, cm: ui_context::ContextMenu&) -> bool {
    let height = editor_height(ws);
    if !policy::tab_index_valid(ws.active_tab, ws.tabs.len) { return false; }
    let t = ws.tabs[ws.active_tab];
    var ok = false;
    if t.surface == kgpui_theme::SURFACE_DOCUMENT {
        let spec = koffice_surface::DocumentSurfaceSpec {
            width: ws.width, height: height, theme_mode: ws.theme_mode,
            ribbon_collapsed: t.ribbon.collapsed, ribbon_scroll: t.ribbon.scroll_left, show_ruler: t.word_ruler,
            ribbon_tab: t.ribbon.active_tab, ribbon_first: t.word_first,
            zoom_pct: t.zoom_pct, scroll_y: t.scroll_y, dirty: t.dirty, english: ws.locale == i18n::LOCALE_EN_US,
            show_review_pane: t.overlay.active_pane == ui_dialogs::PANE_REVIEW_COMMENTS,
            proofing_enabled: ws.session.port == 0 && t.text_format == 0,
            proofing_focus: if t.overlay.active_dialog == ui_dialogs::DIALOG_NONE { t.proofing_owner } else { 0 },
            contextual_tab: 0, caret_paragraph: t.caret_paragraph, caret_byte: t.caret_byte, anchor_byte: t.anchor_byte,
        };
        ok = koffice_surface::render_document_surface(frame, spec, doc);
    } else if t.surface == kgpui_theme::SURFACE_SPREADSHEET {
        let spec = koffice_surface::SpreadsheetSurfaceSpec {
            width: ws.width, height: height, theme_mode: ws.theme_mode,
            format_focus: t.format_focus && t.overlay.active_dialog == ui_dialogs::DIALOG_NONE, input: t.cell_input, origin: t.sheet_origin, alignment_enabled: t.text_format == 0 && ws.session.port == 0,
            ribbon_collapsed: t.ribbon.collapsed, ribbon_scroll: t.ribbon.scroll_left, active_row: t.active_row, active_col: t.active_col,
            range_row: t.range_row, range_col: t.range_col, zoom_pct: t.zoom_pct,
            show_table_tab: false, english: ws.locale == i18n::LOCALE_EN_US,
        };
        ok = koffice_surface::render_spreadsheet_surface(frame, spec, sheet, calc);
    } else if t.surface == kgpui_theme::SURFACE_PRESENTATION {
        let spec = koffice_surface::PresentationSurfaceSpec {
            width: ws.width, height: height, theme_mode: ws.theme_mode,
            ribbon_collapsed: t.ribbon.collapsed, show_notes: true, notes_focused: t.notes_focused,
            first_slide: t.first_slide, drop_slot: t.slide_drop,
            can_undo: t.undo_depth > 0, can_redo: t.redo_depth > 0, local: ws.session.port == 0,
            has_copy: ws.slide_copy.end > ws.slide_copy.start,
            zoom_pct: t.zoom_pct, dirty: t.dirty, english: ws.locale == i18n::LOCALE_EN_US,
        };
        ok = koffice_surface::render_presentation_surface(frame, spec, deck);
    } else if t.surface == kgpui_theme::SURFACE_MARKDOWN {
        let spec = koffice_surface::MarkdownSurfaceSpec {
            width: ws.width, height: height, theme_mode: ws.theme_mode,
            edit_mode: t.md_mode, split_ratio_pct: t.md_split_pct,
            toolbar_focus: if t.md_prompt.kind.len == 0 { t.md_invoker } else { 0 },
            ribbon_collapsed: t.ribbon.collapsed, anchor: t.md_anchor, head: t.md_head,
        };
        ok = koffice_surface::render_markdown_source(frame, spec, md, ws.md_source[..], ws.locale == i18n::LOCALE_EN_US);
    } else {
        let spec = koffice_surface::PdfSurfaceSpec {
            width: ws.width, height: height, theme_mode: ws.theme_mode,
            ribbon_collapsed: t.ribbon.collapsed, show_thumbnails: true, english: ws.locale == i18n::LOCALE_EN_US,
            search: t.pdf_search, editing: t.pdf_id, anchor_byte: t.pdf_anchor, caret_byte: t.pdf_caret, organizer: t.pdf_organizer,
            confirm_delete: t.pdf_confirm, undo: t.undo_depth > 0, redo: t.redo_depth > 0,
            readonly: t.pdf_readonly, save_failed: t.pdf_save_failed, saved: !t.dirty && (t.pdf_host_saved || t.save_count > 0),
        };
        ok = koffice_surface::render_pdf_surface(frame, spec, pdoc);
    }
    if !ok { return false; }
    var overlay = t.overlay;
    if t.surface == kgpui_theme::SURFACE_DOCUMENT && overlay.active_pane == ui_dialogs::PANE_REVIEW_COMMENTS {
        koffice_surface::render_review_panel_input(frame,doc,ws.theme_mode,ws.locale == i18n::LOCALE_EN_US,t.ribbon.collapsed,ws.session.people[..],t.review);
        overlay.active_pane = ui_dialogs::PANE_NONE;
    }
    if ws.session.port > 0 {
        let pal = kgpui_theme::palette(ws.theme_mode,t.surface);
        let status = str(if ws.session.online { "" } else { "Offline  " },ws.session.account[..]," · ",room::role_name(ws.session.role),
            " · v",ws.session.revision,"  ",if ws.last_error.len > 0 { ws.last_error[..] } else { ws.session.people[..] });
        let x = max(0,ws.width / 2 - 158);
        let right = min(x+316,ws.width);
        raster::fill_rect(frame,x,height-21,right-x,21,pal.panel);
        raster::draw_text_clipped(frame,x+5,height-17,status[..],11,pal.body,x,height-21,right-60,height);
        let en = ws.locale == i18n::LOCALE_EN_US;
        raster::draw_text(frame,right-54,height-17,if en { "History" } else { "版本历史" },11,pal.accent);
        if ws.history.open { version_history::render(frame,ws.width,height,pal,en,ws.history,ws.session,ws.room_timeline[..]); }
    }
    let proofing = overlay.active_dialog == word_proofing::DIALOG;
    let formatting = t.surface == kgpui_theme::SURFACE_SPREADSHEET && overlay.active_dialog == ui_dialogs::DIALOG_FORMAT_CELLS;
    if proofing || formatting { overlay.active_dialog = ui_dialogs::DIALOG_NONE; }
    koffice_surface::render_overlays(frame, ws.theme_mode, t.surface, ws.locale, overlay, cm);
    if formatting {
        sheet_format::render(frame,ws.width,height,kgpui_theme::palette(ws.theme_mode,t.surface),
            ws.locale == i18n::LOCALE_EN_US,t.overlay.focus_index);
    }
    if proofing {
        word_proofing::render(frame,word_proofing::layout(ws.width,height),t.proofing,
            kgpui_theme::palette(ws.theme_mode,t.surface),ws.locale == i18n::LOCALE_EN_US);
    }
    if t.surface == kgpui_theme::SURFACE_DOCUMENT && !t.ribbon.collapsed &&
       t.ribbon.active_tab == koffice_surface::WORD_HOME && t.overlay.active_dialog == ui_dialogs::DIALOG_NONE && !cm.open {
        let x = koffice_surface::word_font_origin(ws.width)+koffice_surface::word_ribbon_shift(ws.width,t.ribbon.scroll_left);
        let pal = kgpui_theme::palette(ws.theme_mode,t.surface);
        let id = word_fonts::selected(doc.spans[..],t.caret_paragraph,t.anchor_byte,t.caret_byte);
        let margin = if koffice_surface::word_ribbon_limit(ws.width) > 0 { koffice_surface::RIBBON_GUTTER } else { 0 };
        if x >= margin && x+126 <= ws.width-margin {
            if id >= 0 {
                raster::fill_rect(frame,x+6,44,98,20,pal.panel_soft);
                raster::draw_text_clipped(frame,x+8,47,word_fonts::NAMES[id],10,pal.ink,x+6,44,x+106,64);
            }
            if t.font_picker.open || t.font_picker.focus { raster::stroke_rect(frame,x,42,126,24,1,pal.blue); }
        }
        if t.font_picker.open {
            word_fonts::render(frame,word_fonts::popup_left(ws.width,x),t.font_picker,pal,ws.locale == i18n::LOCALE_EN_US);
        }
    }
    if t.md_styles {
        let pal = kgpui_theme::palette(ws.theme_mode,t.surface);
        let en = ws.locale == i18n::LOCALE_EN_US;
        raster::fill_rect(frame,83,37,134,198,pal.panel);
        raster::stroke_rect(frame,83,37,134,198,1,pal.line_strong);
        raster::draw_text(frame,95,44,if en { "Paragraph" } else { "正文" },14,pal.ink);
        for i in 6 {
            let name = str(if en { "Heading " } else { "标题 " },i+1);
            raster::draw_text(frame,95,72+28*i,name[..],14,pal.ink);
        }
    }
    if t.md_prompt.kind.len > 0 {
        koffice_surface::md_prompt_render(frame,ws.width,height,t.md_prompt,
            kgpui_theme::palette(ws.theme_mode,t.surface),ws.locale == i18n::LOCALE_EN_US);
    }
    return render_file_bar(ws,frame,height);
}

fn surface_name(s: i64) -> const u8[:] {
    if s == kgpui_theme::SURFACE_DOCUMENT { return "document"; }
    if s == kgpui_theme::SURFACE_SPREADSHEET { return "spreadsheet"; }
    if s == kgpui_theme::SURFACE_PRESENTATION { return "presentation"; }
    if s == kgpui_theme::SURFACE_MARKDOWN { return "markdown"; }
    return "pdf";
}

fn workspace_state_json(
    ws: const DesktopWorkspace&,
    doc: const writer::WriterDocument&,
    sheet: const xlsx::SpreadsheetModel&,
    deck: const pptx::PresentationDeck&,
    md: const markdown::MdDocument&,
    pdoc: const pdf::PdfDocument&,
    out: u8[>..]&) {
    out.clear();
    let has_tab = policy::tab_index_valid(ws.active_tab, ws.tabs.len);
    out.append("{\"ok\":true,\"activeTab\":"); format(out, ws.active_tab);
    write_file_tabs(ws,out);
    out.append(",\"eventsProcessed\":"); format(out, ws.events_processed);
    out.append(",\"theme\":\""); out.append(if ws.theme_mode == kgpui_theme::THEME_DARK { "dark" } else { "light" });
    out.append("\",\"locale\":\""); out.append(if ws.locale == i18n::LOCALE_EN_US { "en-US" } else { "zh-CN" });
    out.append("\",\"lastPdfExportBytes\":"); format(out, ws.last_pdf_export_bytes);
    out.append(",\"lastPdfExports\":["); out.append(ws.last_pdf_exports[..]); out.push(']');
    if has_tab {
        let t = ws.tabs[ws.active_tab];
        var pj: u8[>..] = []; json::format_string(pj, tab_path(ws, t));
        out.append(",\"surface\":\""); out.append(surface_name(t.surface));
        out.append("\",\"path\":"); out.append(pj[..]);
        out.append(",\"dirty\":"); out.append(if t.dirty { "true" } else { "false" });
        out.append(",\"contentGen\":"); format(out, t.content_gen);
        out.append(",\"savedGen\":"); format(out, t.saved_gen);
        out.append(",\"undoDepth\":"); format(out, t.undo_depth);
        out.append(",\"redoDepth\":"); format(out, t.redo_depth);
        out.append(",\"saveCount\":"); format(out, t.save_count);
        out.append(",\"zoomPct\":"); format(out, t.zoom_pct);
        out.append(",\"dialog\":"); format(out, t.overlay.active_dialog);
        out.append(",\"pane\":"); format(out, t.overlay.active_pane);
        if t.surface == kgpui_theme::SURFACE_SPREADSHEET {
            out.append(",\"sheetCount\":"); format(out, sheet.sheet_count);
            out.append(",\"activeSheet\":"); format(out, t.active_sheet);
            out.append(",\"activeRow\":"); format(out, t.active_row);
            format(out,",\"rangeRow\":",t.range_row,",\"rangeCol\":",t.range_col);
            out.append(",\"activeCol\":"); format(out, t.active_col);
        }
        if t.surface == kgpui_theme::SURFACE_PRESENTATION && deck.active_slide >= 0 && deck.active_slide < deck.slides.len {
            format(out,",\"activeSlide\":",deck.active_slide,",\"noteBytes\":",deck.slides[deck.active_slide].notes.len);
            format(out,",\"firstVisibleSlide\":",t.first_slide,",\"notesFocused\":",t.notes_focused);
            format(out,",\"slideView\":\"",if t.slide_view == pptx::VIEW_SORTER { "sorter" } else { "normal" },"\"");
            format(out,",\"slideClipboard\":",ws.slide_copy.end > ws.slide_copy.start);
        }
        if ws.session.port > 0 { write_session_state(ws, out); }
        if t.surface == kgpui_theme::SURFACE_DOCUMENT {
            format(out,",\"paragraph\":",t.caret_paragraph,",\"caretByte\":",t.caret_byte,",\"anchorByte\":",t.anchor_byte);
            if ws.session.port == 0 && t.text_format == 0 && t.caret_paragraph > 0 && t.caret_paragraph <= doc.blocks.len {
                let level = doc.blocks[t.caret_paragraph-1].heading_level;
                if level >= 0 && level <= 3 { format(out,",\"headingLevel\":",level); }
            }
        }
        format(out,",\"comments\":",doc.comments.len,",\"replies\":",doc.replies.len);
        var resolved = 0;
        for comment in doc.comments { if comment.resolved { resolved++; } }
        format(out,",\"resolvedComments\":",resolved);
        if t.surface == kgpui_theme::SURFACE_DOCUMENT {
            format(out,",\"formatSpans\":",doc.spans.len,",\"selectionFormats\":",selected_flags(t,doc));
        }
        out.append(",\"docBlocks\":"); format(out, doc.blocks.len);
        out.append(",\"deckSlides\":"); format(out, deck.slides.len);
        if t.surface == kgpui_theme::SURFACE_MARKDOWN {
            format(out,",\"mdMode\":",t.md_mode,",\"mdAnchor\":",t.md_anchor,",\"mdHead\":",t.md_head);
            format(out,",\"mdPromptOpen\":",t.md_prompt.kind.len > 0,",\"mdInvalid\":",t.md_prompt.invalid);
        }
        out.append(",\"mdBytes\":"); format(out, ws.md_source.len);
        if t.surface == kgpui_theme::SURFACE_PDF {
            let active = pdf::free_text_index(pdoc,pdoc.active_page,t.pdf_id);
            if active >= 0 {
                let a = pdoc.annotations[active];
                let text = if a.placeholder { "" } else { a.text[..] };
                let start,end,_,_ = pdf_positions(t,text);
                format(out,",\"pdfTextBytes\":",text.len,",\"pdfAnchorByte\":",start,",\"pdfCaretByte\":",end);
            }
            format(out,",\"pdfPage\":",pdoc.active_page+1,",\"pdfEditing\":",t.pdf_id,
                ",\"pdfSearchFocused\":",t.pdf_search.focused,",\"pdfResult\":",t.pdf_search.current,
                ",\"pdfMatches\":",t.pdf_search.count,",\"pdfQueryBytes\":",t.pdf_search.query.len);
            format(out,",\"pdfOrganizer\":",t.pdf_organizer,",\"pdfConfirmDelete\":",t.pdf_confirm);
        }
        out.append(",\"pdfPages\":"); format(out, pdoc.pages.len);
        out.append(",\"pdfAnnotations\":"); format(out, pdf::active_annotation_count(pdoc));
        out.append(",\"pdfRotation0\":"); format(out, if pdoc.pages.len > 0 { pdoc.pages[0].rotation_deg } else { 0 });
    }
    out.append("}");
}

// Dispatch a live native window UiEvent into DesktopWorkspace (returns true when a redraw is needed).
// Find in the visible paragraph projection. Wrap once and ignore matches
// that would split a grapheme cluster at either selection boundary.
fn find_next(t: TabEntry&, doc: const writer::WriterDocument&) -> bool {
    let needle = t.overlay.find_query[..];
    if doc.blocks.len == 0 || needle.len == 0 { return false; }
    let base = max(1,t.caret_paragraph);
    let resume = max(t.anchor_byte,t.caret_byte);
    for step in (doc.blocks.len + 1) {
        let para = (base - 1 + step) % doc.blocks.len + 1;
        let b = doc.blocks[para-1];
        let txt = doc.text_pool[b.text_off..b.text_off+b.text_len];
        var offset = if step == 0 { resume } else { 0 };
        while offset < txt.len {
            let hit = find(txt[offset..],needle);
            if hit < 0 { break; }
            offset += hit;
            if valid_selection(doc,para,offset,needle.len) {
                t.caret_paragraph = para;
                t.anchor_byte = offset;
                t.caret_byte = offset + needle.len;
                return true;
            }
            offset++;
        }
    }
    return false;
}

fn update_search_field(buf: u8[..128]&, insert: const u8[:], back: bool) {
    if back {
        var stops: i64[>..] = [];
        grapheme::offsets(buf[..],stops);
        if stops.len > 1 {
            while buf.len > stops[stops.len-2] { buf.pop(); }
        }
    } else if buf.len + insert.len <= 128 && unicode::valid_utf8(insert) { buf.append(insert); }
}

fn search_event(ws: DesktopWorkspace&, ev: const kgpui_input::UiEvent&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&) -> bool {
    var t = ws.tabs[ws.active_tab];
    let key = ev.kind == kgpui_input::EVT_KEY_DOWN;
    var cancel = key && ev.key[..] == "Escape";
    var search = false;
    var replace = false;
    if ev.kind == kgpui_input::EVT_MOUSE_DOWN {
        let w = min(420,max(260,ws.width - 64));
        let x = ev.x - (ws.width - w) / 2;
        let y = ev.y - max(48,(editor_height(ws) - 210) / 2);
        if x >= 18 && x < w - 18 {
            if y >= 58 && y < 88 { t.overlay.focus_index = 0; }
            if y >= 100 && y < 130 { t.overlay.focus_index = 1; }
        }
        if y >= 166 && y < 194 {
            search = x >= 16 && x < min(92,w-182);
            cancel = x >= w-178 && x < w-102;
            replace = x >= w-92 && x < w-16;
        }
    } else if key && ev.key[..] == "Tab" {
        t.overlay.focus_index = 1 - t.overlay.focus_index;
    } else if key && ev.key[..] == "Enter" {
        search = t.overlay.focus_index == 0;
        replace = !search;
    } else if (key && ev.key[..] == "Backspace") || ev.kind == kgpui_input::EVT_TEXT_INPUT || ev.kind == kgpui_input::EVT_IME_COMMIT {
        if t.overlay.focus_index == 0 { update_search_field(t.overlay.find_query,ev.text[..],key); }
        else { update_search_field(t.overlay.replace_text,ev.text[..],key); }
    } else if !cancel { return false; }
    if search && !find_next(t,doc) { return fail(ws,"no_match"); }
    if replace {
        if !replace_all(ws,doc,sheet,calc,deck,md,pdoc,t.overlay.find_query[..],t.overlay.replace_text[..]) { return false; }
        t = ws.tabs[ws.active_tab];
    }
    if search || cancel || replace {
        let _ = ui_dialogs::dismiss_top_layer(t.overlay,false);
        t.ribbon.dialog_open = false;
    }
    ws.tabs[ws.active_tab] = t;
    return true;
}

// A clipboard field must round-trip through the same TSV parser as a paste.
// Preserve literal text even if its contents look like a formula or number.
fn cell_sample(calc: const formula::Workbook&, sheet: i64, row: i64, col: i64, out: u8[>..]&) {
    out.clear();
    let idx = formula::find_cell(calc,sheet,row,col);
    if idx < 0 { return; }
    let c = calc.cells[idx];
    if c.has_formula {
        out.push('=');
        out.append(calc.formulas[c.formula_off..c.formula_off+c.formula_len]);
    } else {
        if c.cached.kind == formula::VAL_TEXT {
            let text = c.cached.text[..];
            let _,numeric = formula::parse_f64_strict(text);
            if text.len == 0 || text[0] == '=' || text[0] == '\'' || numeric { out.push('\''); }
        }
        formula::format_val(c.cached,out);
    }
}

fn copy_grid(calc: const formula::Workbook&, t: TabEntry, out: u8[>..]&) -> bool {
    let r = min(t.active_row,t.range_row);
    let c = min(t.active_col,t.range_col);
    var cell: u8[>..] = [];
    out.clear();
    for i in max(t.active_row,t.range_row)-r+1 {
        if i > 0 { out.push('\n'); }
        for j in max(t.active_col,t.range_col)-c+1 {
            if j > 0 { out.push('\t'); }
            cell_sample(calc,t.active_sheet,r+i,c+j,cell);
            let quote = contains(cell[..],'\t') || contains(cell[..],'\r') || contains(cell[..],'\n') || contains(cell[..],'"');
            if quote { out.push('"'); }
            for ch in cell {
                if ch == '"' { out.push(ch); }
                out.push(ch);
            }
            if quote { out.push('"'); }
            if out.len > xlsx_range::MAX_BYTES { return false; }
        }
    }
    return true;
}

// Only OS key events can access the system clipboard, never a replayed edit.
fn clipboard_key(ws: DesktopWorkspace&, key: const u8[:],
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&) -> bool {
    let t = ws.tabs[ws.active_tab];
    var value: u8[>..] = [];
    let paste = key == "v" || key == "V";
    let cut = key == "x" || key == "X";
    if paste && (!kgpui_native::read_host_clipboard(value) || value.len == 0 || value.len > 16384) {
        return fail(ws,"invalid_clipboard");
    }
    if t.surface == kgpui_theme::SURFACE_DOCUMENT {
        if paste { return commit_text(ws,doc,sheet,calc,deck,md,pdoc,value[..]); }
        let a = min(t.caret_byte,t.anchor_byte);
        let b = max(t.caret_byte,t.anchor_byte);
        if a == b || !valid_selection(doc,t.caret_paragraph,a,b-a) { return false; }
        let start = doc.blocks[t.caret_paragraph-1].text_off;
        if !kgpui_native::write_host_clipboard(doc.text_pool[start+a..start+b]) { return false; }
        return !cut || edit_selection(ws,doc,sheet,calc,deck,md,pdoc,"");
    }
    if t.cell_input.active {
        var ev = kgpui_input::UiEvent { kind:kgpui_input::EVT_TEXT_INPUT, .. };
        if paste {
            if value.len > 256 { return fail(ws,"cell_input_too_long"); }
            ev.text.append(value[..]);
        } else {
            let lo = min(t.cell_input.anchor,t.cell_input.caret);
            let hi = max(t.cell_input.anchor,t.cell_input.caret);
            if lo == hi { return true; }
            if !kgpui_native::write_host_clipboard(t.cell_input.text[lo..hi]) { return false; }
            if !cut { return true; }
            ev.kind = kgpui_input::EVT_KEY_DOWN;
            ev.key.append("Delete");
        }
        return type_cell(ws,sheet,calc,ev);
    }
    let r = min(t.active_row,t.range_row);
    let c = min(t.active_col,t.range_col);
    if paste {
        let rows,cols = xlsx_range::dimensions(value[..]);
        return write_range(ws,doc,sheet,calc,deck,md,pdoc,room::PASTE,r,c,rows,cols,value[..]);
    }
    if !copy_grid(calc,t,value) || !kgpui_native::write_host_clipboard(value[..]) { return false; }
    return !cut || write_range(ws,doc,sheet,calc,deck,md,pdoc,room::FILL,r,c,
        max(t.active_row,t.range_row)-r+1,max(t.active_col,t.range_col)-c+1,"");
}

fn grid_key(ws: DesktopWorkspace&, ev: const kgpui_input::UiEvent&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&) -> bool {
    let t = ws.tabs[ws.active_tab];
    let key = ev.key[..];
    let r = min(t.active_row,t.range_row);
    let c = min(t.active_col,t.range_col);
    let rows = max(t.active_row,t.range_row)-r+1;
    let cols = max(t.active_col,t.range_col)-c+1;
    if key == "Backspace" || key == "Delete" {
        return write_range(ws,doc,sheet,calc,deck,md,pdoc,room::FILL,r,c,rows,cols,"");
    }
    if (ev.mods & (kgpui_input::MOD_CMD | kgpui_input::MOD_CTRL)) != 0 {
        var sample: u8[>..] = [];
        cell_sample(calc,t.active_sheet,r,c,sample);
        if (cols == 1 && rows > 1 && (key == "d" || key == "D")) ||
            (rows == 1 && cols > 1 && (key == "r" || key == "R")) {
            return write_range(ws,doc,sheet,calc,deck,md,pdoc,room::FILL,r,c,rows,cols,sample[..]);
        }
        return false;
    }
    let extend = (ev.mods & kgpui_input::MOD_SHIFT) != 0;
    var row = if extend { t.range_row } else { t.active_row };
    var col = if extend { t.range_col } else { t.active_col };
    let vertical = key == "ArrowDown" || key == "ArrowUp";
    if !vertical && key != "ArrowLeft" && key != "ArrowRight" { return false; }
    let direction = if key == "ArrowUp" || key == "ArrowLeft" { -1 } else { 1 };
    let lo = koffice_surface::office_layout(ws.width,editor_height(ws),t.ribbon.collapsed,t.surface);
    let y,x = koffice_surface::sheet_axes(lo,sheet,t.zoom_pct,t.sheet_origin);
    row = koffice_surface::navigation_index(y,sheet.row_dimensions[..],row,if vertical { direction } else { 0 });
    col = koffice_surface::navigation_index(x,sheet.column_dimensions[..],col,if vertical { 0 } else { direction });
    if row < 0 || col < 0 { return fail(ws,"no_visible_cell"); }
    if extend { return extend_grid_selection(ws,sheet,row,col); }
    return select_cell(ws,sheet,row,col);
}

fn word_tool(ws: DesktopWorkspace&, action: i64, doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&,
    calc: formula::Workbook&, deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&,
    cm: ui_context::ContextMenu&, canvas: const raster::Canvas&) -> bool {
    let index = ws.active_tab;
    var t = ws.tabs[index];
    let spec = koffice_surface::DocumentSurfaceSpec {
        width: ws.width, height: editor_height(ws), ribbon_tab: t.ribbon.active_tab, zoom_pct: t.zoom_pct,
        show_ruler: t.word_ruler, show_review_pane: t.overlay.active_pane == ui_dialogs::PANE_REVIEW_COMMENTS,
        proofing_enabled: t.text_format == 0 && ws.session.port == 0,
        caret_paragraph: t.caret_paragraph, caret_byte: t.caret_byte, anchor_byte: t.anchor_byte, ..
    };
    let enabled = koffice_surface::word_tool_flags(spec,doc);
    if action <= 0 || action >= enabled.len || !enabled[action] { return true; }
    if action == koffice_surface::WORD_PARAGRAPH {
        var enter = kgpui_input::UiEvent { kind: kgpui_input::EVT_KEY_DOWN, .. };
        enter.key.append("Enter");
        return document_key(ws,enter,doc,sheet,calc,deck,md,pdoc);
    }
    if action == koffice_surface::WORD_LANGUAGE { return open_proofing(ws,word_proofing::REVIEW_BUTTON); }
    if action == koffice_surface::WORD_FIND { return command(ws,doc,sheet,calc,deck,md,pdoc,cm,ui_shortcuts::CMD_FIND); }
    if action == koffice_surface::WORD_COMMENT {
        t.overlay.active_pane = ui_dialogs::PANE_REVIEW_COMMENTS;
        t.review.focused = true;
        t.review.active_id = -1;
    } else if action == koffice_surface::WORD_COMMENTS {
        t.overlay.active_pane = if spec.show_review_pane { ui_dialogs::PANE_NONE } else { ui_dialogs::PANE_REVIEW_COMMENTS };
    } else if action == koffice_surface::WORD_FIT_WIDTH || action == koffice_surface::WORD_FIT_PAGE {
        t.zoom_pct = koffice_surface::word_fit_zoom(spec,doc,action == koffice_surface::WORD_FIT_PAGE);
        t.scroll_y = 0;
    } else if action == koffice_surface::WORD_RULER {
        t.word_ruler = !t.word_ruler;
    } else if action == koffice_surface::WORD_PREVIOUS || action == koffice_surface::WORD_NEXT {
        let row = koffice_surface::word_heading_target(doc,t.caret_paragraph,action == koffice_surface::WORD_NEXT);
        if row < 1 { return true; }
        let scroll = koffice_surface::word_heading_scroll(canvas,spec,doc,row);
        if scroll < 0 { return false; }
        t.caret_paragraph = row;
        t.caret_byte = 0;
        t.anchor_byte = 0;
        t.scroll_y = scroll;
    } else {
        let zoom = if action == koffice_surface::WORD_ZOOM_IN { ui_shortcuts::CMD_ZOOM_IN }
            else if action == koffice_surface::WORD_ZOOM_OUT { ui_shortcuts::CMD_ZOOM_OUT } else { ui_shortcuts::CMD_ZOOM_RESET };
        return command(ws,doc,sheet,calc,deck,md,pdoc,cm,zoom);
    }
    ws.tabs[index] = t;
    return true;
}

fn dispatch_ui_event(ws: DesktopWorkspace&, ev: const kgpui_input::UiEvent&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&, cm: ui_context::ContextMenu&) -> bool {
    let fallback = raster::Canvas { .. };
    return dispatch_canvas_event(ws,ev,doc,sheet,calc,deck,md,pdoc,cm,fallback);
}

fn align_cells(ws: DesktopWorkspace&, alignment: i64,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&) -> bool {
    let t = ws.tabs[ws.active_tab];
    if t.surface != kgpui_theme::SURFACE_SPREADSHEET || alignment < 1 || alignment > 6 { return false; }
    if t.text_format != 0 || ws.session.port != 0 { return false; }
    let top = min(t.active_row,t.range_row);
    let left = min(t.active_col,t.range_col);
    let bottom = max(t.active_row,t.range_row);
    let right = max(t.active_col,t.range_col);
    if (bottom-top+1)*(right-left+1) > xlsx_range::MAX_CELLS { return false; }
    if xlsx::selection_aligned(sheet,top,left,bottom,right,alignment) { return true; }
    let address = ooxml::rect_ref(ooxml::CellRect {
        top: top, left: left, bottom: bottom, right: right });
    return commit_local(ws,doc,sheet,calc,deck,md,pdoc,Edit {
        kind: EDIT_ALIGNMENT, row: top, col: left, delta: alignment, .. },address[..]);
}

fn open_sheet_format(ws: DesktopWorkspace&, from_button: bool) -> bool {
    var t = ws.tabs[ws.active_tab];
    if t.surface != kgpui_theme::SURFACE_SPREADSHEET || t.text_format != 0 || ws.session.port != 0 ||
       t.ime_composing || t.cell_input.active || t.overlay.active_dialog != ui_dialogs::DIALOG_NONE ||
       !ui_dialogs::open_dialog(t.overlay,ui_dialogs::DIALOG_FORMAT_CELLS) { return false; }
    t.overlay.focus_count = 7;
    t.ribbon.dialog_open = true;
    t.format_focus = from_button;
    ws.tabs[ws.active_tab] = t;
    return true;
}

fn dispatch_canvas_event(ws: DesktopWorkspace&, ev: const kgpui_input::UiEvent&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&, cm: ui_context::ContextMenu&, canvas: const raster::Canvas&,
    native_clipboard: bool = false) -> bool {
    ws.events_processed++;
    if ev.kind == kgpui_input::EVT_RESIZE {
        let nw = clamp(ev.x, 320, 4096);
        let nh = clamp(ev.y, 240, 4096);
        if nw == ws.width && nh == ws.height { return false; }
        ws.width = nw;
        ws.height = nh;
        for i in ws.tabs.len {
            ui_chrome::resize(ws.tabs[i].ribbon, nw);
            let owner = ws.tabs[i].md_invoker;
            if owner > 0 && koffice_surface::md_toolbar_left(owner)+30 > koffice_surface::md_mode_edge(nw,0,ws.locale == i18n::LOCALE_EN_US)-6 {
                ws.tabs[i].md_invoker = 0;
            }
            if ws.tabs[i].surface == kgpui_theme::SURFACE_DOCUMENT {
                let tabs = koffice_surface::word_tabs(nw,ws.locale == i18n::LOCALE_EN_US,ws.tabs[i].word_first);
                let active = ws.tabs[i].ribbon.active_tab;
                ws.tabs[i].word_first = if active >= 0 && active < 6 && tabs.left[active] < 0 {
                    min(active,tabs.limit)
                } else { tabs.first };
                ws.tabs[i].ribbon.scroll_left = clamp(ws.tabs[i].ribbon.scroll_left,0,koffice_surface::word_ribbon_limit(nw));
            }
        }
        if policy::tab_index_valid(ws.active_tab,ws.tabs.len) && ws.tabs[ws.active_tab].surface == kgpui_theme::SURFACE_PRESENTATION {
            let height = editor_height(ws);
            reveal_slide(ws.tabs[ws.active_tab],deck,nw,height);
        }
        if policy::tab_index_valid(ws.active_tab,ws.tabs.len) && ws.tabs[ws.active_tab].surface == kgpui_theme::SURFACE_SPREADSHEET {
            reveal_grid_selection(ws,sheet);
        }
        return true;
    }
    if !policy::tab_index_valid(ws.active_tab, ws.tabs.len) { return false; }
    let height = editor_height(ws);
    var rt = ws.tabs[ws.active_tab];
    if rt.font_picker.open {
        let x = koffice_surface::word_font_origin(ws.width)+koffice_surface::word_ribbon_shift(ws.width,rt.ribbon.scroll_left);
        let choice = word_fonts::event(ws.tabs[ws.active_tab].font_picker,word_fonts::popup_left(ws.width,x),ev);
        if choice == 0 { return true; }
        ws.tabs[ws.active_tab].font_picker = word_fonts::Picker { focus: ev.kind == kgpui_input::EVT_KEY_DOWN, .. };
        if choice == word_fonts::CANCEL { return true; }
        if choice < 1 || choice > word_fonts::NAMES.len || ws.session.port != 0 || rt.text_format != 0 ||
           rt.surface != kgpui_theme::SURFACE_DOCUMENT || !word_proofing::has_selection(rt.caret_paragraph,rt.caret_byte,rt.anchor_byte) {
            return fail(ws,"invalid_font_selection");
        }
        return commit_local(ws,doc,sheet,calc,deck,md,pdoc,Edit {
            kind: EDIT_FONT, row: rt.caret_paragraph, col: min(rt.anchor_byte,rt.caret_byte),
            delta: abs(rt.caret_byte-rt.anchor_byte), ..
        },word_fonts::NAMES[choice-1]);
    }
    if rt.font_picker.focus && (ev.kind == kgpui_input::EVT_KEY_DOWN || ev.kind == kgpui_input::EVT_MOUSE_DOWN ||
       ev.kind == kgpui_input::EVT_TEXT_INPUT || ev.kind == kgpui_input::EVT_IME_PREEDIT || ev.kind == kgpui_input::EVT_IME_COMMIT) {
        rt.font_picker.focus = false;
        ws.tabs[ws.active_tab].font_picker.focus = false;
        if ev.kind == kgpui_input::EVT_KEY_DOWN && ev.mods == 0 && !rt.ime_composing && !cm.open &&
           rt.overlay.active_dialog == ui_dialogs::DIALOG_NONE && !rt.ribbon.collapsed && rt.ribbon.active_tab == koffice_surface::WORD_HOME &&
           rt.text_format == 0 && ws.session.port == 0 && word_proofing::has_selection(rt.caret_paragraph,rt.caret_byte,rt.anchor_byte) {
            if ev.key[..] == "Enter" || ev.key[..] == "Space" || ev.key[..] == " " {
                ws.tabs[ws.active_tab].font_picker.open = true;
                return true;
            }
            if ev.key[..] == "Escape" { return true; }
        }
    }
    if rt.md_prompt.kind.len > 0 { return md_prompt_input(ws,ev,doc,sheet,calc,deck,md,pdoc,canvas,native_clipboard); }
    if rt.md_invoker != 0 && (ev.kind == kgpui_input::EVT_KEY_DOWN || ev.kind == kgpui_input::EVT_MOUSE_DOWN ||
       ev.kind == kgpui_input::EVT_TEXT_INPUT || ev.kind == kgpui_input::EVT_IME_PREEDIT || ev.kind == kgpui_input::EVT_IME_COMMIT) {
        if ev.kind == kgpui_input::EVT_KEY_DOWN && ev.mods == 0 && (ev.key[..] == "Enter" || ev.key[..] == "Space" || ev.key[..] == " ") {
            return md_open_prompt(ws,rt.md_invoker == 14,true);
        }
        rt.md_invoker = 0;
        ws.tabs[ws.active_tab].md_invoker = 0;
        if ev.kind == kgpui_input::EVT_KEY_DOWN && ev.key[..] == "Escape" { return true; }
    }
    if rt.overlay.active_dialog == word_proofing::DIALOG {
        return proofing_input(ws,ev,doc,sheet,calc,deck,md,pdoc);
    }
    if rt.surface == kgpui_theme::SURFACE_SPREADSHEET && rt.overlay.active_dialog == ui_dialogs::DIALOG_FORMAT_CELLS {
        let choice = sheet_format::input(ws.tabs[ws.active_tab].overlay,ev,ws.width,height);
        if choice == 0 { return true; }
        let _ = ui_dialogs::dismiss_top_layer(ws.tabs[ws.active_tab].overlay,false);
        ws.tabs[ws.active_tab].ribbon.dialog_open = false;
        if choice == sheet_format::DISMISS { return true; }
        return align_cells(ws,choice,doc,sheet,calc,deck,md,pdoc);
    }
    if rt.format_focus && (ev.kind == kgpui_input::EVT_KEY_DOWN || ev.kind == kgpui_input::EVT_MOUSE_DOWN ||
       ev.kind == kgpui_input::EVT_TEXT_INPUT || ev.kind == kgpui_input::EVT_IME_COMMIT) {
        if ev.kind == kgpui_input::EVT_KEY_DOWN && ev.mods == 0 && (ev.key[..] == "Enter" || ev.key[..] == "Space" || ev.key[..] == " ") {
            return open_sheet_format(ws,true);
        }
        rt.format_focus = false;
        ws.tabs[ws.active_tab].format_focus = false;
        if ev.kind == kgpui_input::EVT_KEY_DOWN && ev.key[..] == "Escape" { return true; }
    }
    if rt.proofing_owner != 0 && (ev.kind == kgpui_input::EVT_KEY_DOWN || ev.kind == kgpui_input::EVT_MOUSE_DOWN ||
       ev.kind == kgpui_input::EVT_TEXT_INPUT || ev.kind == kgpui_input::EVT_IME_PREEDIT || ev.kind == kgpui_input::EVT_IME_COMMIT) {
        let owner = rt.proofing_owner;
        rt.proofing_owner = 0;
        ws.tabs[ws.active_tab].proofing_owner = 0;
        if ev.kind == kgpui_input::EVT_KEY_DOWN && ev.mods == 0 && !rt.ime_composing && !cm.open &&
           rt.overlay.active_dialog == ui_dialogs::DIALOG_NONE && rt.text_format == 0 && ws.session.port == 0 &&
           word_proofing::has_selection(rt.caret_paragraph,rt.caret_byte,rt.anchor_byte) {
            if ev.key[..] == "Enter" || ev.key[..] == "Space" || ev.key[..] == " " { return open_proofing(ws,owner); }
            if ev.key[..] == "Escape" { return true; }
        }
    }
    let cycle = ev.kind == kgpui_input::EVT_KEY_DOWN && ev.key[..] == "Tab" &&
        (ev.mods == kgpui_input::MOD_CTRL || ev.mods == (kgpui_input::MOD_CTRL | kgpui_input::MOD_SHIFT));
    let in_bar = height < ws.height && ev.y >= height && ev.y < ws.height;
    if cycle || (in_bar && ev.kind == kgpui_input::EVT_MOUSE_DOWN) {
        if !can_navigate_files(ws,rt) { return false; }
        let index = if cycle { adjacent_file(ws,if ev.mods == kgpui_input::MOD_CTRL { 1 } else { -1 }) }
            else { file_tab_hit(ws,ev.x) };
        if index < 0 { return true; }
        return switch_tab(ws,index,doc,sheet,calc,deck,md,pdoc,cm);
    }
    if in_bar && ev.kind == kgpui_input::EVT_WHEEL { return true; }
    if rt.surface == kgpui_theme::SURFACE_DOCUMENT && rt.text_format == 0 && ws.session.port == 0 &&
       !rt.ime_composing && !rt.review.composing && !cm.open && rt.overlay.active_dialog == ui_dialogs::DIALOG_NONE &&
       word_proofing::trigger(ws.width,height,ev) { return open_proofing(ws); }
    if rt.surface == kgpui_theme::SURFACE_SPREADSHEET && rt.text_format == 0 && ws.session.port == 0 &&
       !cm.open && rt.overlay.active_dialog == ui_dialogs::DIALOG_NONE {
        if ev.kind == kgpui_input::EVT_TEXT_INPUT || ev.kind == kgpui_input::EVT_IME_COMMIT {
            if rt.ime_composing { set_composition(ws,false); }
            return type_cell(ws,sheet,calc,ev);
        }
        let key = ev.key[..];
        let down = ev.kind == kgpui_input::EVT_KEY_DOWN && !rt.ime_composing;
        if ev.kind == kgpui_input::EVT_MOUSE_DOWN && !rt.ime_composing {
            let lo = koffice_surface::office_layout(ws.width,height,rt.ribbon.collapsed,rt.surface);
            if ev.x >= kgpui_theme::NAME_BOX_WIDTH+39 && ev.x < ws.width &&
               ev.y >= lo.workspace.y && ev.y < lo.workspace.y+kgpui_theme::FORMULA_BAR_HEIGHT {
                let editing = rt.cell_input.active;
                if !editing {
                    if !begin_cell(ws,calc) { return false; }
                    rt = ws.tabs[ws.active_tab];
                }
                let draft = rt.cell_input.text[..];
                let origin = kgpui_theme::NAME_BOX_WIDTH+45;
                let before = raster::measure_canvas_text(canvas,draft[..rt.cell_input.caret],12);
                var x = if editing { min(origin,ws.width-6-before) } else { origin };
                var stops: i64[>..] = [];
                grapheme::offsets(draft,stops);
                var offset = 0;
                for stop in stops {
                    let advance = raster::measure_canvas_text(canvas,draft[offset..stop],12);
                    if ev.x < x+(advance+1)/2 { break; }
                    x += advance;
                    offset = stop;
                }
                rt.cell_input.caret = offset;
                if !editing || (ev.mods & kgpui_input::MOD_SHIFT) == 0 { rt.cell_input.anchor = offset; }
                ws.tabs[ws.active_tab] = rt;
                return true;
            }
        }
        if down && key == "1" && (ev.mods == kgpui_input::MOD_CMD || ev.mods == kgpui_input::MOD_CTRL) {
            return open_sheet_format(ws,false);
        }
        if down && rt.cell_input.active && (key == "a" || key == "A") &&
           (ev.mods == kgpui_input::MOD_CMD || ev.mods == kgpui_input::MOD_CTRL) {
            rt.cell_input.anchor = 0;
            rt.cell_input.caret = rt.cell_input.text.len;
            ws.tabs[ws.active_tab] = rt;
            return true;
        }
        if down && (ev.mods == 0 || ev.mods == kgpui_input::MOD_SHIFT) {
            if key == "Enter" && !rt.cell_input.active { return begin_cell(ws,calc); }
            if key == "Tab" || key == "Enter" {
                if !finish_cell(ws,doc,sheet,calc,deck,md,pdoc) { return false; }
                var move = kgpui_input::UiEvent { kind:kgpui_input::EVT_KEY_DOWN,.. };
                move.key.append(if key == "Enter" { "ArrowDown" }
                    else if ev.mods != 0 { "ArrowLeft" } else { "ArrowRight" });
                return grid_key(ws,move,doc,sheet,calc,deck,md,pdoc);
            }
            if rt.cell_input.active && (key == "Backspace" || key == "Delete" || key == "ArrowLeft" ||
                key == "ArrowRight" || key == "Home" || key == "End") { return type_cell(ws,sheet,calc,ev); }
        }
        if down && rt.cell_input.active && (ev.mods == kgpui_input::MOD_CMD || ev.mods == kgpui_input::MOD_CTRL) &&
           (key == "v" || key == "V" || key == "c" || key == "C" || key == "x" || key == "X") {
            if !native_clipboard { return fail(ws,"native_clipboard_required"); }
            return clipboard_key(ws,key,doc,sheet,calc,deck,md,pdoc);
        }
        let blur = ev.kind == kgpui_input::EVT_MOUSE_DOWN || (down && (key == "ArrowUp" || key == "ArrowDown" ||
            ((ev.mods == kgpui_input::MOD_CMD || ev.mods == kgpui_input::MOD_CTRL) &&
             (key == "d" || key == "D" || key == "r" || key == "R"))));
        if rt.cell_input.active && blur && !rt.ime_composing {
            if !finish_cell(ws,doc,sheet,calc,deck,md,pdoc) { return false; }
            rt = ws.tabs[ws.active_tab];
        }
    }
    if rt.surface == kgpui_theme::SURFACE_MARKDOWN && rt.md_preview_focused &&
       rt.overlay.active_dialog == ui_dialogs::DIALOG_NONE && !cm.open {
        if ev.kind == kgpui_input::EVT_KEY_DOWN || ev.kind == kgpui_input::EVT_TEXT_INPUT ||
           ev.kind == kgpui_input::EVT_IME_PREEDIT || ev.kind == kgpui_input::EVT_IME_COMMIT ||
           ev.kind == kgpui_input::EVT_IME_CANCEL { return true; }
    }
    if rt.md_styles {
        if ev.kind == kgpui_input::EVT_KEY_DOWN || ev.kind == kgpui_input::EVT_MOUSE_DOWN {
            ws.tabs[ws.active_tab].md_styles = false;
            if ev.kind == kgpui_input::EVT_MOUSE_DOWN && ev.x >= 83 && ev.x < 217 && ev.y >= 38 && ev.y < 234 {
                let names: const u8[:][7] = ["paragraph","h1","h2","h3","h4","h5","h6"];
                return md_format(ws,doc,sheet,calc,deck,md,pdoc,names[(ev.y-38)/28],"","");
            }
        }
        return true;
    }
    if ws.session.port > 0 && !rt.ime_composing && !rt.review.composing &&
        !cm.open && rt.overlay.active_dialog == ui_dialogs::DIALOG_NONE {
        let action = version_history::event(ws.history,ws.session,ws.width,height,ev);
        if action >= 0 {
            if exchange_edits(ws,doc,sheet,calc,deck,md,pdoc,Edit { kind: room::RESTORE, row: action, .. },"") {
                ws.history.open = false;
            }
            return true;
        }
        if action == version_history::HANDLED { return true; }
    }
    if rt.surface == kgpui_theme::SURFACE_PRESENTATION && !rt.ime_composing && !cm.open &&
        rt.overlay.active_dialog == ui_dialogs::DIALOG_NONE {
        let matched,handled = presentation_event(ws,ev,doc,sheet,calc,deck,md,pdoc);
        if matched { return handled; }
    }
    if rt.surface == kgpui_theme::SURFACE_DOCUMENT && rt.overlay.active_dialog == ui_dialogs::DIALOG_FIND_REPLACE {
        return search_event(ws,ev,doc,sheet,calc,deck,md,pdoc);
    }
    if rt.surface == kgpui_theme::SURFACE_DOCUMENT && rt.overlay.active_dialog == ui_dialogs::DIALOG_NONE && !cm.open {
        let key = ev.kind == kgpui_input::EVT_KEY_DOWN && (ev.key[..] == "m" || ev.key[..] == "M") &&
            (ev.mods & (kgpui_input::MOD_CMD | kgpui_input::MOD_CTRL)) != 0 && (ev.mods & kgpui_input::MOD_ALT) != 0;
        if ev.kind == kgpui_input::EVT_MOUSE_DOWN && ev.y >= 0 && ev.y < 36 && ev.x >= 64 && ev.x < ws.width-31 {
            if rt.ime_composing || rt.review.composing { return true; }
            let tabs = koffice_surface::word_tabs(ws.width,ws.locale == i18n::LOCALE_EN_US,rt.word_first);
            let hit = koffice_surface::word_tab_hit(tabs,ev.x,ev.y);
            if hit == koffice_surface::WORD_PREV_TAB || hit == koffice_surface::WORD_NEXT_TAB {
                ws.tabs[ws.active_tab].word_first = koffice_surface::word_tab_step(tabs.first,tabs.limit,hit == koffice_surface::WORD_NEXT_TAB);
                return true;
            }
            if hit >= 0 && ui_chrome::select_tab(rt.ribbon,hit) {
                rt.ribbon.collapsed = false;
                rt.ribbon.temp_expanded = false;
                rt.review.focused = false;
                if hit == koffice_surface::WORD_REVIEW {
                    rt.overlay.active_pane = if rt.overlay.active_pane == ui_dialogs::PANE_REVIEW_COMMENTS {
                        ui_dialogs::PANE_NONE
                    } else { ui_dialogs::PANE_REVIEW_COMMENTS };
                } else if ws.width < 960 && rt.overlay.active_pane == ui_dialogs::PANE_REVIEW_COMMENTS {
                    rt.overlay.active_pane = ui_dialogs::PANE_NONE;
                }
                ws.tabs[ws.active_tab] = rt;
            }
            return true;
        }
        if key && !rt.ime_composing && !rt.review.composing {
            rt.overlay.active_pane = ui_dialogs::PANE_REVIEW_COMMENTS;
            rt.review.focused = true;
            rt.review.active_id = -1;
            ws.tabs[ws.active_tab] = rt;
            return true;
        }
        if rt.overlay.active_pane == ui_dialogs::PANE_REVIEW_COMMENTS {
            let intent = koffice_surface::review_panel_event(rt.review,doc,ev,ws.width,height,rt.ribbon.collapsed,ws.session.people[..]);
            ws.tabs[ws.active_tab] = rt;
            if intent == koffice_surface::REVIEW_CLOSE {
                ws.tabs[ws.active_tab].overlay.active_pane = ui_dialogs::PANE_NONE;
                return true;
            }
            if intent == koffice_surface::REVIEW_HANDLED { return true; }
            if intent != koffice_surface::REVIEW_PASS {
                let kind = if intent == koffice_surface::REVIEW_ADD { EDIT_COMMENT }
                    else if intent == koffice_surface::REVIEW_REPLY { EDIT_REPLY } else { EDIT_RESOLVE };
                var op = Edit { kind: kind, row: if kind == EDIT_COMMENT { max(1,rt.caret_paragraph) } else { rt.review.active_id },
                    delta: if intent == koffice_surface::REVIEW_REOPEN { 0 } else { 1 }, .. };
                op.author.append(if ws.session.port > 0 { ws.session.account[..] } else { "KOffice" });
                if commit_edit(ws,doc,sheet,calc,deck,md,pdoc,op,if kind == EDIT_RESOLVE { "" } else { rt.review.draft[..] }) &&
                    kind != EDIT_RESOLVE { koffice_surface::review_submitted(ws.tabs[ws.active_tab].review); }
                return true;
            }
        }
    }
    var word_find = false;
    if rt.surface == kgpui_theme::SURFACE_DOCUMENT && !rt.ime_composing && !cm.open && rt.overlay.active_dialog == ui_dialogs::DIALOG_NONE {
        var tool = ev;
        if ev.kind == kgpui_input::EVT_MOUSE_DOWN && !rt.ribbon.collapsed && ev.y >= 36 && ev.y < 110 {
            if ev.x < 0 || ev.x >= ws.width { return false; }
            if rt.ribbon.active_tab != koffice_surface::WORD_HOME {
                let action = koffice_surface::word_tool_hit(rt.ribbon.active_tab,ws.width,ev.x,ev.y);
                return word_tool(ws,action,doc,sheet,calc,deck,md,pdoc,cm,canvas);
            }
            let gutter = koffice_surface::RIBBON_GUTTER;
            let limit = koffice_surface::word_ribbon_limit(ws.width);
            if limit > 0 && (ev.x < gutter || ev.x >= ws.width-gutter) {
                let margin = koffice_surface::RIBBON_MARGIN;
                let top = koffice_surface::RIBBON_TOP;
                if ev.x >= margin && ev.x < ws.width-margin && ev.y >= top && ev.y < top+koffice_surface::RIBBON_HEIGHT {
                    ws.tabs[ws.active_tab].ribbon.scroll_left = koffice_surface::word_ribbon_page(
                        ws.width,clamp(rt.ribbon.scroll_left,0,limit),ev.x >= gutter);
                }
                return true;
            }
            tool.x -= koffice_surface::word_ribbon_shift(ws.width,rt.ribbon.scroll_left);
            word_find = ev.y >= 41 && ev.y < 95 && tool.x >= 1131 && tool.x < 1163;
        }
        if ev.kind == kgpui_input::EVT_KEY_DOWN && (ev.key[..] == "f" || ev.key[..] == "F") &&
           (ev.mods == (kgpui_input::MOD_CTRL | kgpui_input::MOD_SHIFT) || ev.mods == (kgpui_input::MOD_CMD | kgpui_input::MOD_SHIFT)) &&
           ws.session.port == 0 && rt.text_format == 0 && !rt.review.composing &&
           word_proofing::has_selection(rt.caret_paragraph,rt.caret_byte,rt.anchor_byte) {
            ws.tabs[ws.active_tab].ribbon.active_tab = koffice_surface::WORD_HOME;
            ws.tabs[ws.active_tab].ribbon.collapsed = false;
            ws.tabs[ws.active_tab].ribbon.scroll_left = 0;
            ws.tabs[ws.active_tab].word_first = 0;
            ws.tabs[ws.active_tab].font_picker = word_fonts::Picker { open:true, .. };
            return true;
        }
        let level = koffice_surface::heading_event(tool,rt.ribbon.collapsed);
        if level >= 0 { return set_heading(ws,doc,sheet,calc,deck,md,pdoc,cm,level); }
        if ev.kind == kgpui_input::EVT_MOUSE_DOWN {
            let style_x = koffice_surface::word_font_origin(ws.width)-1;
            if !rt.ribbon.collapsed && ev.y >= 42 && ev.y < 66 && tool.x > style_x && tool.x <= style_x+126 {
                if ws.session.port == 0 && rt.text_format == 0 && !rt.review.composing &&
                   word_proofing::has_selection(rt.caret_paragraph,rt.caret_byte,rt.anchor_byte) {
                    ws.tabs[ws.active_tab].font_picker = word_fonts::Picker { open:true, .. };
                }
                return true;
            }
            if !rt.ribbon.collapsed && ev.y >= 68 && ev.y < 93 && tool.x >= style_x && tool.x < style_x+118 {
                let style = min(4,(tool.x-style_x)/28+1);
                return format_selection(ws,doc,sheet,calc,deck,md,pdoc,style,true,false);
            }
            let spec = koffice_surface::DocumentSurfaceSpec { width: ws.width, height: height,
                ribbon_collapsed: rt.ribbon.collapsed, zoom_pct: rt.zoom_pct, scroll_y: rt.scroll_y, show_ruler: rt.word_ruler,
                show_review_pane: rt.overlay.active_pane == ui_dialogs::PANE_REVIEW_COMMENTS, .. };
            let paragraph, pos = koffice_surface::document_hit_canvas(canvas,spec,doc,ev.x,ev.y);
            if paragraph > 0 {
                if rt.caret_paragraph != paragraph || (ev.mods & kgpui_input::MOD_SHIFT) == 0 { rt.anchor_byte = pos; }
                rt.caret_paragraph = paragraph;
                rt.caret_byte = pos;
                ws.tabs[ws.active_tab] = rt;
                return true;
            }
        }
        if ev.kind == kgpui_input::EVT_KEY_DOWN && rt.caret_paragraph > 0 &&
            (ev.mods & (kgpui_input::MOD_CMD | kgpui_input::MOD_CTRL | kgpui_input::MOD_ALT)) == 0 &&
            document_key(ws,ev,doc,sheet,calc,deck,md,pdoc) { return true; }
    }
    if ev.kind == kgpui_input::EVT_KEY_DOWN && !rt.ime_composing && !cm.open &&
        rt.overlay.active_dialog == ui_dialogs::DIALOG_NONE &&
        (rt.surface == kgpui_theme::SURFACE_DOCUMENT || rt.surface == kgpui_theme::SURFACE_SPREADSHEET) {
        let k = ev.key[..];
        if (ev.mods == kgpui_input::MOD_CMD || ev.mods == kgpui_input::MOD_CTRL) &&
           (k == "v" || k == "V" || k == "c" || k == "C" || k == "x" || k == "X") {
            if !native_clipboard { return fail(ws,"native_clipboard_required"); }
            return clipboard_key(ws,k,doc,sheet,calc,deck,md,pdoc);
        }
        if rt.surface == kgpui_theme::SURFACE_SPREADSHEET && (ev.mods & kgpui_input::MOD_ALT) == 0 &&
            grid_key(ws,ev,doc,sheet,calc,deck,md,pdoc) { return true; }
    }
    if ev.kind == kgpui_input::EVT_IME_PREEDIT { return set_composition(ws, true); }
    if ev.kind == kgpui_input::EVT_IME_CANCEL { return set_composition(ws, false); }
    if ev.kind == kgpui_input::EVT_IME_COMMIT || ev.kind == kgpui_input::EVT_TEXT_INPUT {
        return commit_text(ws, doc, sheet, calc, deck, md, pdoc, ev.text[..]);
    }
    if ev.kind == kgpui_input::EVT_KEY_DOWN {
        // Native Ctrl/Shift/Alt have different bit positions from Office shortcuts.
        var mods: i64 = 0;
        if (ev.mods & (kgpui_input::MOD_CMD | kgpui_input::MOD_CTRL)) != 0 { mods |= ui_shortcuts::MOD_CMD; }
        if (ev.mods & kgpui_input::MOD_SHIFT) != 0 { mods |= ui_shortcuts::MOD_SHIFT; }
        if (ev.mods & kgpui_input::MOD_ALT) != 0 { mods |= ui_shortcuts::MOD_ALT; }
        return shortcut(ws, doc, sheet, calc, deck, md, pdoc, cm, ev.key[..], mods);
    }
    if ev.kind == kgpui_input::EVT_WHEEL && ev.delta_y != 0 && (ev.mods & (kgpui_input::MOD_CMD | kgpui_input::MOD_CTRL)) != 0 {
        return command(ws, doc, sheet, calc, deck, md, pdoc, cm, if ev.delta_y > 0 { ui_shortcuts::CMD_ZOOM_IN } else { ui_shortcuts::CMD_ZOOM_OUT });
    }
    if ev.kind == kgpui_input::EVT_WHEEL && ev.delta_y != 0 && rt.surface == kgpui_theme::SURFACE_SPREADSHEET &&
       !rt.ime_composing && !cm.open && rt.overlay.active_dialog == ui_dialogs::DIALOG_NONE {
        let lo = koffice_surface::office_layout(ws.width,height,rt.ribbon.collapsed,rt.surface);
        let y,x = koffice_surface::sheet_axes(lo,sheet,rt.zoom_pct,rt.sheet_origin);
        if (ev.mods & kgpui_input::MOD_SHIFT) != 0 {
            rt.sheet_origin.col = koffice_surface::scroll_bands(x,sheet.column_dimensions[..],ev.delta_y);
        } else {
            rt.sheet_origin.row = koffice_surface::scroll_bands(y,sheet.row_dimensions[..],ev.delta_y);
        }
        ws.tabs[ws.active_tab] = rt;
        return true;
    }
    if ev.kind == kgpui_input::EVT_WHEEL && ev.delta_y != 0 && ws.tabs[ws.active_tab].surface == kgpui_theme::SURFACE_DOCUMENT {
        let old = ws.tabs[ws.active_tab].scroll_y;
        ws.tabs[ws.active_tab].scroll_y = max(0, old - ev.delta_y);
        return true;
    }
    if ev.kind == kgpui_input::EVT_MOUSE_DOWN {
        if rt.pdf_organizer {
            let action = koffice_surface::pdf_organizer_hit(ws.width,ev.x,ev.y);
            return pdf_organizer_action(ws,action,doc,sheet,calc,deck,md,pdoc);
        }
        if cm.open {
            cm.open = false;
            ws.tabs[ws.active_tab].overlay.context_menu_open = false;
            return true;
        }
        let t = ws.tabs[ws.active_tab];
        if t.overlay.active_dialog != ui_dialogs::DIALOG_NONE || t.ime_composing { return false; }
        let lo = koffice_surface::office_layout(ws.width, height, t.ribbon.collapsed, t.surface);
        let x = ev.x;
        let y = ev.y;
        if t.surface == kgpui_theme::SURFACE_SPREADSHEET && !t.ribbon.collapsed && y >= lo.ribbon_panel.y && y < lo.workspace.y {
            let group = koffice_surface::sheet_ribbon_layout(canvas,ws.width,ws.locale == i18n::LOCALE_EN_US,t.ribbon.scroll_left);
            if koffice_surface::format_trigger(group,x,y) { return open_sheet_format(ws,true); }
            let alignment = koffice_surface::sheet_alignment_hit(group,x,y);
            if alignment != 0 {
                return align_cells(ws,alignment,doc,sheet,calc,deck,md,pdoc);
            }
            let next = koffice_surface::sheet_ribbon_click(group,x,y);
            if next == group.offset { return false; }
            ws.tabs[ws.active_tab].ribbon.scroll_left = next;
            return true;
        }
        if t.surface == kgpui_theme::SURFACE_SPREADSHEET && y >= lo.status_bar.y && y < height {
            let target = koffice_surface::sheet_tab_at(ws.width, x, sheet.active_sheet, sheet.sheet_count);
            if target >= 0 { return switch_sheet(ws, sheet, target); }
        }
        var action = -1;
        if t.surface == kgpui_theme::SURFACE_MARKDOWN {
            ws.tabs[ws.active_tab].md_preview_focused = false;
            let space = koffice_surface::md_mode_edge(ws.width,0,ws.locale == i18n::LOCALE_EN_US)-6;
            if x >= 83 && x < min(187,space) && space >= 130 && y >= 5 && y < 33 && ws.session.port == 0 {
                ws.tabs[ws.active_tab].md_styles = true;
                return true;
            }
            let op = koffice_surface::md_toolbar_command(x,y,ws.width,ws.locale == i18n::LOCALE_EN_US);
            if op == "link" || op == "image" { return md_open_prompt(ws,op == "image",true); }
            if op.len > 0 { return md_format(ws,doc,sheet,calc,deck,md,pdoc,op,"",""); }
            let at = koffice_surface::md_source_hit(ws.md_source[..],t.md_mode,t.md_split_pct,ws.width,height,x,y);
            if at >= 0 {
                let extend = (ev.mods & kgpui_input::MOD_SHIFT) != 0 && t.md_anchor >= 0;
                return md_select(ws,if extend { t.md_anchor } else { at },at);
            }
            if y >= 38 && y < height && ws.session.port == 0 {
                let point = koffice_surface::md_preview_hit(canvas,md,ws.md_source[..],t.md_mode,t.md_split_pct,ws.width,height,x,y);
                if point.task >= 0 {
                    let mark = point.task;
                    let changed = if ws.md_source[mark] == ' ' { "x" } else { " " };
                    let ed = Edit { before_anchor: t.md_anchor, before_head: t.md_head,
                        after_anchor: t.md_anchor, after_head: t.md_head,
                        kind: EDIT_MARKDOWN, row: mark, col: mark+1, .. };
                    return commit_local(ws,doc,sheet,calc,deck,md,pdoc,ed,changed);
                }
                if t.md_mode == markdown::MODE_VISUAL && point.cell >= 0 {
                    let to = grapheme::utf16_len(ws.md_source[..point.cell]);
                    return md_select(ws,to,to);
                }
                if t.md_mode == markdown::MODE_SPLIT {
                    let left,_,split = markdown::compute_split_panes(ws.width,t.md_split_pct);
                    if split && x >= left+markdown::SPLIT_SPLITTER_W && x < ws.width {
                        ws.tabs[ws.active_tab].md_preview_focused = true;
                        return true;
                    }
                }
            }
            let mode = koffice_surface::markdown_mode_at_locale(x, y, ws.width, ws.locale == i18n::LOCALE_EN_US);
            if mode >= 0 {
                action = if mode == markdown::MODE_VISUAL { ui_shortcuts::CMD_MD_VISUAL }
                    else if mode == markdown::MODE_SOURCE { ui_shortcuts::CMD_MD_SOURCE } else { ui_shortcuts::CMD_MD_SPLIT };
            } else if y >= 4 && y < 34 && x >= 8 && x < 72 {
                action = if x < 40 { ui_shortcuts::CMD_UNDO } else { ui_shortcuts::CMD_REDO };
            }
        } else if t.surface == kgpui_theme::SURFACE_PDF {
            let handled,place = pdf_click(ws.tabs[ws.active_tab],pdoc,ws.width,height,x,y,ws.session.port == 0);
            if place {
                let tab = ws.tabs[ws.active_tab];
                let ed = Edit { pdf_placeholder: true, pdf_x: tab.pdf_x, pdf_y: tab.pdf_y, row: pdoc.active_page, .. };
                return commit_local(ws,doc,sheet,calc,deck,md,pdoc,ed,"Insert text");
            }
            if handled { return true; }
            let sx = if ws.width > 960 || ws.width <= 480 { 67 } else { 8 };
            if y >= 5 && y < 35 {
                if x >= sx && x < sx + 67 { action = ui_shortcuts::CMD_SAVE; }
                else if ws.width > 480 && x >= sx + 82 && x < sx + 146 { action = if x < sx + 114 { ui_shortcuts::CMD_UNDO } else { ui_shortcuts::CMD_REDO }; }
                else if x >= sx + 154 && x < sx + 194 {
                    if ws.session.port > 0 { pdoc.nav_open = !pdoc.nav_open; }
                    else {
                        pdf_leave_text(ws.tabs[ws.active_tab]);
                        ws.tabs[ws.active_tab].pdf_search.focused = false;
                        ws.tabs[ws.active_tab].pdf_organizer = true;
                        pdoc.active_tool = pdf::TOOL_SELECT;
                    }
                    return true;
                }
                else if ws.width >= 640 {
                    let next = koffice_surface::pdf_page_button_hit(ws.width,x,y,pdoc.active_page,pdoc.pages.len);
                    if next >= 0 {
                        if next != pdoc.active_page { pdf_go_to(ws.tabs[ws.active_tab],pdoc,next); }
                        return true;
                    }
                    if ws.width < 900 { return false; }
                    let dx = x - (ws.width - 351);
                    if dx >= 144 && dx < 176 { action = ui_shortcuts::CMD_ZOOM_OUT; }
                    if dx >= 216 && dx < 248 { action = ui_shortcuts::CMD_ZOOM_IN; }
                    if dx >= 281 && dx < 351 {
                        pdoc.fit_mode = if dx < 316 { pdf::FIT_PAGE } else { pdf::FIT_WIDTH };
                        action = ui_shortcuts::CMD_ZOOM_RESET;
                    }
                }
            }
        } else {
            let slides = t.surface == kgpui_theme::SURFACE_PRESENTATION;
            if y >= 5 && y < 31 && x >= ws.width - 31 { action = ui_shortcuts::CMD_TOGGLE_RIBBON; }
            else if !slides && y >= 5 && y < 31 && x >= 5 && x < 58 { action = if x < 32 { ui_shortcuts::CMD_UNDO } else { ui_shortcuts::CMD_REDO }; }
            else if slides && y >= 41 && y < 95 && !t.ribbon.collapsed {
                if x >= 10 && x < 128 { action = if x < 69 { ui_shortcuts::CMD_UNDO } else { ui_shortcuts::CMD_REDO }; }
                if x >= 144 && x < 211 { return commit_edit(ws, doc, sheet, calc, deck, md, pdoc, Edit { kind: EDIT_SLIDE, .. }, ""); }
                if x >= 362 && x < 536 {
                    if ws.session.port != 0 || deck.slides.len == 0 { return true; }
                    let clip = if x < 420 { "copy_slide" } else if x < 478 { "cut_slide" } else { "paste_slide" };
                    return slide_clipboard(ws,doc,sheet,calc,deck,md,pdoc,clip);
                }
                if x >= 211 && x < 345 {
                    let duplicate = x < 278;
                    if ws.session.port != 0 || deck.slides.len <= (if duplicate { 0 } else { 1 }) { return true; }
                    let kind = if duplicate { EDIT_DUPLICATE_SLIDE } else { EDIT_DELETE_SLIDE };
                    return commit_local(ws,doc,sheet,calc,deck,md,pdoc,Edit { kind: kind, .. },"");
                }
            } else if word_find {
                action = ui_shortcuts::CMD_FIND;
            } else if y >= lo.status_bar.y {
                let zoom_action = if t.surface == kgpui_theme::SURFACE_SPREADSHEET {
                    let dist = ws.width - x;
                    let minus = if ws.width > 960 { 158 } else if ws.width > 700 { 148 } else { 140 };
                    if abs(dist - minus) < 12 { 1 } else if dist >= 8 && dist < 32 { 2 } else { 0 }
                } else { koffice_surface::zoom_hit(ws.width,t.surface,lo.status_bar.y,x,y) };
                if zoom_action == 1 { action = ui_shortcuts::CMD_ZOOM_OUT; }
                if zoom_action == 2 { action = ui_shortcuts::CMD_ZOOM_IN; }
            }
        }
        if action >= 0 { return command(ws, doc, sheet, calc, deck, md, pdoc, cm, action); }
        // File switching is a fallback in the unused parts of the toolbar.
        if t.surface != kgpui_theme::SURFACE_DOCUMENT && ev.x >= 0 && ev.y >= 0 && ev.y < 36 && ws.tabs.len > 1 {
            let slot = ev.x / 180;
            if slot < ws.tabs.len && slot != ws.active_tab && ws.tabs[slot].open {
                return switch_tab(ws, slot, doc, sheet, calc, deck, md, pdoc, cm);
            }
        }
        if t.surface == kgpui_theme::SURFACE_SPREADSHEET {
            var rows: koffice_surface::GridBand[>..] = [];
            var columns: koffice_surface::GridBand[>..] = [];
            koffice_surface::grid_layout_at(lo,sheet,calc,t.zoom_pct,t.sheet_origin,rows,columns);
            let row,col = koffice_surface::grid_hit(lo,ev.x,ev.y,rows[..],columns[..]);
            if row >= 0 {
                if (ev.mods & kgpui_input::MOD_SHIFT) != 0 { return extend_grid_selection(ws,sheet,row,col); }
                return select_cell(ws, sheet, row, col);
            }
        }
    }
    return false;
}

// One room corresponds to one immutable source file. A revision is a durable
// server event, independent of a particular client's last local Save.
fn init_room(ws: DesktopWorkspace&, port: i32) -> bool {
    if ws.tabs.len != 1 || ws.active_tab != 0 || ws.tabs[0].text_format != 0 || ws.tabs[0].cursor != -1 { return false; }
    ws.session = room::Client { port: port, .. };
    ws.room_document.clear();
    ws.room_document.append(surface_name(ws.tabs[0].surface));
    ws.room_document.push('-');
    ws.room_document.append(collab::sha256_hex_bytes(tab_source(ws,ws.tabs[0]))[..]);
    ws.room_heads.clear();
    ws.room_heads.push(-1);
    ws.room_timeline.clear();
    return true;
}

fn apply_room_event(ws: DesktopWorkspace&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&,
    e: room::Event, text: const u8[:]) -> bool {
    if e.rev != ws.room_heads.len || e.rev > room::MAX_EVENTS || e.actor.len == 0 { return false; }
    var t = ws.tabs[0];
    if e.kind == room::RESTORE {
        if e.row < 0 || e.row >= ws.room_heads.len { return false; }
        // Rebuild forward links from immutable predecessors. A later restore
        // can still select any prior version, including an abandoned branch.
        var cursor = ws.room_heads[e.row];
        t.cursor = cursor;
        var next = -1;
        while cursor >= 0 {
            ws.edits[cursor].next = next;
            next = cursor;
            cursor = ws.edits[cursor].previous;
        }
        t.first = next;
        t.content_gen++;
        t.dirty = t.cursor != t.saved_cursor;
        clear_selection(t);
        t.review.active_id = -1;
        if !project(ws,t,doc,sheet,calc,deck,md,pdoc) { return false; }
        ws.tabs[0] = t;
    } else {
        let surface = t.surface;
        let allowed = e.kind == EDIT_TEXT || (e.kind == room::REVIEW_BATCH &&
            (surface == kgpui_theme::SURFACE_DOCUMENT || surface == kgpui_theme::SURFACE_SPREADSHEET)) ||
            (surface == kgpui_theme::SURFACE_SPREADSHEET && (e.kind == EDIT_NUMBER || e.kind == EDIT_FORMULA || e.kind == room::PASTE || e.kind == room::FILL)) ||
            (surface == kgpui_theme::SURFACE_PRESENTATION && (e.kind == EDIT_SLIDE || e.kind == room::NOTES)) ||
            (surface == kgpui_theme::SURFACE_DOCUMENT && ((e.kind >= EDIT_COMMENT && e.kind <= EDIT_RESOLVE) || e.kind == room::SPLICE || e.kind == room::REPLACE || e.kind == room::FORMAT)) ||
            (surface == kgpui_theme::SURFACE_PDF && e.kind == EDIT_ROTATE && e.delta % 90 == 0);
        if !allowed || (surface == kgpui_theme::SURFACE_SPREADSHEET && e.sheet >= calc.sheet_count) { return false; }
        if surface == kgpui_theme::SURFACE_DOCUMENT && e.kind == EDIT_TEXT && !docx_review::valid(text,16384) { return false; }
        let cmd = Edit { kind: e.kind, sheet_id: e.sheet, row: e.row, col: e.col, delta: e.delta, author: e.actor, .. };
        if !commit_local(ws,doc,sheet,calc,deck,md,pdoc,cmd,text) { return false; }
        if surface == kgpui_theme::SURFACE_PRESENTATION && ws.session.port > 0 &&
            e.actor[..] != ws.session.account[..] && t.active_page >= 0 && t.active_page < deck.slides.len {
            deck.active_slide = t.active_page;
            ws.tabs[0].active_page = t.active_page;
        }
    }
    ws.tabs[0].undo_depth = 0;
    ws.tabs[0].redo_depth = 0;
    ws.room_heads.push(ws.tabs[0].cursor);
    ws.room_timeline.push(e);
    ws.session.last_actor = e.actor;
    ws.session.last_change = e.time;
    ws.session.revision = e.rev;
    return true;
}

fn exchange_edits(ws: DesktopWorkspace&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&, cmd: Edit, text: const u8[:]) -> bool {
    if ws.session.port < 1 || ws.tabs.len != 1 || ws.active_tab != 0 { return fail(ws,"not_connected"); }
    var event = room::Event { kind: cmd.kind, row: cmd.row, col: cmd.col, delta: cmd.delta,
        sheet: if cmd.sheet_id < 0 { ws.tabs[0].active_sheet } else { cmd.sheet_id }, rev: ws.session.revision, .. };
    event.id = ws.session.next_id;
    ws.session.next_id.clear();
    if event.id.len == 0 {
        var id: u8[>..] = [];
        if !room::new_id(id) { return fail(ws,"operation_id_failed"); }
        event.id.append(id[..]);
    }
    var response: u8[>..] = [];
    let started = clock_ns();
    let wall = time_ns();
    ws.session.last_poll = started;
    // A lost acknowledgement must not turn one keystroke into two edits.
    // A transport retry uses exactly the original ID and base revision.
    if !room::exchange(ws.session,ws.room_document[..],event,text,response) &&
        (cmd.kind == room::SYNC || !room::exchange(ws.session,ws.room_document[..],event,text,response)) {
        ws.session.online = false;
        return fail(ws,"room_unavailable");
    }
    if starts_with(response[..],"ERR ") {
        let reason = response[4..min(response.len,125)];
        if reason == "access_denied" || reason == "document_mismatch" || reason == "session_changed" { ws.session.online = false; }
        return fail(ws,reason);
    }
    let end = find(response[..],"\n");
    if end < 0 { return fail(ws,"invalid_room_response"); }
    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let n, err = json::parse(response[..end],nodes,buf);
    if err.len != 0 { return fail(ws,"invalid_room_response"); }
    let id, a = json::as_string(json::member(n,"room"));
    let role, b = json::as_i64(json::member(n,"role"));
    let source_key, has_key = json::as_string(json::member(n,"sourceKey"));
    if !has_key || source_key.len != 64 { return fail(ws,"invalid_room_source"); }
    let actor, c = json::as_string(json::member(n,"actor"));
    let people, d = json::as_string(json::member(n,"members"));
    let rev, f = json::as_i64(json::member(n,"revision"));
    if !a || !b || !c || !d || !f || id.len != 32 || !room::valid_string(actor,1,64) ||
        !room::valid_string(people,1,1024) || role < 0 || role > room::OWNER || rev < ws.session.revision ||
        rev > room::MAX_EVENTS || (ws.session.id.len > 0 && ws.session.id[..] != id) { return fail(ws,"invalid_room_header"); }
    let controlled, present = json::as_bool(json::member(n,"controlled"));
    if ws.session.controlled {
        let ttl, valid = json::as_i64(json::member(n,"draftSeconds"));
        if !present || !controlled || !valid || ttl < 0 || ttl > room::MAX_DRAFT_SECONDS ||
            (role < collab::MODE_EDIT && ttl != 0) { return fail(ws,"invalid_draft_policy"); }
        // Count the entire request, including transport time, against the lease.
        ws.session.draft_seconds = ttl;
        ws.session.draft_start = started;
        ws.session.draft_wall = wall;
    } else if present || json::member(n,"draftSeconds") { return fail(ws,"invalid_draft_policy"); }
    ws.session.source_key.clear(); ws.session.source_key.append(source_key);
    ws.session.id.clear(); ws.session.id.append(id);
    ws.session.role = role;
    ws.session.account.clear(); ws.session.account.append(actor);
    ws.session.people.clear(); ws.session.people.append(people);
    var pos = end+1;
    while pos < response.len {
        let len = find(response[pos..],"\n");
        if len <= 0 { return fail(ws,"invalid_room_event"); }
        var received = room::Event { .. };
        var payload: u8[>..] = [];
        if !room::decode_event(response[pos..pos+len],received,payload) || received.rev > rev ||
            !apply_room_event(ws,doc,sheet,calc,deck,md,pdoc,received,payload[..]) { return fail(ws,"invalid_room_event"); }
        pos += len+1;
    }
    if ws.session.revision != rev { return fail(ws,"room_revision_gap"); }
    if cmd.kind != room::SYNC || !ws.session.online { ws.last_error.clear(); }
    ws.session.online = true;
    version_history::refresh(ws.history,ws.session);
    return true;
}

fn commit_edit(ws: DesktopWorkspace&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&, cmd: Edit, text: const u8[:]) -> bool {
    if ws.session.port > 0 { return exchange_edits(ws,doc,sheet,calc,deck,md,pdoc,cmd,text); }
    return commit_local(ws,doc,sheet,calc,deck,md,pdoc,cmd,text);
}

fn write_session_state(ws: const DesktopWorkspace&, out: u8[>..]&) {
    let s = ws.session;
    format(out,",\"room\":{\"revision\":",s.revision,",\"online\":",s.online,",\"role\":\"",room::role_name(s.role),"\",\"actor\":");
    json::format_string(out,s.account[..]);
    out.append(",\"members\":");
    json::format_string(out,s.people[..]);
    out.append(",\"versions\":[");
    for e, i in ws.room_timeline {
        if i > 0 { out.push(','); }
        format(out,"{\"version\":",e.rev,",\"time\":",e.time,",\"kind\":",e.kind,",\"actor\":");
        json::format_string(out,e.actor[..]);
        if e.kind == room::RESTORE { format(out,",\"restoredFrom\":",e.row); }
        out.push('}');
    }
    out.append("]}");
}
