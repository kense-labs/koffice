import std;
import koffice_markdown;
import koffice_surface;
import koffice_raster;

fn test_markdown_table_selection_across_modes() {
    var next: u8[>..] = [];
    let a,b,ok = markdown::apply_editor_command("中文🌟",4,4,markdown::MODE_VISUAL,"table","","",next);
    assert(ok && a == 8 && b == a);
    assert(next[..] == "中文🌟\n\n|  |  |  |\n| --- | --- | --- |\n|  |  |  |\n|  |  |  |");
    var typed: u8[>..] = [];
    let x,y,edited = markdown::apply_editor_command(next[..],a,b,markdown::MODE_VISUAL,"replace","X","",typed);
    assert(edited && x == 9 && y == x);
    assert(starts_with(typed[..],"中文🌟\n\n| X |  |  |\n"));
    var src: u8[>..] = [];
    let i,j,inserted = markdown::apply_editor_command("尾",0,0,markdown::MODE_SOURCE,"table","","",src);
    assert(inserted && i == 2 && j == 10);
    assert(src[i..j] == "Column 1" && ends_with(src[..],"\n\n尾"));
}

fn test_markdown_task_address_follows_parser() {
    let src = "```md\r\n- [ ] not a task\r\n```\r\n\t* [X] ✅\r\n- [ ] 二\r\n";
    var out: u8[>..] = [];
    assert(markdown::toggle_task_checkbox(src,0,out));
    assert(out[..] == "```md\r\n- [ ] not a task\r\n```\r\n\t* [ ] ✅\r\n- [ ] 二\r\n");
    assert(!markdown::toggle_task_checkbox(src,2,out));
    assert(out[..] == src);
}

fn test_markdown_layout_targets_original_table_bytes() {
    let source = "# 标题\r\n\r\n  | a\\|b | c |\r\n  | --- | --- |\r\n  | 🌟 |  |\r\n\r\n- [ ] 任务";
    var doc = markdown::MdDocument { .. };
    assert(markdown::parse(source,doc));
    assert(doc.stats.table_count == 1 && doc.stats.task_total == 1);
    var canvas = raster::Canvas { .. };
    let left = koffice_surface::md_preview_hit(canvas,doc,source,markdown::MODE_VISUAL,50,1280,900,352,185);
    assert(left.cell == find(source,"a\\|b"));
    let right = koffice_surface::md_preview_hit(canvas,doc,source,markdown::MODE_VISUAL,50,1280,900,643,185);
    assert(right.cell == find(source,"c |"));
    let after = koffice_surface::md_preview_hit(canvas,doc,source,markdown::MODE_VISUAL,50,1280,900,680,185);
    assert(after.cell == right.cell+1);
    let bottom = koffice_surface::md_preview_hit(canvas,doc,source,markdown::MODE_VISUAL,50,1280,900,511,237);
    assert(bottom.cell == find(source,"🌟")+4);
    let first,last = markdown::cell_at(doc,bottom.cell);
    assert(source[first..last] == "🌟");
    let task = koffice_surface::md_preview_hit(canvas,doc,source,markdown::MODE_VISUAL,50,1280,900,349,303);
    assert(task.task == find(source,"[ ]")+1);
    let narrow = koffice_surface::md_preview_hit(canvas,doc,source,markdown::MODE_SPLIT,50,500,900,349,303);
    assert(narrow.task == -1 && narrow.cell == -1);
}
