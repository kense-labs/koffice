// Canonical KOffice Design System Tokens — 1:1 parity with
// aster/packages/ui/src/styles/tokens/spec-roles.css and
// aster/packages/office/src/styles/tokens.css.
namespace kgpui_theme;
import koffice_raster;

const THEME_LIGHT: i64 = 0;
const THEME_DARK: i64 = 1;

const SURFACE_DOCUMENT: i64 = 0;
const SURFACE_SPREADSHEET: i64 = 1;
const SURFACE_PRESENTATION: i64 = 2;
const SURFACE_MARKDOWN: i64 = 3;
const SURFACE_PDF: i64 = 4;

// Canonical chrome dimensions (px) matching packages/office CSS
const RIBBON_TAB_ROW_HEIGHT: i64 = 36;
const RIBBON_PANEL_HEIGHT: i64 = 68;
const PREVIEW_BAR_HEIGHT: i64 = 36;
const PDF_TOOLBAR_HEIGHT: i64 = 40;
const FORMULA_BAR_HEIGHT: i64 = 32;
const NAME_BOX_WIDTH: i64 = 88;
const STATUS_BAR_HEIGHT: i64 = 30;
const RADIUS_ROW: i64 = 8;
const RADIUS_SEGMENT_PILL: i64 = 6;
const RADIUS_DIALOG: i64 = 12;

struct Palette {
    dark: bool = false,
    bg: raster::Rgba,
    panel: raster::Rgba,
    panel_soft: raster::Rgba,
    panel_strong: raster::Rgba,
    ink: raster::Rgba,
    body: raster::Rgba,
    muted: raster::Rgba,
    line: raster::Rgba,
    line_strong: raster::Rgba,
    accent: raster::Rgba,
    blue: raster::Rgba,
    green: raster::Rgba,
    red: raster::Rgba,
    warning: raster::Rgba,
    page_sheet: raster::Rgba,
    page_ink: raster::Rgba,
}

fn palette(mode: i64, surface: i64) -> Palette {
    if mode == THEME_DARK {
        var accent = raster::hex(0xF2F3F5);
        if surface == SURFACE_SPREADSHEET { accent = raster::hex(0x3CCF91); }
        else if surface == SURFACE_PRESENTATION { accent = raster::hex(0xF28B66); }
        return Palette {
            dark: true,
            bg: raster::hex(0x101118),
            panel: raster::hex(0x171820),
            panel_soft: raster::hex(0x1E2028),
            panel_strong: raster::hex(0x282B35),
            ink: raster::hex(0xF2F3F5),
            body: raster::hex(0xA4A8B2),
            muted: raster::hex(0x8D929E),
            line: raster::hex(0x2A2D35),
            line_strong: raster::hex(0x3A3D48),
            accent: accent,
            blue: raster::hex(0x6CA3FF),
            green: raster::hex(0x3CCF91),
            red: raster::hex(0xF27777),
            warning: raster::hex(0xEDA94C),
            page_sheet: raster::hex(0xFFFFFF),
            page_ink: raster::hex(0x20232B),
        };
    }
    var accent = raster::hex(0x171717);
    if surface == SURFACE_SPREADSHEET { accent = raster::hex(0x107C41); }
    else if surface == SURFACE_PRESENTATION { accent = raster::hex(0xC43E1C); }
    return Palette {
        dark: false,
        bg: raster::hex(0xE6E6E6),
        panel: raster::hex(0xFFFFFF),
        panel_soft: raster::hex(0xF5F5F5),
        panel_strong: raster::hex(0xF2F3F5),
        ink: raster::hex(0x171717),
        body: raster::hex(0x3F3F3F),
        muted: raster::hex(0x8A8A8A),
        line: raster::hex(0xEFEFEF),
        line_strong: raster::hex(0xECECEC),
        accent: accent,
        blue: raster::hex(0x2864E8),
        green: raster::hex(0x14A675),
        red: raster::hex(0xB42318),
        warning: raster::hex(0xC97816),
        page_sheet: raster::hex(0xFFFFFF),
        page_ink: raster::hex(0x20232B),
    };
}
