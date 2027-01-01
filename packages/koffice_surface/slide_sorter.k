// Logical slots used by painting, hit testing and keyboard reveal in sorter view.
namespace koffice_surface;
import std;
import kgpui;
import koffice_raster;
import koffice_pptx;
import .office_ribbon;

struct SlideSorter {
    cols: i64,
    start: i64,
    end: i64,
    left: i64,
    top: i64,
    width: i64,
    height: i64,
    column_stride: i64,
    row_stride: i64,
}

fn slide_sorter(width: i64, height: i64, collapsed: bool, zoom: i64, count: i64,
                first: i64, reveal: i64 = -1) -> SlideSorter {
    let lo = office_layout(width,height,collapsed,kgpui_theme::SURFACE_PRESENTATION);
    let min_cols = if zoom > 130 { 1 } else { 2 };
    let cols = clamp((width-16+max(zoom,1)*3/2)/(max(zoom,1)*3+16),min_cols,max(min_cols,min(12,width/104)));
    let pitch = max(20,(width-16)/cols);
    let free = max(1,lo.workspace.h-28);
    let h = clamp((pitch-16)*9/16,1,max(1,free-24));
    let w = min(pitch-16,max(1,h*16/9));
    let rows = max(1,free/(h+24));
    let limit = max(0,(count+cols-1)/cols-rows);
    var row = clamp(first/cols,0,limit);
    if reveal >= 0 && reveal < count {
        row = clamp(row,max(0,reveal/cols-rows+1),min(reveal/cols,limit));
    }
    return SlideSorter { cols:cols, start:row*cols, end:min(count,(row+rows)*cols),
        left:8+(pitch-w)/2, top:lo.workspace.y+16, width:w, height:h, column_stride:pitch, row_stride:h+24 };
}

fn sorter_hit(grid: SlideSorter, x: i64, y: i64, dropping: bool = false) -> i64 {
    if x < grid.left || y < grid.top { return -1; }
    let dx = x-grid.left;
    let dy = y-grid.top;
    let col = dx/grid.column_stride;
    let index = grid.start+dy/grid.row_stride*grid.cols+col;
    if col >= grid.cols || index >= grid.end || dx%grid.column_stride >= grid.width ||
       dy%grid.row_stride >= grid.height { return -1; }
    return index+(if dropping && dx%grid.column_stride >= grid.width/2 { 1 } else { 0 });
}

fn slide_mode_center(width: i64) -> i64 {
    return width - (if width > 640 { 239 } else { 214 });
}

fn draw_slide_sorter(c: raster::Canvas&, grid: SlideSorter, deck: const pptx::PresentationDeck&,
                     drop: i64, p: kgpui_theme::Palette) {
    for n in (grid.end-grid.start) {
        let i = grid.start+n;
        let x = grid.left+n%grid.cols*grid.column_stride;
        let y = grid.top+n/grid.cols*grid.row_stride;
        raster::box_shadow(c,x,y,grid.width,grid.height,0,6,18,raster::rgba(26,30,43,33));
        slide_card(c,deck,i,x,y,grid.width,grid.height,p);
        if i == deck.active_slide {
            raster::stroke_rounded_rect(c,x-3,y-3,grid.width+6,grid.height+6,5,2,p.accent);
        } else {
            raster::stroke_rect(c,x,y,grid.width,grid.height,1,p.line);
        }
        ribbon_caption(c,x+grid.width/2,y+grid.height+5,str(i+1),11,if i == deck.active_slide { p.accent } else { p.muted });
        if drop == i || (drop == grid.end && i+1 == grid.end) {
            raster::fill_rect(c,if drop == i { x-9 } else { x+grid.width+6 },y,3,grid.height,p.accent);
        }
    }
}
