// Host driven rendering. No NSApp setup, window polling, clipboard or saves.
// Multiple independent views may be bound to the same document revision.
namespace office;
import std;
import koffice_surface;
import koffice_raster;
import kgpui;
import kgpui.native_host;
import koffice_docx;
import koffice_xlsx;
import koffice_opc;
import koffice_formula;
import koffice_pptx;
import koffice_pdf;
import koffice_markdown;
import koffice_ui;
import koffice_i18n;
import .runtime;
import .transactions;

fn editor_index(rt: const OfficeRuntime&, id: i64) -> i64 {
    for i in rt.editors.len { if rt.editors[i].id == id { return i; } }
    return INVALID_HANDLE;
}

fn create_editor(rt: OfficeRuntime&, session: i64, viewer: bool = false) -> i64 {
    if locate(rt,session) < 0 { return INVALID_HANDLE; }
    if rt.editors.len >= 32 { return LIMIT; }
    let id = next_id(rt);
    rt.editors.push(OfficeEditor { id: id, session: session, viewer: viewer, .. });
    return id;
}

fn create_viewer(rt: OfficeRuntime&, session: i64) -> i64 { return create_editor(rt,session,true); }

fn resize(rt: OfficeRuntime&, id: i64, width: i64, height: i64) -> i64 {
    let i = editor_index(rt,id);
    if i < 0 { return i; }
    let j = locate(rt,rt.editors[i].session);
    if j < 0 { return INVALID_HANDLE; }
    let minimum = if rt.sessions[j].kind[..] == "pdf" { 320 } else { 640 };
    if width < minimum || height < 400 || width > 4096 || height > 4096 { return INVALID_ARGUMENT; }
    rt.editors[i].grid_revision = -1;
    rt.editors[i].width = width;
    rt.editors[i].height = height;
    return OK;
}

fn mount(rt: OfficeRuntime&, id: i64, width: i64, height: i64) -> i64 {
    let i = editor_index(rt,id);
    if i < 0 { return i; }
    if rt.editors[i].attached { return BUSY; }
    let result = resize(rt,id,width,height);
    if result == OK { rt.editors[i].attached = true; }
    return result;
}

fn configure(rt: OfficeRuntime&, id: i64, dark: bool, english: bool, compact_view: bool) -> i64 {
    let i = editor_index(rt,id);
    if i < 0 { return i; }
    rt.editors[i].dark = dark;
    rt.editors[i].english = english;
    rt.editors[i].grid_revision = -1;
    rt.editors[i].compact = compact_view;
    return OK;
}

fn set_session(rt: OfficeRuntime&, id: i64, session: i64) -> i64 {
    let i = editor_index(rt,id);
    let j = locate(rt,session);
    if i < 0 || j < 0 { return INVALID_HANDLE; }
    // A narrow PDF viewport cannot host a full ribbon. Reject before
    // mutating the session or its selection so the host can resize first.
    if rt.editors[i].width < 640 && rt.sessions[j].kind[..] != "pdf" { return INVALID_ARGUMENT; }
    rt.editors[i].session = session;
    rt.editors[i].row = 0;
    rt.editors[i].col = 0;
    rt.editors[i].page = 0;
    rt.editors[i].range_row = 0;
    rt.editors[i].range_col = 0;
    rt.editors[i].grid_revision = -1;
    return OK;
}

fn unmount(rt: OfficeRuntime&, id: i64) -> i64 {
    let i = editor_index(rt,id);
    if i < 0 || !rt.editors[i].attached { return INVALID_HANDLE; }
    rt.editors[i].attached = false;
    return OK;
}

fn destroy_editor(rt: OfficeRuntime&, id: i64) -> i64 {
    let i = editor_index(rt,id);
    if i < 0 { return i; }
    if rt.editors[i].attached { return BUSY; }
    rt.editors[i] = rt.editors[rt.editors.len-1];
    rt.editors.pop();
    return OK;
}

fn dispatch_input(rt: OfficeRuntime&, id: i64, session: i64, expected: i64, command: const u8[:]) -> i64 {
    let i = editor_index(rt,id);
    if i < 0 || !rt.editors[i].attached { return INVALID_HANDLE; }
    let e = rt.editors[i];
    // Events queued by the host before a tab switch retain the original session.
    if e.session != session { return STALE; }
    if e.viewer { return READ_ONLY; }
    return execute(rt,e.session,expected,command);
}

fn editor_grid(data: const u8[:], lo: kgpui_layout::ChromeLayout,
    rows: koffice_surface::GridBand[>..]&, cols: koffice_surface::GridBand[>..]&) -> bool {
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    if !koffice_workspace::load_xlsx_into_model(data,sheet,calc) { return false; }
    koffice_surface::grid_layout(lo,sheet,calc,100,rows,cols);
    return true;
}

