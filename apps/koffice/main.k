// KOffice KGPUI Native Desktop Application:
// Multi-Tab Workspace, Real Disk File I/O (--open), Interactive Native Metal/Cocoa Event Loop (--gui),
// Scripted UI Journeys (--script), Live State Export (--output-state), and Offscreen Capture (--headless-capture).
import std;
import json;
import koffice_cli;
import koffice_session.file_output;
import koffice_cli.desktop;
import kcli;
import .templates;
import os;
import path;
import koffice_raster;
import koffice_i18n;
import kgpui;
import kgpui.native_host;
import koffice_ui;
import koffice_docx;
import koffice_formula;
import koffice_xlsx;
import koffice_pptx;
import koffice_pdf;
import koffice_markdown;
import koffice_surface;
import koffice_collab;

fn parse_surface(name: const u8[:]) -> i64 {
    if name == "document" { return kgpui_theme::SURFACE_DOCUMENT; }
    if name == "spreadsheet" { return kgpui_theme::SURFACE_SPREADSHEET; }
    if name == "presentation" { return kgpui_theme::SURFACE_PRESENTATION; }
    if name == "markdown" { return kgpui_theme::SURFACE_MARKDOWN; }
    if name == "pdf" { return kgpui_theme::SURFACE_PDF; }
    return kgpui_theme::SURFACE_DOCUMENT;
}

fn run_interactive_gui_loop(
    title: const u8[:],
    ws: koffice_workspace::DesktopWorkspace&,
    frame: raster::Canvas&,
    doc: writer::WriterDocument&, sheet: xlsx::SpreadsheetModel&, calc: formula::Workbook&,
    deck: pptx::PresentationDeck&, md: markdown::MdDocument&, pdoc: pdf::PdfDocument&, cm: ui_context::ContextMenu&,
    max_frames: i64
) -> bool {
    var win = kgpui_native::NativeWindow { .. };
    if !kgpui_native::create_window(title, ws.width, ws.height, win) {
        return false;
    }
    var rgba_scratch: u8[>..] = [];
    if !kgpui_native::present_canvas(win, frame, rgba_scratch) {
        let _ = kgpui_native::close_window(win);
        return false;
    }

    let force_reduced = ws.reduce_motion;
    var motion = dialog_motion::Transition { tab: ws.active_tab, dialog: koffice_workspace::modal_id(ws),
        width: frame.width, height: frame.height, .. };
    var ticks: i64 = 0;
    while kgpui_native::is_window_open(win) {
        var needs_redraw = false;
        var ev = kgpui_input::UiEvent { .. };
        var polled: i64 = 0;
        while polled < 32 {
            let rc = kgpui_native::poll_event(win, ev);
            ws.reduce_motion = force_reduced || win.reduced_motion;
            if rc < 0 {
                let _ = kgpui_native::close_window(win);
                return true;
            }
            if rc == 0 { break; }
            polled++;
            if koffice_workspace::dispatch_canvas_event(ws, ev, doc, sheet, calc, deck, md, pdoc, cm, frame, true) || ws.last_error.len > 0 {
                needs_redraw = true;
            }
        }
        if koffice_workspace::playback_tick(ws,deck,clock_ns()/1000000) { needs_redraw = true; }
        if ws.session.port > 0 && clock_ns() - ws.session.last_poll >= 500000000 {
            let old = ws.session;
            let _ = koffice_workspace::exchange_edits(ws,doc,sheet,calc,deck,md,pdoc,koffice_workspace::Edit { kind: 0, .. },"");
            if old.revision != ws.session.revision || old.online != ws.session.online ||
                old.role != ws.session.role || old.people[..] != ws.session.people[..] { needs_redraw = true; }
        }
        if needs_redraw && !koffice_workspace::render_active_frame(ws,frame,doc,sheet,calc,deck,md,pdoc,cm) {
            let _ = kgpui_native::close_window(win);
            return false;
        }
        if needs_redraw || motion.duration_ms > 0 {
            if !dialog_motion::update(motion,ws.active_tab,koffice_workspace::modal_id(ws),ws.reduce_motion,
                    clock_ns()/1000000,frame,rgba_scratch) ||
               !kgpui_native::present_pixels(win,frame.width,frame.height,rgba_scratch[..]) {
                let _ = kgpui_native::close_window(win);
                return false;
            }
        }
        ws.transition_active = motion.duration_ms > 0;
        if ws.transition_active { ws.last_transition_ms = motion.duration_ms; }
        ticks++;
        if max_frames > 0 && ticks >= max_frames {
            break;
        }
    }
    let _ = kgpui_native::close_window(win);
    return true;
}

