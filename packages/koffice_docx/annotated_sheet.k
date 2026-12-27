namespace ooxml;
import std;
import fmt;
import math;
import koffice_formula;
import koffice_opc;
import koffice_xml;

fn view_number(raw: const u8[:], code: const u8[:]) -> u8[>..] {
    let spec = trim(code);
    if spec.len == 0 || spec[..] == "@" || sheet_equal(spec,"General") { return str(raw); }
    let number,valid = formula::parse_f64_strict(raw);
    if !valid { return str(raw); }
    let lower = formula::lower_ascii(spec);
    if find(lower[..],"yy") >= 0 && (contains(lower[..],'m') || contains(lower[..],'d')) {
        if number < 0 || number >= 2958466 { return str(raw); }
        // Aster uses a civil 1899-12-30 origin, skipping Excel's phantom leap day.
        let serial = floor(number) as! i64;
        if serial < 2 { return str("1899-12-",30+serial); }
        let y,m,d = formula::excel_serial_to_ymd(if serial <= 60 { serial-1 } else { serial });
        return str(y,"-",if m < 10 { "0" } else { "" },m,"-",if d < 10 { "0" } else { "" },d);
    }
    let percent = ends_with(spec,"%");
    let body = if percent { trim(spec[..spec.len-1]) } else { spec };
    var places = 0;
    if body != "0" {
        if !starts_with(body,"0.") || body.len <= 2 || body.len > 14 { return str(raw); }
        for ch in body[2..] { if ch != '0' { return str(raw); } }
        places = body.len-2;
    }
    let scaled = if percent { number*100.0 } else { number };
    var max_value = 9.22e18;
    for i in places { max_value /= 10.0; }
    if !(scaled >= -max_value && scaled <= max_value) { return str(raw); }
    var result: u8[>..] = [];
    fmt::format_float_fixed(scaled,places as! i32,result);
    if percent { result.push('%'); }
    return result;
}

fn inspect_spreadsheet(book: const opc::Book&, report: Inspection&) -> bool {
    var sheets = SheetList { .. };
    if !list_sheets(book,sheets) { return false; }
    var pool: u8[>..] = [];
    var starts: i64[>..] = [];
    var lengths: i64[>..] = [];
    parse_shared_strings(book,pool,starts,lengths);
    var cells: xml_dom::Span[>..] = [];
    var address: u8[>..] = [];
    var text: u8[>..] = [];
    for i in sheets.items.len {
        let part = sheet_part(sheets,i);
        let name = sheet_name(sheets,i);
        let src = opc::read(book,part);
        if !xml_dom::find_spans_at_depth(src,"c",4,cells) { return false; }
        var members = CellMembership { .. };
        var notes = SheetNotes { .. };
        let comments = opc::read(book,view_related_part(book,part,"/comments")[..]);
        if !report.issues && !sheet_comments(comments,notes) { return false; }
        if !report.issues && report.count >= report.limit { report.count++; }
        else if !report.issues {
            var sheet = ViewProperties { .. };
            var summary: u8[>..] = [];
            var node: u8[>..] = [];
            if !worksheet_node(book,sheets,i,0,pool[..],starts[..],lengths[..],summary,node) ||
               !view_format(sheet,node[..],true) { return false; }
            inspect_entry(book,report,str("/",name)[..],"Worksheet",0,summary[..],sheet);
            if report.count < report.limit && !read_cell_membership(src,members) { return false; }
        }
        for sp,j in cells {
            if !report.issues && report.count >= report.limit { report.count += cells.len-j; break; }
            let cell = src[sp.start..sp.end];
            if !extract_cell_value(cell,pool[..],starts[..],lengths[..],text,address) { return false; }
            let path = str("/",name,"/",address[..]);
            if report.issues {
                let formula = view_first(cell,"f");
                if formula.len > 0 {
                    var spans: xml_dom::Span[>..] = [];
                    if !xml_dom::find_spans_at_depth(cell,"f",2,spans) || spans.len != 1 { return false; }
                    var expr: u8[>..] = [];
                    if !direct_xml_text(cell[spans[0].inner_start..spans[0].inner_end],expr) { return false; }
                    ooxml_issues::inspect_formula(report,sheets,path[..],expr[..],text[..],
                                                  element_attr(cell,"t")[..] == "e",view_first(cell,"v").len > 0);
                }
                continue;
            }
            let r,c,ok = formula::parse_a1(address[..]);
            if !ok { return false; }
            var info: u8[>..] = [];
            var data: u8[>..] = [];
            var props = ViewProperties { .. };
            membership_info(name,src,members,r,c,info);
            if !cell_node(book,cell,name,address[..],text[..],info,data) || !view_format(props,data[..],true) { return false; }
            let display = view_number(text[..],view_value(props,"numberFormat"));
            inspect_entry(book,report,path[..],"Cell",1,display[..],props,part);
            if !inspect_cell_comments(book,report,comments,name,notes,r*16384+c) { return false; }
        }
        for item in notes.comments {
            if !item.emitted && !inspect_sheet_comment(book,report,comments,name,notes,item,1) { return false; }
        }
        if !inspect_sheet_pictures(book,report,src,part,name) { return false; }
    }
    return true;
}

fn inspect_sheet_pictures(book: const opc::Book&, report: Inspection&, src: const u8[:], part: const u8[:],
                          name: const u8[:]) -> bool {
    let drawing = view_first(src,"drawing");
    if drawing.len == 0 { return true; }
    var rel = HyperlinkRel { .. };
    if !read_hyperlink_rel(book,part,view_attr(drawing,"id")[..],rel) || rel.kind[..] != "drawing" || rel.external { return false; }
    let owner = table_rel_target(part,rel.target[..]);
    let raw = opc::read(book,owner[..]);
    var anchors: xml_dom::Span[>..] = [];
    if !view_children(raw,anchors) { return false; }
    var index = 0;
    for item in anchors {
        let anchor = raw[item.start..item.end];
        let picture = view_first(anchor,"pic",0);
        if picture.len == 0 { continue; }
        index++;
        var props = ViewProperties { .. };
        sheet_picture_fields(anchor,picture,props);
        inspect_entry(book,report,str("/",name,"/picture[",index,"]")[..],"Picture",1,"",props,owner[..]);
    }
    return true;
}