// Resolve the current revision for each view. Page edits may reduce the
// page count, so clamp the stored index exactly as the renderer does.
fn editor_pdf(rt: const OfficeRuntime&, s: const DocumentSession&, e: OfficeEditor, doc: pdf::PdfDocument&) -> bool {
    if !pdf::open_bytes(content(rt,s),doc) || doc.pages.len == 0 { return false; }
    doc.active_page = clamp(e.page,0,doc.pages.len-1);
    return true;
}

// Pointer coordinates are measured from the top left of the editor frame.
// Selection is per view, even on viewers, and has no document history entry.
fn editor_pointer(rt: OfficeRuntime&, id: i64, session: i64, expected: i64,
        x: i64, y: i64, extend: i64) -> i64 {
    let i = editor_index(rt,id);
    if i < 0 || !rt.editors[i].attached { return INVALID_HANDLE; }
    var e = rt.editors[i];
    if e.session != session { return STALE; }
    let j = locate(rt,session);
    if j < 0 { return INVALID_HANDLE; }
    let s = rt.sessions[j];
    if expected != s.revision { return STALE; }
    if s.kind[..] == "pdf" {
        if extend != 0 || x < 0 || y < 0 || x >= e.width || y >= e.height { return INVALID_ARGUMENT; }
        var doc = pdf::PdfDocument { .. };
        if !editor_pdf(rt,s,e,doc) { return INVALID_FILE; }
        var page = koffice_surface::pdf_page_button_hit(e.width,x,y,doc.active_page,doc.pages.len);
        if e.width < 640 && (e.viewer || s.readonly) && y >= 5 && y < 35 && x >= 8 && x < 80 {
            page = koffice_surface::pdf_step_page(doc.active_page,doc.pages.len,x >= 44);
        }
        if page < 0 {
            let spec = koffice_surface::PdfSurfaceSpec { width:e.width,height:e.height,.. };
            page = koffice_surface::pdf_thumbnail_hit(koffice_surface::pdf_rail(spec,doc),x,y);
        }
        if page < 0 || page >= doc.pages.len { return INVALID_ARGUMENT; }
        rt.editors[i].page = page;
        if page != doc.active_page {
            emit(rt,s,"PageChanged");
            let n = rt.events.len-1;
            rt.events[n].editor = id;
            rt.events[n].page_index = page;
            rt.events[n].page_count = doc.pages.len;
        }
        return OK;
    }
    if s.kind[..] != "xlsx" { return REJECTED; }
    if extend < 0 || extend > 1 { return INVALID_ARGUMENT; }
    let lo = koffice_surface::office_layout(e.width,e.height,e.compact,kgpui_theme::SURFACE_SPREADSHEET);
    // Cache only the last view's visible grid, not its workbook. A drag
    // reuses the same bounds until a session, revision or viewport change.
    if rt.grid_owner != id || e.grid_revision != expected {
        rt.grid_owner = -1;
        if !editor_grid(content(rt,s),lo,rt.grid_rows,rt.grid_cols) { return INVALID_FILE; }
        e.grid_columns = rt.grid_cols.len;
        e.grid_revision = expected;
        rt.grid_owner = id;
    }
    let row,col = koffice_surface::grid_hit(lo,x,y,rt.grid_rows[..],rt.grid_cols[..]);
    if row < 0 { return INVALID_ARGUMENT; }
    if extend == 0 {
        e.row = row;
        e.col = col;
    } else if (abs(row-e.row)+1)*(abs(col-e.col)+1) > xlsx_range::MAX_CELLS { return LIMIT; }
    let changed = e.row != rt.editors[i].row || e.col != rt.editors[i].col ||
        row != e.range_row || col != e.range_col;
    e.range_row = row;
    e.range_col = col;
    rt.editors[i] = e;
    if changed {
        emit(rt,s,"SelectionChanged");
        let n = rt.events.len-1;
        rt.events[n].editor = id;
        rt.events[n].row = e.row;
        rt.events[n].col = e.col;
        rt.events[n].range_row = row;
        rt.events[n].range_col = col;
    }
    return OK;
}

