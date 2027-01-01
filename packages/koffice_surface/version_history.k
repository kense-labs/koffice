// Room versions use immutable revision numbers. Never retarget a pending
// restore if another member edits the file while confirmation is open.
namespace version_history;
import std;
import kgpui;
import koffice_collab;
import koffice_raster;
import koffice_raster.shadow;

struct Panel {
    open: bool = false,
    selected: i64 = 0,
    skip: i64 = 0,
    confirm_at: i64 = -1,
}

const PASS: i64 = -2;
const HANDLED: i64 = -1;

fn slots(h: i64) -> i64 { return max(1,(h-116)/30); }

fn allowed(panel: Panel, s: const room::Client&) -> bool {
    return s.online && s.role == room::OWNER && panel.selected >= 0 && panel.selected < s.revision;
}

fn refresh(panel: Panel&, s: const room::Client&) {
    if !allowed(panel,s) || panel.confirm_at != s.revision { panel.confirm_at = -1; }
}

fn event(panel: Panel&, s: const room::Client&, w: i64, h: i64, ev: const kgpui_input::UiEvent&) -> i64 {
    let click = ev.kind == kgpui_input::EVT_MOUSE_DOWN;
    let key = ev.kind == kgpui_input::EVT_KEY_DOWN;
    let x = max(0,w/2-158);
    let hotkey = key && (ev.mods & (kgpui_input::MOD_CMD | kgpui_input::MOD_CTRL)) != 0 &&
        (ev.mods & kgpui_input::MOD_SHIFT) != 0 && (ev.key[..] == "h" || ev.key[..] == "H");
    if hotkey || (click && ev.y >= h-21 && ev.x >= x && ev.x < x+316) {
        panel = Panel { open: !panel.open, selected: s.revision, .. };
        return HANDLED;
    }
    if !panel.open { return PASS; }
    let left = max(0,w-360);
    let end = h-28;
    let count = slots(h);
    refresh(panel,s);
    if (key && ev.key[..] == "Escape") || (click && (ev.x < left || ev.y < 8 || ev.y >= end ||
        (ev.x >= w-45 && ev.y < 45))) {
        if panel.confirm_at >= 0 { panel.confirm_at = -1; }
        else { panel.open = false; }
    } else if (key && ev.key[..] == "Enter") || (click && ev.y >= end-39 && ev.y < end-8 && ev.x >= w-150 && ev.x < w-10) {
        if allowed(panel,s) {
            if panel.confirm_at == s.revision {
                panel.confirm_at = -1;
                return panel.selected;
            }
            panel.confirm_at = s.revision;
        }
    } else if click && ev.y >= 46 && ev.y < 46+count*30 {
        let index = s.revision - panel.skip - (ev.y-46)/30;
        if index >= 0 { panel.selected = index; }
        panel.confirm_at = -1;
    } else if ev.kind == kgpui_input::EVT_WHEEL || (key && (ev.key[..] == "ArrowDown" || ev.key[..] == "ArrowUp")) {
        let older = if key { ev.key[..] == "ArrowDown" } else { ev.delta_y < 0 };
        panel.selected = clamp(panel.selected + (if older { -1 } else { 1 }),0,s.revision);
        panel.skip = clamp(panel.skip,max(0,s.revision-panel.selected-count+1),s.revision-panel.selected);
        panel.confirm_at = -1;
    }
    return HANDLED;
}

fn label(kind: i64, en: bool) -> const u8[:] {
    if kind == room::REVIEW_BATCH { return if en { "Approved edits" } else { "批量审批" }; }
    if kind == room::RESTORE { return if en { "Restored" } else { "恢复版本" }; }
    if kind == room::FORMAT { return if en { "Formatting" } else { "文字格式" }; }
    if kind == room::PASTE { return if en { "Paste" } else { "区域粘贴" }; }
    if kind == room::FILL { return if en { "Fill" } else { "区域填充" }; }
    if kind == room::NOTES { return if en { "Notes" } else { "演讲者备注" }; }
    if kind == room::REPLACE { return if en { "Replace" } else { "替换" }; }
    if kind >= 6 && kind <= 8 { return if en { "Review" } else { "审阅" }; }
    return if en { "Edited" } else { "编辑" };
}

fn render(c: raster::Canvas&, w: i64, h: i64, p: kgpui_theme::Palette, en: bool,
    panel: Panel, s: const room::Client&, timeline: const room::Event[:]) {
    let left = max(0,w-360);
    let end = h-28;
    raster::box_shadow(c,left,8,w-left-4,end-8,0,6,18,raster::rgba(15,23,42,if p.dark { 96 } else { 30 }));
    raster::fill_rounded_rect(c,left,8,w-left-4,end-8,9,p.panel);
    raster::stroke_rounded_rect(c,left,8,w-left-4,end-8,9,1,p.line_strong);
    raster::draw_text(c,left+16,20,if en { "Version history" } else { "版本历史" },14,p.ink);
    raster::button_text(c,w-42,12,30,30,"×",15,p.muted);
    for i in slots(h) {
        let rev = s.revision-panel.skip-i;
        if rev < 0 || rev > timeline.len { break; }
        let y = 46+i*30;
        let selected = rev == panel.selected;
        if selected { raster::fill_rounded_rect(c,left+9,y,w-left-22,28,5,p.accent); }
        let ink = if selected { raster::hex(0xffffff) } else { p.body };
        var text: u8[>..] = [];
        format(text,"v",rev,"   ");
        if rev == 0 { text.append(if en { "Original" } else { "原始文件" }); }
        else {
            let item = timeline[rev-1];
            text.append(label(item.kind,en));
            if item.kind == room::RESTORE { format(text," v",item.row); }
            format(text,"   ·   ",item.actor[..]);
        }
        raster::draw_text_clipped(c,left+17,y+7,text[..],12,ink,left,y,w-20,y+29);
    }
    let caption = str(if en { "Selected  v" } else { "已选择  v" },panel.selected);
    raster::draw_text(c,left+16,end-30,caption[..],12,p.muted);
    if allowed(panel,s) {
        raster::fill_rounded_rect(c,w-150,end-39,138,31,5,p.accent);
        let confirm = panel.confirm_at == s.revision;
        let title = if confirm { if en { "Confirm restore" } else { "确认恢复" } } else { if en { "Restore" } else { "恢复到此版本" } };
        raster::button_text(c,w-150,end-39,138,31,title,12,raster::hex(0xffffff));
    }
}