fn run_app() -> i64 {
    let argv = args();
    // compat install publishes the running image under the standalone name.
    let executable = path::base(argv[0]);
    if executable == "koffice-cli" || executable == "koffice-cli.exe" { return office_cli::dispatch(argv[1..]); }
    var app = kcli::AppSpec { .. };
    office_desktop::build(app);
    if !office_desktop::selected(app,argv[1..]) { return office_cli::dispatch(argv[1..],"koffice"); }
    var as_json = false;
    for word in argv[1..] {
        if word == "--" { break; }
        if word == "--json" { as_json = true; }
    }
    var inv = kcli::Invocation { .. };
    if !kcli::parse_argv(app,argv[1..],inv) {
        let message = if inv.code[..] == "unexpected_argument" { "Unexpected desktop argument" } else { inv.error[..] };
        return launch_error(as_json,message);
    }
    if inv.action == kcli::ACTION_HELP { return office_cli::desktop_topic(as_json,false); }
    if inv.action != kcli::ACTION_EXECUTE { return launch_error(as_json,"Use koffice schema --json to inspect desktop options"); }
    return launch(app,inv,as_json);
}

fn launch_error(as_json: bool, message: const u8[:]) -> i64 {
    let _ = office_cli::emit_err(as_json,"use.cli.invalid_usage",message);
    return 2;
}

fn launch_failure(as_json: bool, code: const u8[:], message: const u8[:]) -> i64 {
    if as_json { return office_cli::emit_err(true,code,message); }
    write_stderr(str("koffice: ",message,"\n"));
    return 1;
}

