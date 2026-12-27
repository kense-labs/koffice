// Workbook-wide format records are append-only. Existing cells keep their IDs.
namespace xlsx_ops;
import std;
import encoding.xml;
import text.unicode;
import koffice_docx;
import koffice_formula;
import koffice_opc;
import koffice_xml;
import .sheet_io;
import .sort;

fn add_style_links(book: const opc::Book&, rels_out: u8[>..]&, types_out: u8[>..]&) -> bool {
    let rels = opc::read(book,"xl/_rels/workbook.xml.rels");
    let types = opc::read(book,"[Content_Types].xml");
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(rels,"Relationship",2,spans) { return false; }
    var used: u8[>..] = [];
    used.resize(spans.len+2,0);
    for sp in spans {
        let item = rels[sp.start..sp.end];
        let kind = xlsx_io::attr(item,"Type");
        if ends_with(kind[..],"/styles") { return false; }
        let rid = xlsx_io::attr(item,"Id");
        if starts_with(rid[..],"rId") && rid.len <= 12 {
            let n,ok = parse_int(rid[3..]);
            if ok && n > 0 && n < used.len { used[n] = 1; }
        }
    }
    if !xml_dom::find_spans_at_depth(rels,"Relationships",1,spans) || spans.len != 1 { return false; }
    var id = 1;
    while used[id] == 1 { id++; }
    let root = spans[0];
    if xlsx_io::prefix(rels[root.start..root.end]).len != 0 { return false; }
    xlsx_io::insert_child(rels,root,root.inner_end,opc::relation(id,"styles","styles.xml")[..],rels_out);
    if !xml_dom::find_spans_at_depth(types,"Override",2,spans) { return false; }
    for sp in spans {
        if xlsx_io::attr(types[sp.start..sp.end],"PartName")[..] == "/xl/styles.xml" { return false; }
    }
    if !xml_dom::find_spans_at_depth(types,"Types",1,spans) || spans.len != 1 { return false; }
    let group = spans[0];
    if xlsx_io::prefix(types[group.start..group.end]).len != 0 { return false; }
    xlsx_io::insert_child(types,group,group.inner_end,opc::override("xl/styles.xml","spreadsheetml.styles")[..],types_out);
    return true;
}

fn number_code(raw: const u8[:], code: u8[..1020]&) -> bool {
    if raw.len == 0 || raw.len > 1020 || !unicode::valid_utf8(raw) { return false; }
    // Trim Unicode whitespace for alias lookup only. Spaces in a custom code are significant.
    var first = raw.len;
    var last = 0;
    var pos = 0;
    each_utf8(raw) { cp =>
        let start = pos;
        pos += if cp < 128 { 1 } else if cp < 2048 { 2 } else if cp < 65536 { 3 } else { 4 };
        let space = (cp >= 9 && cp <= 13) || cp == 32 || cp == 0x85 || cp == 160 || cp == 0x1680 ||
                    (cp >= 0x2000 && cp <= 0x200a) || cp == 0x2028 || cp == 0x2029 || cp == 0x202f ||
                    cp == 0x205f || cp == 0x3000;
        if !space { first = min(start,first); last = pos; }
    }
    if first >= last { return false; }
    let alias = formula::lower_ascii(raw[first..last]);
    let key = alias[..];
    let value = if key == "general" { "General" }
        else if key == "number" || key == "comma" { "#,##0.00" }
        else if key == "currency" { "\"$\"#,##0.00" }
        else if key == "accounting" { "_(\"$\"* #,##0.00_);_(\"$\"* \\(#,##0.00\\);_(\"$\"* \"-\"??_);_(@_)" }
        else if key == "percent" || key == "percentage" { "0.00%" }
        else if key == "scientific" { "0.00E+00" }
        else if key == "text" { "@" }
        else if key == "date" { "yyyy-mm-dd" }
        else if key == "time" { "h:mm:ss" }
        else if key == "datetime" { "yyyy-mm-dd h:mm:ss" }
        else { raw };
    var count = 0;
    var quoted = false;
    var escaped = false;
    var depth = 0;
    var sections = 1;
    each_utf8(value) { cp =>
        count++;
        if count > 255 || (cp < 32 && cp != 9 && cp != 10 && cp != 13) || cp == 65534 || cp == 65535 { return false; }
        if escaped { escaped = false; }
        else if cp == '"' { quoted = !quoted; }
        else if !quoted {
            if cp == '\\' || cp == '_' || cp == '*' { escaped = true; }
            else if cp == '[' { depth++; }
            else if cp == ']' { if depth == 0 { return false; } depth--; }
            else if cp == ';' && depth == 0 { sections++; }
        }
    }
    if quoted || depth != 0 || sections > 4 { return false; }
    code.clear();
    code.append(value);
    return true;
}

