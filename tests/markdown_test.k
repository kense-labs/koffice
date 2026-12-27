import std;
import koffice_markdown;
import koffice_raster;
import kgpui;
import koffice_surface;

fn test_markdown_gfm_parse_roundtrip_and_task_toggle() {
    let sample = "# 项目文档\n\n- [ ] 第一项任务\n- [x] 已完成任务\n\n```k\nfn main() {}\n```\n\n| 列 A | 列 B |\n| --- | --- |\n| 1 | 2 |\n\n> 引用段落\n\n---\n\n访问 [KOffice](https://example.com) 与 ![图示](./logo.png)";
    var doc = markdown::MdDocument { .. };
    assert(markdown::parse(sample, doc));
    assert(doc.stats.valid);
    assert(doc.stats.heading_count == 1);
    assert(doc.stats.task_total == 2);
    assert(doc.stats.task_checked == 1);
    assert(doc.stats.code_block_count == 1);
    assert(doc.stats.table_count == 1);
    assert(doc.stats.link_count == 1);
    assert(doc.stats.image_count == 1);

    // Bidirectional task checkbox toggle
    var toggled: u8[>..] = [];
    assert(markdown::toggle_task_checkbox(sample, 0, toggled));
    assert(find(toggled[..], "- [x] 第一项任务") >= 0);
    var toggled2: u8[>..] = [];
    assert(markdown::toggle_task_checkbox(toggled[..], 1, toggled2));
    assert(find(toggled2[..], "- [ ] 已完成任务") >= 0);

    // Canonical serialize round-trip
    var ser: u8[>..] = [];
    markdown::serialize(doc, ser);
    var doc2 = markdown::MdDocument { .. };
    assert(markdown::parse(ser[..], doc2));
    assert(doc2.stats.heading_count == 1);
    assert(doc2.stats.task_total == 2);
    assert(doc2.stats.table_count == 1);
}

fn test_markdown_utf16_source_commands_and_url_safety() {
    // Mix ASCII, CJK (1 UTF-16 unit each), and Emoji (2 UTF-16 units surrogate pair)
    let src = "你好😀世界";
    // "你好" = 2, "😀" = 2, "世界" = 2 -> select "世界" at UTF-16 [4..6]
    var out: u8[>..] = [];
    let s1, e1, ok1 = markdown::apply_source_command(src, 4, 6, "bold", "", out);
    assert(ok1);
    assert(out[..] == "你好😀**世界**");
    assert(s1 == 6 && e1 == 8);

    // Heading prefix on current line
    var out2: u8[>..] = [];
    let _, _, ok2 = markdown::apply_source_command("正文内容", 2, 2, "h2", "", out2);
    assert(ok2);
    assert(out2[..] == "## 正文内容");

    // Link URL XSS validation
    assert(markdown::validate_url("https://koffice.dev/docs"));
    assert(markdown::validate_url("./assets/img.png"));
    assert(!markdown::validate_url("javascript:alert(1)"));
    assert(!markdown::validate_url("data:text/html,<script>"));
    var bad_out: u8[>..] = [];
    let _, _, ok_bad = markdown::apply_source_command("click", 0, 5, "link", "javascript:alert(1)", bad_out);
    assert(!ok_bad);

    // Reject NUL/invalid UTF-8
    var corrupt: u8[>..] = [];
    corrupt.append("# bad");
    corrupt.push(0);
    var bad_doc = markdown::MdDocument { .. };
    assert(!markdown::parse(corrupt[..], bad_doc));
}

