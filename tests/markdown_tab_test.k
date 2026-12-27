import std;
import koffice_markdown;
import koffice_grapheme;

fn test_table_tab_selects_cell_source_and_skips_separator() {
    let src = "前 🌟\r\n\r\n  | 甲 |  左\\|右🌟  |\r\n  | :--- | ---: |\r\n  |  C  | D |\r\n\r\n尾";
    var doc = markdown::MdDocument { .. };
    assert(markdown::parse(src,doc));
    var row: u8[>..] = [];
    let a = grapheme::utf16_len(src[..find(src,"甲")]);
    let first = markdown::cell_move(doc,src,a,a,true,row);
    assert(first.anchor == -1 && row.len == 0);
    let b = markdown::cell_move(doc,src,a,a,false,row);
    let left = grapheme::utf16_to_byte_offset(src,b.anchor);
    let right = grapheme::utf16_to_byte_offset(src,b.head);
    assert(src[left..right] == "左\\|右🌟" && row.len == 0 && b.insert_at == -1);
    let c = markdown::cell_move(doc,src,b.head,b.anchor,false,row);
    assert(c.anchor == grapheme::utf16_len(src[..find(src,"C")]) && c.head == c.anchor+1);
    let back = markdown::cell_move(doc,src,c.anchor,c.head,true,row);
    assert(back.anchor == b.anchor && back.head == b.head);
    let last = markdown::cell_move(doc,src,c.anchor,c.head,false,row);
    let target = markdown::cell_move(doc,src,last.anchor,last.head,false,row);
    assert(target.insert_at == find(src,"\r\n\r\n尾") && row[..] == "\r\n  |  |  |");
    assert(target.anchor == grapheme::utf16_len(src[..target.insert_at])+6 && target.head == target.anchor);
}

fn refuse_tab(src: const u8[:], width: i64) {
    var doc = markdown::MdDocument { .. };
    assert(markdown::parse(src,doc));
    var row: u8[>..] = [];
    let start = find(src,"A");
    let target = markdown::cell_move(doc,src,start,start+width,false,row);
    assert(target.insert_at == -1 && target.anchor == -1 && row.len == 0);
}

fn test_table_tab_refuses_ambiguous_or_outside_selections() {
    refuse_tab("| A | B |\n| --- |\n| C | D |",0);
    refuse_tab("| A | B |\n| --- | --- |\n| C |",0);
    refuse_tab("| A | B |\n| --- | --- |\n| C | D | E |",0);
    refuse_tab("| A | B |\n| --- | --- |\n| C | D |",5);
    refuse_tab("```md\n| A | B |\n| --- | --- |\n```",0);
    refuse_tab("| A | B |\n| --- |  |\n| C | D |",0);
}

fn test_trailing_space_remains_in_visual_table_cell() {
    let src = "A | B\r\n--- | ---\r\nC | 末   ";
    var doc = markdown::MdDocument { .. };
    assert(markdown::parse(src,doc));
    let pos = grapheme::utf16_len(src)-1;
    var replacement: u8[>..] = [];
    assert(markdown::cell_input(doc,src,pos,pos,"|",replacement));
    assert(replacement[..] == "\\|");
    var row: u8[>..] = [];
    let insert = markdown::cell_move(doc,src,pos,pos,false,row);
    assert(insert.insert_at == src.len && row[..] == "\r\n|  |  |");
}