fn style_attr(src: const u8[:], key: const u8[:], n: i64, out: u8[>..]&) -> bool {
    if xlsx_io::attr(src,key).len > 0 { return replace_reference(src,key,str(n)[..],out); }
    var parser = xml::parser_new(src);
    let t = xml::next_token(parser);
    let at = t.name_start+t.name_len;
    format(out,src[..at]," ",key,"=\"",n,"\"",src[at..]);
    return true;
}

fn append_record(src: const u8[:], g: xml_dom::Span, tag: const u8[:], count: i64,
                 entry: const u8[:], out: u8[>..]&) -> bool {
    if count >= 65535 { return false; }
    out.append(src[..g.start]);
    if !style_attr(src[g.start..g.inner_start],"count",count+1,out) { return false; }
    if g.inner_start == g.end {
        out.resize(out.len-2,0);
        format(out,">",entry,"</",tag,">");
        out.append(src[g.end..]);
    } else {
        out.append(src[g.inner_start..g.inner_end]);
        out.append(entry);
        out.append(src[g.inner_end..]);
    }
    return true;
}

fn number_id(src: const u8[:], code: const u8[:], out: u8[>..]&) -> i64 {
    for id in 50 { if ooxml::builtin_code(id) == code { return id; } }
    var groups: xml_dom::Span[>..] = [];
    var items: xml_dom::Span[>..] = [];
    var next = 164;
    // A template may refer to a custom ID without defining it.
    for tag in split("cellStyleXfs cellXfs numFmts",' ') {
        if !xml_dom::find_spans_at_depth(src,tag,2,groups) || groups.len > 1 { return -1; }
        if groups.len == 0 { continue; }
        let list = src[groups[0].start..groups[0].end];
        let custom = tag == "numFmts";
        if !starts_with(list,str("<",tag)[..]) ||
           !xml_dom::find_spans_at_depth(list,if custom { "numFmt" } else { "xf" },2,items) { return -1; }
        for span in items {
            let item = list[span.start..span.end];
            let raw = xlsx_io::attr(item,"numFmtId");
            if !custom && raw.len == 0 { continue; }
            let id,valid = parse_int(raw[..]);
            if !valid || id < 0 || id >= 4294967295 || (custom && id < 164) { return -1; }
            if custom && xlsx_io::attr(item,"formatCode")[..] == code { return id; }
            next = max(next,id+1);
        }
    }
    var entry = str("<numFmt numFmtId=\"",next,"\" formatCode=\"");
    xml::escape_attr(code,entry);
    entry.append("\"/>");
    if groups.len == 0 {
        if !xml_dom::find_spans_at_depth(src,"fonts",2,groups) || groups.len != 1 { return -1; }
        let at = groups[0].start;
        format(out,src[..at],"<numFmts count=\"1\">",entry[..],"</numFmts>",src[at..]);
    } else if !append_record(src,groups[0],"numFmts",items.len,entry[..],out) { return -1; }
    return next;
}

fn fill_id(src: const u8[:], rgb: const u8[:], out: u8[>..]&) -> i64 {
    var groups: xml_dom::Span[>..] = [];
    var items: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"fills",2,groups) || groups.len != 1 { return -1; }
    let g = groups[0];
    let list = src[g.start..g.end];
    if !starts_with(list,"<fills") || !xml_dom::find_spans_at_depth(list,"fill",2,items) { return -1; }
    let entry = if rgb == "none" { str("<fill><patternFill patternType=\"none\"/></fill>") }
        else { str("<fill><patternFill patternType=\"solid\"><fgColor rgb=\"FF",rgb,"\"/></patternFill></fill>") };
    for sp,i in items { if list[sp.start..sp.end] == entry[..] { return i; } }
    if !append_record(src,g,"fills",items.len,entry[..],out) { return -1; }
    return items.len;
}
