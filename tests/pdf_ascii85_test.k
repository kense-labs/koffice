import std;
import os;
import koffice_pdf;

fn test_ascii85_groups_bounds_and_filter_order() {
    var out: u8[>..] = [];
    assert(pdf::ascii85_decode("87cURD_*#TDfTZ)+T~>",13,out) && out[..] == "Hello, world!");
    assert(pdf::ascii85_decode("z !!~>\n",5,out) && out.len == 5);
    for ch in out { assert(ch == 0); }
    assert(!pdf::ascii85_decode("z~>",3,out));
    assert(!pdf::ascii85_decode("!z~>",8,out));
    assert(!pdf::ascii85_decode("uuuuu~>",8,out));
    assert(!pdf::ascii85_decode("!~>",8,out));
    assert(!pdf::ascii85_decode("!!",8,out));
    assert(!pdf::ascii85_decode("!!~>x",8,out));
    assert(pdf::content_filters("[/ASCII85Decode/FlateDecode]") == 3);
    assert(pdf::content_filters("[/FlateDecode /ASCII85Decode]") < 0);
    assert(pdf::content_filters("[/ASCII85Decode /Unknown]") < 0);
}

fn test_reportlab_two_stage_page_streams() {
    var bytes: u8[>..] = [];
    assert(read_file("tests/fixtures/pdf/reportlab_ascii85_flate.pdf",bytes));
    var doc = pdf::PdfDocument { .. };
    assert(pdf::open_bytes(bytes[..],doc));
    assert(doc.pages.len == 2 && doc.flate_streams_decoded == 2);
    assert(find(doc.text_pool[..],"Synthetic-0001") >= 0);
}
