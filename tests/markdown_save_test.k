import std;
import koffice_markdown;

fn test_markdown_save_ack_history_and_retry() {
    var s = markdown::MarkdownSession { .. };
    markdown::session_init(s,"初始");
    markdown::session_set_content(s,"**中文🌟**");
    var calls = 0;
    let rejected = markdown::session_save(s) { bytes =>
        calls++;
        assert(bytes == "**中文🌟**");
        false
    };
    assert(!rejected && calls == 1 && s.dirty && !s.saving);
    assert(s.saved_content[..] == "初始");
    let ok = markdown::session_save(s) { bytes =>
        calls++;
        bytes == "**中文🌟**"
    };
    assert(ok && calls == 2 && !s.dirty && !s.saving && s.undo_stack.len == 1);
    assert(markdown::session_undo(s) && s.content[..] == "初始" && s.dirty);
    assert(markdown::session_redo(s) && s.content[..] == "**中文🌟**" && !s.dirty);
    markdown::session_set_content(s,"");
    let empty = markdown::session_save(s) { bytes => bytes.len == 0 };
    assert(empty && !s.dirty && s.saved_content.len == 0);
}

fn test_markdown_save_snapshot_isolated_from_edits_and_nested_save() {
    var s = markdown::MarkdownSession { .. };
    markdown::session_init(s,"A");
    markdown::session_set_content(s,"B");
    var calls = 0;
    let saved = markdown::session_save(s) { bytes =>
        calls++;
        markdown::session_set_content(s,"C 草稿");
        let nested = markdown::session_save(s) { inner => calls++; inner.len > 0 };
        assert(!nested);
        bytes == "B"
    };
    assert(saved && calls == 1 && s.dirty && !s.saving);
    assert(s.saved_content[..] == "B" && s.content[..] == "C 草稿");
    assert(markdown::session_undo(s) && !s.dirty && s.content[..] == "B");
    let same = markdown::session_save(s) { bytes => bytes == "B" };
    assert(same && markdown::session_redo(s) && s.dirty);
}

fn test_markdown_save_rejects_incomplete_or_invalid_input() {
    var s = markdown::MarkdownSession { .. };
    markdown::session_init(s,"first");
    var calls = 0;
    for i in 4 {
        markdown::session_init(s,"first");
        markdown::session_set_content(s,"changed");
        if i == 0 { markdown::session_ime_start(s,"pin"); }
        if i == 1 { s.mode = -1; }
        if i == 2 { s.mode = 3; }
        if i == 3 { s.content.push(0); }
        let saved = markdown::session_save(s) { bytes => calls++; bytes.len > 0 };
        assert(!saved && calls == 0 && s.dirty && !s.saving);
        assert(s.saved_content[..] == "first");
    }
}

fn test_markdown_history_keeps_last_64_edits_including_saved_boundary() {
    var s = markdown::MarkdownSession { .. };
    markdown::session_init(s,"0");
    for i in 70 {
        let next = str(i+1);
        markdown::session_set_content(s,next[..]);
        if i == 68 {
            let saved = markdown::session_save(s) { bytes => bytes == "69" };
            assert(saved);
        }
    }
    assert(s.undo_stack.len == 64 && s.dirty);
    for i in 64 {
        let expected = str(69-i);
        assert(markdown::session_undo(s) && s.content[..] == expected[..]);
        assert(s.dirty == (i != 0));
    }
    assert(!markdown::session_undo(s));
    for i in 64 {
        let expected = str(7+i);
        assert(markdown::session_redo(s) && s.content[..] == expected[..]);
        assert(s.dirty == (i != 62));
    }
    assert(!markdown::session_redo(s));
    assert(markdown::session_undo(s) && !s.dirty);
    markdown::session_set_content(s,"new branch");
    assert(!markdown::session_redo(s) && s.dirty);
    assert(markdown::session_undo(s) && !s.dirty);
}

fn test_markdown_save_does_not_rebind_after_reopen() {
    var s = markdown::MarkdownSession { .. };
    markdown::session_init(s,"first");
    markdown::session_set_content(s,"pending");
    let saved = markdown::session_save(s) { bytes =>
        markdown::session_init(s,"second");
        bytes == "pending"
    };
    assert(!saved && !s.saving && !s.dirty);
    assert(s.saved_content[..] == "second" && s.content[..] == "second");
}

fn test_markdown_compaction_preserves_both_history_stacks() {
    var s = markdown::MarkdownSession { .. };
    var large: u8[>..] = [];
    for _ in 4096 { large.append("abcdefghijklmnop"); }
    markdown::session_init(s,"one");
    markdown::session_set_content(s,"two");
    markdown::session_set_content(s,large[..]);
    markdown::session_set_content(s,"four");
    assert(markdown::session_undo(s) && s.content[..] == large[..]);
    assert(markdown::session_undo(s) && s.content[..] == "two");
    assert(markdown::session_redo(s) && s.content[..] == large[..]);
    assert(markdown::session_redo(s) && s.content[..] == "four");
    assert(markdown::session_undo(s) && s.content[..] == large[..]);
    assert(markdown::session_undo(s) && s.content[..] == "two");
    markdown::session_set_content(s,"branch");
    assert(s.hist_pool.len < 65536 && !markdown::session_redo(s));
    assert(markdown::session_undo(s) && s.content[..] == "two");
    assert(markdown::session_undo(s) && s.content[..] == "one" && !s.dirty);
}
