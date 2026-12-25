// KOffice KGPUI Native Desktop Application:
// Multi-Tab Workspace, Real Disk File I/O (--open), Interactive Scripted UI Journeys (--script),
// Live State Export (--output-state), and Headless Offscreen Visual-Parity Capture (--headless-capture).
import std;
import os;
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

fn parse_surface(name: const u8[:]) -> i64 {
    if name == "document" { return kgpui_theme::SURFACE_DOCUMENT; }
    if name == "spreadsheet" { return kgpui_theme::SURFACE_SPREADSHEET; }
    if name == "presentation" { return kgpui_theme::SURFACE_PRESENTATION; }
    if name == "markdown" { return kgpui_theme::SURFACE_MARKDOWN; }
    if name == "pdf" { return kgpui_theme::SURFACE_PDF; }
    return kgpui_theme::SURFACE_DOCUMENT;
}

fn run_app() -> i64 {
    let argv = args();
    var capture_path: u8[>..] = [];
    var script_path: u8[>..] = [];
    var state_out_path: u8[>..] = [];
    var open_paths: u8[..256][>..] = [];
    var width: i64 = 1280;
    var height: i64 = 800;
    var theme_mode: i64 = kgpui_theme::THEME_LIGHT;
    var locale: i64 = i18n::LOCALE_ZH_CN;
    var surface: i64 = kgpui_theme::SURFACE_DOCUMENT;
    var ribbon_collapsed = false;
    var launch_gui = false;
    var probe_gpu = false;

    var i = 1;
    while i < argv.len {
        let a = argv[i];
        if a == "--headless-capture" && i + 1 < argv.len {
            capture_path.clear();
            capture_path.append(argv[i + 1]);
            i += 2;
        } else if a == "--open" && i + 1 < argv.len {
            var p: u8[..256] = "";
            p.append(argv[i + 1][..min(argv[i + 1].len, 256)]);
            open_paths.push(p);
            i += 2;
        } else if a == "--script" && i + 1 < argv.len {
            script_path.clear();
            script_path.append(argv[i + 1]);
            i += 2;
        } else if a == "--output-state" && i + 1 < argv.len {
            state_out_path.clear();
            state_out_path.append(argv[i + 1]);
            i += 2;
        } else if a == "--width" && i + 1 < argv.len {
            let n, ok = parse_int(argv[i + 1]);
            if ok && n > 0 { width = n; }
            i += 2;
        } else if a == "--height" && i + 1 < argv.len {
            let n, ok = parse_int(argv[i + 1]);
            if ok && n > 0 { height = n; }
            i += 2;
        } else if a == "--theme" && i + 1 < argv.len {
            if argv[i + 1] == "dark" { theme_mode = kgpui_theme::THEME_DARK; }
            else { theme_mode = kgpui_theme::THEME_LIGHT; }
            i += 2;
        } else if a == "--locale" && i + 1 < argv.len {
            locale = i18n::resolve_locale(argv[i + 1]);
            i += 2;
        } else if a == "--surface" && i + 1 < argv.len {
            surface = parse_surface(argv[i + 1]);
            i += 2;
        } else if a == "--ribbon-collapsed" {
            ribbon_collapsed = true;
            i += 1;
        } else if a == "--gui" {
            launch_gui = true;
            i += 1;
        } else if a == "--probe-gpu" {
            probe_gpu = true;
            i += 1;
        } else if a == "--version" || a == "-V" {
            print("{\"schemaVersion\":1,\"ok\":true,\"data\":{\"app\":\"koffice\",\"version\":\"0.1.0\",\"surfaces\":[\"document\",\"spreadsheet\",\"presentation\",\"markdown\",\"pdf\"]}}");
            return 0;
        } else if a == "--home" {
            print("{\"schemaVersion\":1,\"ok\":true,\"data\":{\"view\":\"home\",\"templates\":[\"blank-docx\",\"blank-xlsx\",\"blank-pptx\",\"blank-md\",\"open-pdf\"],\"locale\":\"zh-CN\",\"themes\":[\"light\",\"dark\",\"system\"]}}");
            return 0;
        } else if a == "--library" {
            print("{\"schemaVersion\":1,\"ok\":true,\"data\":{\"view\":\"library\",\"tabs\":[\"document\",\"spreadsheet\",\"presentation\",\"markdown\",\"pdf\"],\"collabEnabled\":true}}");
            return 0;
        } else {
            i += 1;
        }
    }

    if probe_gpu {
        var drv: u8[>..] = [];
        let ok_gpu = kgpui_native::probe_headless_gpu(64, 64, drv);
        print("{\"schemaVersion\":1,\"ok\":", ok_gpu, ",\"data\":{\"driver\":\"", drv[..], "\",\"backend\":\"native-metal\"}}");
        return if ok_gpu { 0 } else { 1 };
    }

    // Load bundled Noto Sans TrueType font once for crisp 4x4 AA vector outline rendering!
    var fonts = kgpui_window::FontBundle { .. };
    let has_fonts = kgpui_window::load_fonts(fonts, "assets/fonts");

    // Real Multi-Tab Desktop Workspace Flow (--open <file> [--script <actions.json>] [--headless-capture <png>])
    if open_paths.len > 0 {
        var ws = koffice_workspace::DesktopWorkspace {
            theme_mode: theme_mode, locale: locale, width: width, height: height, ..
        };
        var doc = writer::WriterDocument { .. };
        var sheet = xlsx::SpreadsheetModel { .. };
        var calc = formula::Workbook { .. };
        var deck = pptx::PresentationDeck { .. };
        var md = markdown::MdDocument { .. };
        var pdoc = pdf::PdfDocument { .. };
        var cm = ui_context::ContextMenu { .. };

        for pi in open_paths.len {
            let tidx = koffice_workspace::open_tab_from_disk(ws, open_paths[pi][..], doc, sheet, calc, deck, md, pdoc);
            if tidx < 0 {
                write_stderr(str("koffice: failed to open ", open_paths[pi][..], "\n"));
                return 1;
            }
        }
        if script_path.len > 0 {
            var sraw: u8[>..] = [];
            if !read_file(script_path[..], sraw) {
                write_stderr("koffice: failed to read --script file\n");
                return 1;
            }
            if !koffice_workspace::exec_script_json(ws, sraw[..], doc, sheet, calc, deck, md, pdoc, cm) {
                write_stderr("koffice: scripted UI journey execution failed\n");
                return 1;
            }
        }
        if capture_path.len > 0 || launch_gui {
            var frame = raster::Canvas { .. };
            if has_fonts { let _ = raster::attach_ttf_font(frame, fonts.latin_bytes[..]); }
            if !koffice_workspace::render_active_frame(ws, frame, doc, sheet, deck, md, pdoc, cm) {
                write_stderr("koffice: failed to render workspace frame\n");
                return 1;
            }
            if capture_path.len > 0 {
                var png_bytes: u8[>..] = [];
                if !raster::encode_png(frame, png_bytes) ||
                   !write_file_atomic(capture_path[..], png_bytes[..]) {
                    write_stderr("koffice: failed to encode/write workspace capture PNG\n");
                    return 1;
                }
            }
            if launch_gui {
                let _ = kgpui_native::open_and_present_window("KOffice", frame, 0);
            }
        }
        var st_json: u8[>..] = [];
        koffice_workspace::workspace_state_json(ws, doc, sheet, deck, md, pdoc, st_json);
        if state_out_path.len > 0 {
            if !write_file_atomic(state_out_path[..], st_json[..]) {
                write_stderr("koffice: failed to write --output-state\n");
                return 1;
            }
        }
        print(st_json[..]);
        return 0;
    }

    // Standalone Offscreen Surface Capture or Native GUI Window (--surface <name> --headless-capture <png> | --gui)
    if capture_path.len > 0 || launch_gui {
        var frame = raster::Canvas { .. };
        if has_fonts { let _ = raster::attach_ttf_font(frame, fonts.latin_bytes[..]); }
        var png_bytes: u8[>..] = [];
        var ok_render = false;
        if surface == kgpui_theme::SURFACE_DOCUMENT {
            var doc = writer::WriterDocument { .. };
            writer::doc_init(doc, "KOffice Document", "KOffice");
            writer::add_heading(doc, 1, "KOffice Document Surface");
            writer::add_paragraph(doc, "Pure K + KGPUI Word Processor with Protocol v16 Pagination.", 28);
            writer::add_table_block(doc, "Table 1", 72, 24);
            let spec = koffice_surface::DocumentSurfaceSpec {
                width: width, height: height, theme_mode: theme_mode,
                ribbon_collapsed: ribbon_collapsed, show_ruler: true, show_review_pane: false,
                contextual_tab: 0,
            };
            ok_render = koffice_surface::render_document_surface(frame, spec, doc);
        } else if surface == kgpui_theme::SURFACE_SPREADSHEET {
            var sheet = xlsx::SpreadsheetModel { .. };
            var calc = formula::Workbook { .. };
            xlsx::model_init(sheet, calc);
            xlsx::user_set_number(sheet, calc, 0, 0, 0, 120.0);
            xlsx::user_set_number(sheet, calc, 0, 0, 1, 240.0);
            xlsx::user_set_formula(sheet, calc, 0, 0, 2, "SUM(A1:B1)");
            xlsx::on_derived_recalculate(sheet, calc);
            let spec = koffice_surface::SpreadsheetSurfaceSpec {
                width: width, height: height, theme_mode: theme_mode,
                ribbon_collapsed: ribbon_collapsed, active_row: 0, active_col: 2,
                show_table_tab: false,
            };
            ok_render = koffice_surface::render_spreadsheet_surface(frame, spec, sheet);
        } else if surface == kgpui_theme::SURFACE_PRESENTATION {
            var deck = pptx::PresentationDeck { .. };
            pptx::deck_init(deck);
            pptx::add_slide(deck, pptx::LAYOUT_TITLE);
            pptx::add_slide(deck, pptx::LAYOUT_TITLE_CONTENT);
            let spec = koffice_surface::PresentationSurfaceSpec {
                width: width, height: height, theme_mode: theme_mode,
                ribbon_collapsed: ribbon_collapsed, show_notes: true,
            };
            ok_render = koffice_surface::render_presentation_surface(frame, spec, deck);
        } else if surface == kgpui_theme::SURFACE_MARKDOWN {
            var md = markdown::MdDocument { .. };
            markdown::parse("# KOffice Markdown\n\n- [x] GFM 任务列表\n- [ ] 分屏实时预览\n\n| 列 1 | 列 2 |\n| --- | --- |\n| 1 | 2 |\n", md);
            let spec = koffice_surface::MarkdownSurfaceSpec {
                width: width, height: height, theme_mode: theme_mode,
                edit_mode: markdown::MODE_SPLIT, split_ratio_pct: 50,
                ribbon_collapsed: ribbon_collapsed,
            };
            ok_render = koffice_surface::render_markdown_surface(frame, spec, md);
        } else if surface == kgpui_theme::SURFACE_PDF {
            var pdoc = pdf::PdfDocument { .. };
            pdoc.valid = true;
            pdoc.pages.push(pdf::PdfPage { orig_index: 0, width_pt: 595, height_pt: 842, rotation_deg: 0, .. });
            pdf::add_evidence_region(pdoc, "ev-1", 0, 0.12, 0.18, 0.72, 0.14, "Evidence Region 1");
            pdf::activate_evidence(pdoc, "ev-1");
            let spec = koffice_surface::PdfSurfaceSpec {
                width: width, height: height, theme_mode: theme_mode,
                ribbon_collapsed: ribbon_collapsed, show_thumbnails: true,
            };
            ok_render = koffice_surface::render_pdf_surface(frame, spec, pdoc);
        } else {
            ok_render = kgpui_scene::render_shell_frame(frame, width, height, theme_mode, surface, ribbon_collapsed);
        }
        if !ok_render {
            write_stderr("koffice: failed to render surface frame\n");
            return 1;
        }
        if capture_path.len > 0 {
            if !raster::encode_png(frame, png_bytes) || !write_file_atomic(capture_path[..], png_bytes) {
                write_stderr("koffice: failed to encode/write headless capture PNG\n");
                return 1;
            }
        }
        if launch_gui {
            let _ = kgpui_native::open_and_present_window("KOffice", frame, 0);
        }
        print("{\"ok\":true,\"width\":", frame.width, ",\"height\":", frame.height, ",\"bytes\":", png_bytes.len, "}");
        return 0;
    }

    let lo = kgpui_layout::compute_chrome(width, height, ribbon_collapsed);
    print("{\"ok\":true,\"app\":\"koffice\",\"width\":", lo.viewport.w, ",\"height\":", lo.viewport.h, ",\"density\":", lo.density_tier, "}");
    return 0;
}

fn main() {
    let rc = run_app();
    if rc != 0 { exit(rc as i32); }
}
