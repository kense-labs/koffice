import std;
import kgpui;
import koffice_raster;
import koffice_surface;

fn test_file_tab_slots_follow_open_order_without_renumbering() {
    var ws = koffice_workspace::DesktopWorkspace { width: 375, height: 480, active_tab: 0, .. };
    ws.tabs.push(koffice_workspace::TabEntry { .. });
    assert(koffice_workspace::editor_height(ws) == 480);
    for i in 6 { ws.tabs.push(koffice_workspace::TabEntry { open:i != 1,.. }); }
    assert(koffice_workspace::editor_height(ws) == 446);
    assert(koffice_workspace::file_tab_hit(ws,10) == 6);
    assert(koffice_workspace::file_tab_hit(ws,46) == 0);
    assert(koffice_workspace::file_tab_hit(ws,220) == 1);
    assert(koffice_workspace::file_tab_hit(ws,374) == 1);
    ws.active_tab = 3;
    assert(koffice_workspace::file_tab_hit(ws,10) == 1);
    assert(koffice_workspace::file_tab_hit(ws,220) == 3);
    assert(koffice_workspace::file_tab_hit(ws,374) == 4);
    ws.active_tab = 6;
    assert(koffice_workspace::file_tab_hit(ws,374) == 0);
    ws.width = 1280;
    assert(koffice_workspace::file_tab_hit(ws,372) == 3);
    assert(koffice_workspace::file_tab_hit(ws,1200) == -1);
}

fn test_file_strip_keeps_editor_pixels_and_marks_background_dirty_file_at_both_scales() {
    for scale in [1,2] {
        var ws = koffice_workspace::DesktopWorkspace { width: 640, height: 400, active_tab: 1, .. };
        let a = "目录/表 格.xlsx";
        let b = "b.md";
        ws.paths.append(a);
        ws.paths.append(b);
        ws.tabs.push(koffice_workspace::TabEntry { surface:kgpui_theme::SURFACE_SPREADSHEET,path_len:a.len,dirty:true,.. });
        ws.tabs.push(koffice_workspace::TabEntry { surface:kgpui_theme::SURFACE_MARKDOWN,path_off:a.len,path_len:b.len,.. });
        var c = raster::Canvas { dpr:scale,.. };
        let y = koffice_workspace::editor_height(ws);
        assert(raster::init(c,ws.width,y,raster::rgb(17,88,203)));
        assert(koffice_workspace::render_file_bar(ws,c,y));
        assert(c.height == 400*scale && c.width == 640*scale && c.pixels.len == c.stride*c.height);
        assert(raster::get_pixel(c,0,y*scale-1).b == 203);
        let p = kgpui_theme::palette(ws.theme_mode,kgpui_theme::SURFACE_SPREADSHEET);
        let bar = koffice_workspace::file_tabs(ws);
        let dot = raster::get_pixel(c,(bar.inset+bar.stride-28)*scale,(y+17)*scale);
        assert(dot.r == p.accent.r && dot.g == p.accent.g && dot.b == p.accent.b);
        let top = raster::get_pixel(c,(bar.inset+bar.stride+1)*scale,y*scale);
        let selected = kgpui_theme::palette(ws.theme_mode,kgpui_theme::SURFACE_MARKDOWN);
        assert(top.r == selected.accent.r && top.g == selected.accent.g && top.b == selected.accent.b);
        for row in c.height { assert(c.pixels[row*c.stride] == 0); }
    }
}
