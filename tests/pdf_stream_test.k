import std;
import koffice_pdf;

// Generate an independent, tiny Flate stream with a single stored DEFLATE
// block. No fixture generator or external renderer is needed for this test.
fn stored_zlib(src: const u8[:], out: u8[>..]&) {
    assert(src.len < 65536);
    out.clear();
    out.append("\x78\x01\x01");
    out.push((src.len & 255) as! u8);
    out.push((src.len >> 8) as! u8);
    out.push((255 - (src.len & 255)) as! u8);
    out.push((255 - (src.len >> 8)) as! u8);
    out.append(src);
    let sum = pdf::adler32(src);
    for i in 4 { out.push(((sum >> ((3-i)*8)) & 255) as! u8); }
}

fn push_entry(bytes: u8[>..]&, kind: u8, field1: i64, field2: i64) {
    bytes.push(kind);
    bytes.push((field1 >> 8) as! u8);
    bytes.push((field1 & 255) as! u8);
    bytes.push((field2 >> 8) as! u8);
    bytes.push((field2 & 255) as! u8);
}

fn make_stream_fixture(out: u8[>..]&, slot: i64, extra: const u8[:] = "") {
    // Catalog, page tree and page are compressed in one object stream.
    let catalog = "<< /Type /Catalog /Pages 2 0 R >> ";
    let tree = "<< /Type /Pages /Kids [3 0 R] /Count 1 >> ";
    let page = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 777 333] /Rotate 270 >>";
    let head = str("1 0 2 ",catalog.len," 3 ",catalog.len+tree.len," ");
    let body = str(head[..],catalog,tree,page);
    out.clear();
    out.append("%PDF-1.7\n");
    let objstm = out.len;
    var deflated: u8[>..] = [];
    stored_zlib(body[..],deflated);
    format(out,"4 0 obj\n<< /Type /ObjStm /N 3 /First ",head.len,
           " /Filter /FlateDecode /Length ",deflated.len," >>\nstream\n");
    out.append(deflated[..]);
    out.append("\nendstream\nendobj\n");
    let xref = out.len;
    var bytes: u8[>..] = [];
    push_entry(bytes,0,0,65535);
    push_entry(bytes,2,4,0);
    push_entry(bytes,2,4,1);
    push_entry(bytes,2,4,slot);
    push_entry(bytes,1,objstm,0);
    push_entry(bytes,1,xref,0);
    stored_zlib(bytes[..],deflated);
    format(out,"5 0 obj\n<< /Type /XRef /Root 1 0 R /Size 6 /W [1 2 2] /Index [0 6]",extra,
           " /Filter /FlateDecode /Length ",deflated.len," >>\nstream\n");
    out.append(deflated[..]);
    format(out,"\nendstream\nendobj\nstartxref\n",xref,"\n%%EOF\n");
}

fn test_pdf_flate_xref_stream_and_compressed_objects() {
    var raw: u8[>..] = [];
    make_stream_fixture(raw,2);
    var doc = pdf::PdfDocument { .. };
    assert(pdf::open_bytes(raw[..],doc));
    assert(doc.pages.len == 1 && doc.pages[0].width_pt == 777 && doc.pages[0].height_pt == 333);
    assert(doc.pages[0].rotation_deg == 270);
    var out: u8[>..] = [];
    assert(pdf::export_organized_pdf(doc,out));
    assert(out[..] == raw[..]);
    assert(pdf::rotate_page(doc,0,90));
    assert(pdf::add_annotation(doc,0,pdf::TOOL_FREETEXT,0.1,0.2,0.3,0.4,0xFFFFFF,"新批注") > 0);
    assert(pdf::export_organized_pdf(doc,out));
    assert(starts_with(out[..],raw[..]));
    assert(pdf::open_bytes(out[..],doc));
    assert(doc.pages.len == 1 && doc.pages[0].rotation_deg == 0);
    assert(doc.annotations.len == 1 && doc.annotations[0].text[..] == "新批注");
    // The entry for page 3 must match its actual slot in the object stream.
    make_stream_fixture(raw,1);
    assert(!pdf::open_bytes(raw[..],doc));
    assert(!pdf::export_organized_pdf(doc,out) && out.len == 0);
}

fn test_pdf_stream_revisions_keep_previous_stream_and_reject_broken_history() {
    var raw: u8[>..] = [];
    make_stream_fixture(raw,2," /ID [<1122> <3344>]");
    var doc = pdf::PdfDocument { .. };
    assert(pdf::open_bytes(raw[..],doc));
    var output: u8[>..] = [];
    for i in 2 {
        let first,_ = pdf::integer(raw[..],rfind(raw[..],"startxref")+9);
        assert(pdf::insert_blank_page(doc,1));
        assert(pdf::export_organized_pdf(doc,output));
        assert(starts_with(output[..],raw[..]));
        let current,_ = pdf::integer(output[..],rfind(output[..],"startxref")+9);
        assert(current > first && current >= raw.len);
        let id,_ = pdf::integer(output[..],current);
        var bytes: u8[>..] = [];
        let trailer = pdf::stream_dict(output[..],current,id,"/XRef",bytes);
        assert(pdf::field(trailer,"/ID") == "[<1122> <3344>]");
        assert(pdf::field(trailer,"/Prev") == str(first)[..]);
        assert(bytes.len == (id+1)*7 && pdf::column(bytes[..],id*7+1,4) == current);
        assert(pdf::open_bytes(output[..],doc) && doc.pages.len == i+2);
        assert(doc.pages[0].rotation_deg == 270 && doc.pages[1].rotation_deg == 0);
        raw.clear();
        raw.append(output[..]);
    }
    let prefixes = ["/Size ", "/W [1 ", "/Index [0 ", "%%EOF"];
    for index in prefixes.len {
        let prefix = prefixes[index];
        let pos = find(raw[..],prefix);
        assert(pos >= 0);
        let saved = raw[pos+prefix.len];
        raw[pos+prefix.len] = '9';
        assert(!pdf::open_bytes(raw[..],doc));
        raw[pos+prefix.len] = saved;
    }
    let boundary = find(raw[..],"%%EOF");
    let prior = boundary+find(raw[boundary..],"/Size ");
    assert(prior > boundary);
    let size = raw[prior+6];
    raw[prior+6] = '0';
    assert(!pdf::open_bytes(raw[..],doc));
    raw[prior+6] = size;
    let previous = rfind(raw[..],"/Prev ");
    assert(previous >= 0);
    raw[previous+6] = '9';
    assert(!pdf::open_bytes(raw[..],doc));
    make_stream_fixture(raw,2," /Encrypt 3 0 R");
    assert(!pdf::open_bytes(raw[..],doc));
    make_stream_fixture(raw,2," /Prev 9");
    assert(!pdf::open_bytes(raw[..],doc));
}