fn editor_selection(rt: const OfficeRuntime&, id: i64, out: u8[>..]&) -> i64 {
    let i = editor_index(rt,id);
    if i < 0 || !rt.editors[i].attached { return INVALID_HANDLE; }
    let e = rt.editors[i];
    let j = locate(rt,e.session);
    if j < 0 { return INVALID_HANDLE; }
    let s = rt.sessions[j];
    if s.kind[..] == "pdf" {
        var doc = pdf::PdfDocument { .. };
        if !editor_pdf(rt,s,e,doc) { return INVALID_FILE; }
        out.clear();
        format(out,"{\"editor\":",id,",\"session\":",e.session,",\"revision\":",s.revision,
            ",\"pageIndex\":",doc.active_page,",\"pageCount\":",doc.pages.len,"}");
        return OK;
    }
    if s.kind[..] != "xlsx" { return REJECTED; }
    let lo = koffice_surface::office_layout(e.width,e.height,e.compact,kgpui_theme::SURFACE_SPREADSHEET);
    var rows: koffice_surface::GridBand[>..] = [];
    var cols: koffice_surface::GridBand[>..] = [];
    let cached = rt.grid_owner == id && e.grid_revision == s.revision;
    if !cached && !editor_grid(content(rt,s),lo,rows,cols) { return INVALID_FILE; }
    let x,cw = koffice_surface::grid_span(if cached { rt.grid_cols[..] } else { cols[..] },e.col,e.col,koffice_surface::GRID_LEFT);
    let y,ch = koffice_surface::grid_span(if cached { rt.grid_rows[..] } else { rows[..] },e.row,e.row,koffice_surface::grid_first_row(lo));
    var address: u8[>..] = [];
    xlsx_ops::make_a1(e.row,e.col,address);
    out.clear();
    format(out,"{\"editor\":",id,",\"session\":",e.session,",\"revision\":",s.revision,
        ",\"sheet\":0,\"row\":",e.row,",\"col\":",e.col,",\"rangeRow\":",e.range_row,
        ",\"rangeCol\":",e.range_col,",\"address\":\"",address[..],"\",\"x\":",x,",\"y\":",y,
        ",\"gridX\":",koffice_surface::GRID_LEFT,",\"gridY\":",koffice_surface::grid_first_row(lo),
        ",\"gridBottom\":",lo.status_bar.y,",\"cellWidth\":",cw,
        ",\"cellHeight\":",ch,
        ",\"width\":",max(0,min(cw,e.width-x)),
        ",\"height\":",max(0,min(ch,lo.status_bar.y-y)),"}");
    return OK;
}

fn render(rt: const OfficeRuntime&, id: i64, fonts: const kgpui_window::FontBundle&, rgba: u8[>..]&) -> i64 {
    let i = editor_index(rt,id);
    if i < 0 || !rt.editors[i].attached { return INVALID_HANDLE; }
    let e = rt.editors[i];
    let s = rt.sessions[locate(rt,e.session)];
    let path = str("document.",s.kind[..]);
    let surface = koffice_workspace::detect_surface_from_path(path[..]);
    var ws = koffice_workspace::DesktopWorkspace { active_tab: 0, theme_mode: if e.dark { kgpui_theme::THEME_DARK } else { kgpui_theme::THEME_LIGHT },
        locale: if e.english { i18n::LOCALE_EN_US } else { i18n::LOCALE_ZH_CN }, width: e.width, height: e.height, .. };
    ws.sources.append(content(rt,s));
    let feedback = koffice_surface::pdf_save_feedback(s.revision,s.save_revision,s.access_epoch,s.save_epoch,
        s.save_ticket != 0,e.viewer || s.readonly || s.kind[..] != "pdf",s.save_failed,is_dirty(s));
    ws.tabs.push(koffice_workspace::TabEntry { pdf_readonly: e.viewer || s.readonly,
        pdf_save_failed: feedback == koffice_surface::PDF_SAVE_FAILED,
        pdf_host_saved: feedback == koffice_surface::PDF_SAVE_OK,
        surface: surface, source_len: ws.sources.len,
        active_row: e.row, active_col: e.col, range_row: e.range_row, range_col: e.range_col, dirty: is_dirty(s),
        active_page: e.page, ribbon: ui_chrome::init_ribbon(surface,e.width,e.compact), .. });
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdfdoc = pdf::PdfDocument { .. };
    var menu = ui_context::ContextMenu { .. };
    var canvas = raster::Canvas { .. };
    if !koffice_workspace::project(ws,ws.tabs[0],doc,sheet,calc,deck,md,pdfdoc) ||
        !kgpui_window::attach_fonts(canvas,fonts) ||
        !koffice_workspace::render_active_frame(ws,canvas,doc,sheet,calc,deck,md,pdfdoc,menu) ||
        !kgpui_native::canvas_to_tight_rgba(canvas,rgba) { return RENDER_FAILED; }
    return OK;
}