fn launch(app: const kcli::AppSpec&, inv: const kcli::Invocation&, as_json: bool) -> i64 {
    var home = false;
    var library = false;
    var template_id = inv.pool[0..0];
    var template_path = inv.pool[0..0];
    var capture_path: u8[>..] = [];
    var script_path: u8[>..] = [];
    var state_out_path: u8[>..] = [];
    var open_paths: const u8[:][>..] = [];
    var width: i64 = 1280;
    var dpr: i64 = 1;
    var height: i64 = 800;
    var theme_mode: i64 = kgpui_theme::THEME_LIGHT;
    var locale: i64 = i18n::LOCALE_ZH_CN;
    var surface: i64 = kgpui_theme::SURFACE_DOCUMENT;
    var pdf_readonly = false;
    var reduce_motion = false;
    var ribbon_collapsed = false;
    var launch_gui = false;
    var gui_max_frames: i64 = 0;
    var probe_gpu = false;
    var serving = false;
    var has_port = false;
    var room_port: i32 = 0;
    var journal: u8[>..] = [];
    var members: u8[>..] = [];
    var port_file: u8[>..] = [];
    var tls_dir: u8[>..] = [];
    var init_tls: u8[>..] = [];
    var remote: u8[>..] = [];
    var bind_addr: u8[>..] = [];
    var ca_file: u8[>..] = [];
    var fetch = false;
    var endpoint = room_transport::Endpoint { .. };

    var selected = 0;
    for item in inv.values {
        let f = app.flags[item.flag];
        let name = f.name[..];
        if name == "json" { continue; }
        let value = kcli::pool_get(inv.pool[..],item.span);
        if value.len == 0 { return launch_error(as_json,str("Missing value for --",name)); }
        if f.kind == kcli::KIND_SWITCH && !kcli::switch_is_enabled(value) { continue; }
        selected++;
        if name == "home" { home = true; }
        else if name == "library" { library = true; }
        else if name == "create-template" {
            if template_id.len == 0 { template_id = value; }
            else { template_path = value; }
        } else if name == "open" { open_paths.push(value); }
        else if name == "script" { script_path.append(value); }
        else if name == "output-state" { state_out_path.append(value); }
        else if name == "headless-capture" { capture_path.append(value); }
        else if name == "dpr" { dpr = if value == "2" { 2 } else { 1 }; }
        else if name == "theme" { theme_mode = if value == "dark" { kgpui_theme::THEME_DARK } else { kgpui_theme::THEME_LIGHT }; }
        else if name == "locale" { locale = i18n::resolve_locale(value); }
        else if name == "surface" { surface = parse_surface(value); }
        else if name == "pdf-read-only" { pdf_readonly = true; }
        else if name == "reduce-motion" { reduce_motion = true; }
        else if name == "ribbon-collapsed" { ribbon_collapsed = true; }
        else if name == "gui" { launch_gui = true; }
        else if name == "probe-gpu" { probe_gpu = true; }
        else if name == "room-host" { remote.append(value); }
        else if name == "room-ca" { ca_file.append(value); }
        else if name == "room-bind" { bind_addr.append(value); }
        else if name == "room-tls" { tls_dir.append(value); }
        else if name == "init-room-tls" { init_tls.append(value); }
        else if name == "room-fetch" { fetch = true; }
        else if name == "serve-room" { serving = true; journal.append(value); }
        else if name == "members" { members.append(value); }
        else if name == "port-file" { port_file.append(value); }
        else if f.kind == kcli::KIND_INTEGER {
            let n,valid = parse_int(value);
            if !valid || n < 0 || ((name == "width" || name == "height") && n == 0) ||
               (name == "room-port" && n > 65535) { return launch_error(as_json,str("Out of range --",name)); }
            if name == "width" { width = n; }
            else if name == "height" { height = n; }
            else if name == "gui-max-frames" { gui_max_frames = n; }
            else if name == "room-port" { has_port = true; room_port = n as i32; }
        }
    }
    if pdf_readonly && (open_paths.len != 1 || script_path.len > 0 || has_port || serving || fetch) {
        return launch_error(as_json,"--pdf-read-only requires one local PDF without scripts or rooms");
    }
    if home || library || probe_gpu {
        if selected != 1 { return launch_error(as_json,"Select one desktop query"); }
        if home {
            print("{\"schemaVersion\":1,\"ok\":true,\"data\":{\"view\":\"home\",\"templates\":[\"blank-docx\",\"blank-xlsx\",\"blank-pptx\",\"blank-md\",\"open-pdf\",\"blank-document\",\"project-brief\",\"document-comparison\",\"table-of-contents\",\"document-index\",\"text-effects\",\"run-borders\",\"run-shading\",\"proofing-languages\",\"blank-markdown\",\"blank-spreadsheet\",\"quarterly-plan\",\"data-validation\",\"conditional-format\",\"structured-references\",\"blank-presentation\",\"strategy-deck\",\"animated-deck\"],\"locale\":\"zh-CN\",\"themes\":[\"light\",\"dark\",\"system\"]}}");
            return 0;
        }
        if library {
            print("{\"schemaVersion\":1,\"ok\":true,\"data\":{\"view\":\"library\",\"tabs\":[\"document\",\"spreadsheet\",\"presentation\",\"markdown\",\"pdf\"],\"collabEnabled\":true}}");
            return 0;
        }
    }
    if template_id.len > 0 {
        if selected != 2 || template_path.len == 0 || starts_with(template_path,"--") {
            return launch_error(as_json,"Use --create-template ID NEW_FILE");
        }
        if !desktop_templates::create(template_id,template_path) {
            return launch_failure(as_json,"use.office.template_create_failed","Cannot create template at destination");
        }
        if as_json { office_cli::emit_ok(true,"","{\"created\":true}"); }
        return 0;
    }
    if open_paths.len == 0 && (script_path.len > 0 || state_out_path.len > 0) {
        return launch_error(as_json,"--script and --output-state require --open");
    }
    if (capture_path.len > 0 || launch_gui) && (width > 4096 / dpr || height > 4096 / dpr) {
        return launch_error(as_json,"Rendered width and height may not exceed 4096 pixels");
    }

    if file_output::output_conflict(capture_path[..],state_out_path[..]) ||
       file_output::output_conflict(capture_path[..],script_path[..]) ||
       file_output::output_conflict(state_out_path[..],script_path[..]) {
        return launch_error(as_json,"Choose distinct script, capture and state paths");
    }
    for source in open_paths {
        if file_output::output_conflict(capture_path[..],source) || file_output::output_conflict(state_out_path[..],source) {
            return launch_error(as_json,"Workspace output would overwrite an open file");
        }
    }
    if init_tls.len > 0 {
        if selected != 2 || remote.len == 0 { return launch_error(as_json,"Invalid room options"); }
        if !room_transport::provision(init_tls[..],remote[..]) {
            return launch_failure(as_json,"office.collaboration.tls_init_failed","failed to create a new TLS identity directory");
        }
        office_cli::emit_ok(as_json,"{\"ok\":true,\"authority\":\"ca.der\"}","{\"authority\":\"ca.der\"}");
        return 0;
    }
    if serving || has_port || members.len > 0 || port_file.len > 0 || remote.len > 0 || ca_file.len > 0 ||
        bind_addr.len > 0 || tls_dir.len > 0 || fetch {
        if open_paths.len != 1 || probe_gpu { return launch_error(as_json,"Invalid room options"); }
        if serving {
            if members.len == 0 || launch_gui || script_path.len > 0 || capture_path.len > 0 || state_out_path.len > 0 { return launch_error(as_json,"Invalid room options"); }
            if remote.len > 0 || ca_file.len > 0 || fetch || (bind_addr.len > 0 && tls_dir.len == 0) { return launch_error(as_json,"Invalid room options"); }
            let listen = if bind_addr.len > 0 { bind_addr[..] } else { "127.0.0.1" };
            if !room_host::serve(open_paths[0],journal[..],members[..],port_file[..],room_port,listen,tls_dir[..]) {
                return launch_failure(as_json,"office.collaboration.host_failed","failed to host room");
            }
            return 0;
        }
        if room_port <= 0 || members.len > 0 || port_file.len > 0 || tls_dir.len > 0 || bind_addr.len > 0 { return launch_error(as_json,"Invalid room options"); }
        if remote.len > 0 || ca_file.len > 0 || fetch {
            if !room_transport::configure(endpoint,remote[..],ca_file[..]) { return launch_error(as_json,"Invalid room options"); }
            if fetch && !room_host::download(endpoint,room_port,open_paths[0]) {
                return launch_failure(as_json,"office.collaboration.download_failed","failed to fetch room source to a new path");
            }
        }
    }
    if probe_gpu {
        var drv: u8[>..] = [];
        let ok_gpu = kgpui_native::probe_headless_gpu(64, 64, drv);
        if as_json && !ok_gpu { return launch_failure(true,"use.office.gpu_unavailable","Native GPU unavailable"); }
        print("{\"schemaVersion\":1,\"ok\":", ok_gpu, ",\"data\":{\"driver\":\"", drv[..], "\",\"backend\":\"native-metal\"}}");
        return if ok_gpu { 0 } else { 1 };
    }

    // Only graphical modes require font resources.
    var fonts = kgpui_window::FontBundle { .. };
    var font_dir: u8[>..] = [];
    if (capture_path.len > 0 || launch_gui) && (!office_cli::bundled_font_directory(font_dir) ||
        !kgpui_window::load_fonts(fonts,font_dir[..])) {
        return launch_failure(as_json,"use.office.font_invalid","missing or invalid bundled fonts");
    }

    // Real Multi-Tab Desktop Workspace Flow (--open <file> [--script <actions.json>] [--headless-capture <png>] [--gui])
    if open_paths.len > 0 {
        var ws = koffice_workspace::DesktopWorkspace { reduce_motion: reduce_motion,
            theme_mode: theme_mode, locale: locale, width: width, height: height, ..
        };
        var doc = writer::WriterDocument { .. };
        var sheet = xlsx::SpreadsheetModel { .. };
        var calc = formula::Workbook { .. };
        var deck = pptx::PresentationDeck { .. };
        var md = markdown::MdDocument { .. };
        var pdoc = pdf::PdfDocument { .. };
        var cm = ui_context::ContextMenu { .. };

        for path in open_paths {
            let tidx = koffice_workspace::open_tab_from_disk(ws, path[..], doc, sheet, calc, deck, md, pdoc, cm);
            if tidx < 0 {
                return launch_failure(as_json,"use.office.open_failed",str("failed to open ", path[..], " (", ws.last_error[..], ")"));
            }
        }
        if pdf_readonly {
            if ws.tabs[ws.active_tab].surface != kgpui_theme::SURFACE_PDF {
                return launch_error(as_json,"--pdf-read-only requires a PDF");
            }
            ws.tabs[ws.active_tab].pdf_readonly = true;
        }
        if has_port {
            if !koffice_workspace::init_room(ws,room_port) { return launch_failure(as_json,"office.collaboration.join_failed","Cannot initialize room"); }
            ws.session.endpoint = endpoint;
            if !koffice_workspace::exchange_edits(ws,doc,sheet,calc,deck,md,pdoc,koffice_workspace::Edit { kind: 0, .. },"") {
                return launch_failure(as_json,"office.collaboration.join_failed",str("could not join room (",ws.last_error[..],")"));
            }
        }
        if !room::may_export(ws.session,state_out_path[..]) || !room::may_export(ws.session,capture_path[..]) {
            return launch_failure(as_json,"office.collaboration.protected_room_source","protected_room_source");
        }
        let new_capture = file_output::output_missing(capture_path[..]);
        let new_state = file_output::output_missing(state_out_path[..]);
        if script_path.len > 0 {
            var sraw: u8[>..] = [];
            let issue = office_cli::read_input(script_path[..],office_cli::TEXT_DOCUMENT_LIMIT,sraw);
            if issue.len > 0 { return launch_failure(as_json,issue,"Cannot read workspace script within the size limit"); }
            let reserved = [script_path[..],capture_path[..],state_out_path[..]];
            if !koffice_workspace::exec_script_json(ws, sraw[..], doc, sheet, calc, deck, md, pdoc, cm, reserved[..]) {
                if as_json {
                    var details: u8[>..] = [];
                    let phase = if ws.script_validated { "execution" } else { "validation" };
                    let reason = if ws.script_validated && ws.session.port > 0 { "room_action_failed" }
                        else if ws.last_error.len > 0 { ws.last_error[..] } else { "action_failed" };
                    format(details,"{\"phase\":\"",phase,"\",\"reason\":");
                    json::format_string(details,reason);
                    if ws.script_step >= 0 { format(details,",\"stepIndex\":",ws.script_step); }
                    details.push('}');
                    return office_cli::emit_err(true,"use.office.script_failed","Workspace action failed",details[..]);
                }
                return launch_failure(as_json,"use.office.script_failed",str("scripted UI journey execution failed (", ws.last_error[..], ")"));
            }
        }
        if capture_path.len > 0 || launch_gui {
            var frame = raster::Canvas { dpr: dpr, .. };
            if !kgpui_window::attach_fonts(frame,fonts) { return launch_failure(as_json,"use.office.font_invalid","Cannot attach fonts"); }
            if !koffice_workspace::render_active_frame(ws, frame, doc, sheet, calc, deck, md, pdoc, cm) {
                return launch_failure(as_json,"use.office.render_failed","failed to render workspace frame");
            }
            if capture_path.len > 0 {
                var png_bytes: u8[>..] = [];
                if !raster::encode_png(frame, png_bytes) ||
                   file_output::output_appeared(capture_path[..],new_capture) ||
                   !write_file_atomic(capture_path[..], png_bytes[..]) {
                    return launch_failure(as_json,"use.office.screenshot_output_failed","failed to encode/write workspace capture PNG");
                }
            }
            if launch_gui {
                if !run_interactive_gui_loop("KOffice", ws, frame, doc, sheet, calc, deck, md, pdoc, cm, gui_max_frames) {
                    return launch_failure(as_json,"use.office.window_failed","Cannot run native window");
                }
            }
        }
        var st_json: u8[>..] = [];
        koffice_workspace::workspace_state_json(ws, doc, sheet, deck, md, pdoc, st_json);
        if state_out_path.len > 0 {
            if file_output::output_appeared(state_out_path[..],new_state) ||
               !write_file_atomic(state_out_path[..], st_json[..]) {
                return launch_failure(as_json,"use.office.state_output_failed","failed to write --output-state");
            }
        }
        office_cli::emit_ok(as_json,st_json[..],st_json[..]);
        return 0;
    }

    // Standalone Offscreen Surface Capture or Interactive Native GUI Window (--surface <name> --headless-capture <png> | --gui)
    if capture_path.len > 0 || launch_gui {
        var ws = koffice_workspace::DesktopWorkspace { reduce_motion: reduce_motion,
            theme_mode: theme_mode, locale: locale, width: width, height: height, ..
        };
        var doc = writer::WriterDocument { .. };
        var sheet = xlsx::SpreadsheetModel { .. };
        var calc = formula::Workbook { .. };
        var deck = pptx::PresentationDeck { .. };
        var md = markdown::MdDocument { .. };
        var pdoc = pdf::PdfDocument { .. };
        var cm = ui_context::ContextMenu { .. };

        var tab = koffice_workspace::TabEntry {
            open: true, surface: surface,
            ribbon: ui_chrome::init_ribbon(surface, width, ribbon_collapsed),
            ..
        };
        ws.tabs.push(tab);
        ws.active_tab = 0;

        var frame = raster::Canvas { dpr: dpr, .. };
        if !kgpui_window::attach_fonts(frame,fonts) { return launch_failure(as_json,"use.office.font_invalid","Cannot attach fonts"); }
        var png_bytes: u8[>..] = [];
        var ok_render = false;
        if surface == kgpui_theme::SURFACE_DOCUMENT {
            writer::doc_init(doc, "KOffice Document", "KOffice");
            writer::add_heading(doc, 1, "KOffice Document Surface");
            writer::add_paragraph(doc, "Pure K + KGPUI Word Processor with Protocol v16 Pagination.", 28);
            writer::add_table_block(doc, "Table 1", 72, 24);
            ok_render = koffice_workspace::render_active_frame(ws, frame, doc, sheet, calc, deck, md, pdoc, cm);
        } else if surface == kgpui_theme::SURFACE_SPREADSHEET {
            xlsx::model_init(sheet, calc);
            xlsx::user_set_number(sheet, calc, 0, 0, 0, 120.0);
            xlsx::user_set_number(sheet, calc, 0, 0, 1, 240.0);
            xlsx::user_set_formula(sheet, calc, 0, 0, 2, "SUM(A1:B1)");
            xlsx::on_derived_recalculate(sheet, calc);
            let spec = koffice_surface::SpreadsheetSurfaceSpec {
                width: width, height: height, theme_mode: theme_mode,
                ribbon_collapsed: ribbon_collapsed, active_row: 0, active_col: 2,
                show_table_tab: false, ..
            };
            ok_render = koffice_surface::render_spreadsheet_surface(frame, spec, sheet, calc);
        } else if surface == kgpui_theme::SURFACE_PRESENTATION {
            pptx::deck_init(deck);
            pptx::add_slide(deck, pptx::LAYOUT_TITLE);
            pptx::add_slide(deck, pptx::LAYOUT_TITLE_CONTENT);
            ok_render = koffice_workspace::render_active_frame(ws, frame, doc, sheet, calc, deck, md, pdoc, cm);
        } else if surface == kgpui_theme::SURFACE_MARKDOWN {
            ws.md_source.append("# KOffice Markdown\n\n- [x] GFM 任务列表\n- [ ] 分屏实时预览\n\n| 列 1 | 列 2 |\n| --- | --- |\n| 1 | 2 |\n");
            markdown::parse(ws.md_source[..], md);
            ok_render = koffice_workspace::render_active_frame(ws, frame, doc, sheet, calc, deck, md, pdoc, cm);
        } else if surface == kgpui_theme::SURFACE_PDF {
            pdoc.valid = true;
            pdoc.pages.push(pdf::PdfPage { orig_index: 0, width_pt: 595, height_pt: 842, rotation_deg: 0, .. });
            pdf::add_evidence_region(pdoc, "ev-1", 0, 0.12, 0.18, 0.72, 0.14, "Evidence Region 1");
            pdf::activate_evidence(pdoc, "ev-1");
            ok_render = koffice_workspace::render_active_frame(ws, frame, doc, sheet, calc, deck, md, pdoc, cm);
        } else {
            ok_render = kgpui_scene::render_shell_frame(frame, width, height, theme_mode, surface, ribbon_collapsed);
        }
        if !ok_render {
            return launch_failure(as_json,"use.office.render_failed","failed to render surface frame");
        }
        if capture_path.len > 0 {
            if !raster::encode_png(frame, png_bytes) || !write_file_atomic(capture_path[..], png_bytes) {
                return launch_failure(as_json,"use.office.screenshot_output_failed","failed to encode/write headless capture PNG");
            }
        }
        if launch_gui {
            if !run_interactive_gui_loop("KOffice", ws, frame, doc, sheet, calc, deck, md, pdoc, cm, gui_max_frames) {
                return launch_failure(as_json,"use.office.window_failed","Cannot run native window");
            }
        }
        let result = str("{\"ok\":true,\"width\":", frame.width, ",\"height\":", frame.height, ",\"bytes\":", png_bytes.len, "}");
        office_cli::emit_ok(as_json,result[..],result[..]);
        return 0;
    }

    let lo = kgpui_layout::compute_chrome(width, height, ribbon_collapsed);
    let result = str("{\"ok\":true,\"app\":\"koffice\",\"width\":", lo.viewport.w, ",\"height\":", lo.viewport.h, ",\"density\":", lo.density_tier, "}");
    office_cli::emit_ok(as_json,result[..],result[..]);
    return 0;
}

fn main() {
    let rc = run_app();
    if rc != 0 { exit(rc as i32); }
}