fn test_markdown_split_panes_scroll_sync_undo_ime_and_surface() {
    // Split pane widths clamp [30%, 70%] and respect min 240 / 280 + 8px splitter
    let sw1, pw1, sp1 = markdown::compute_split_panes(1280, 50);
    assert(sp1 && sw1 >= 240 && pw1 >= 280 && sw1 + pw1 + 8 == 1280);
    let sw2, pw2, sp2 = markdown::compute_split_panes(1280, 10);
    assert(sp2 && sw2 >= 240 && pw2 >= 280 && sw2 < pw2);
    let _, _, sp_mobile = markdown::compute_split_panes(600, 50);
    assert(!sp_mobile);

    // Proportional scroll sync
    assert(markdown::sync_scroll_position(500, 1000, 2000) == 1000);
    assert(markdown::sync_scroll_position(0, 1000, 2000) == 0);
    assert(markdown::sync_scroll_position(1000, 1000, 400) == 400);

    // Independent undo/redo + IME guard
    var sess = markdown::MarkdownSession { .. };
    markdown::session_init(sess, "初始");
    markdown::session_set_content(sess, "初始内容");
    assert(sess.dirty);
    markdown::session_ime_start(sess, "zhongwen");
    assert(!markdown::session_undo(sess)); // Blocked while IME composing!
    markdown::session_ime_commit(sess, "中文");
    assert(!sess.ime_composing);
    assert(sess.content[..] == "初始内容中文");
    assert(markdown::session_undo(sess));
    assert(sess.content[..] == "初始内容");
    assert(markdown::session_redo(sess));
    assert(sess.content[..] == "初始内容中文");

    // Controlled MarkdownSurface offscreen render
    var doc = markdown::MdDocument { .. };
    assert(markdown::parse("# 标题\n\n正文", doc));
    var canvas = raster::Canvas { .. };
    let spec = koffice_surface::MarkdownSurfaceSpec { width: 1280, height: 800, theme_mode: kgpui_theme::THEME_LIGHT, .. };
    assert(koffice_surface::render_markdown_surface(canvas, spec, doc));
    var png: u8[>..] = [];
    assert(raster::encode_png(canvas, png));
    assert(png.len > 100);
}

fn test_markdown_source_preview_states_and_mode_hits() {
    let source = "# Title\n\n- [x] Read\n- [ ] Write\n\n| A | B |\n| --- | --- |\n| 1 | 2 |";
    var doc = markdown::MdDocument { .. };
    assert(markdown::parse(source,doc));
    var c = raster::Canvas { .. };
    var spec = koffice_surface::MarkdownSurfaceSpec { .. };
    assert(koffice_surface::render_markdown_source(c,spec,doc,source,false));
    assert(raster::get_pixel(c,697,180).r == 23);
    assert(raster::get_pixel(c,700,213).r == 255);
    assert(raster::get_pixel(c,940,265).r == 247);
    assert(raster::get_pixel(c,956,325).r == 236);
    assert(koffice_surface::markdown_mode_at(1130,18,1280)==markdown::MODE_VISUAL);
    assert(koffice_surface::markdown_mode_at(1190,18,1280)==markdown::MODE_SOURCE);
    assert(koffice_surface::markdown_mode_at(1240,18,1280)==markdown::MODE_SPLIT);
    assert(koffice_surface::markdown_mode_at(1240,32,1280)==-1);
    assert(koffice_surface::markdown_mode_at_locale(1092,12,1280,true)==markdown::MODE_VISUAL);
    spec.width = 375;
    assert(koffice_surface::render_markdown_source(c,spec,doc,source,true));
    assert(raster::count_non_bg_pixels(c,20,128,85,17,raster::hex(0xffffff)) > 0);
    assert(raster::count_non_bg_pixels(c,20,157,85,17,raster::hex(0xffffff)) == 0);
}

fn test_editor_block_styles_links_and_offsets() {
    var out: u8[>..] = [];
    let _,_,a = markdown::apply_editor_command("甲\n## 示例\n尾",5,7,markdown::MODE_SOURCE,"h3","","",out);
    assert(a && out[..] == "甲\n### 示例\n尾");
    let _,_,b = markdown::apply_editor_command("# 标题",0,4,markdown::MODE_VISUAL,"paragraph","","",out);
    assert(b && out[..] == "标题\n\n");
    let _,_,c = markdown::apply_editor_command("😀甲",1,3,markdown::MODE_SPLIT,"bold","","",out);
    assert(!c && out.len == 0);
    let left,right,d = markdown::apply_editor_command("😀[甲](/x)",2,9,markdown::MODE_SOURCE,"link-edit","/new","乙",out);
    assert(d && left == 3 && right == 4 && out[..] == "😀[乙](/new)");
    let _,_,e = markdown::apply_editor_command("甲",0,1,markdown::MODE_SOURCE,"link","JaVaScRiPt:bad","乙",out);
    assert(!e && out.len == 0);
    let _,_,f = markdown::apply_editor_command("甲",0,1,markdown::MODE_SOURCE,"align-right","","",out);
    assert(f && out[..] == "<p style=\"text-align: right\">甲</p>");
    assert(koffice_surface::md_toolbar_command(209,18,1280,false) == "bold");
    assert(koffice_surface::md_toolbar_command(209,18,320,false) == "");
    assert(koffice_surface::md_source_hit("甲乙",markdown::MODE_SOURCE,50,1280,800,80,85)==1);
}
