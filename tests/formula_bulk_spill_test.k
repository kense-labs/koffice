import std;
import koffice_formula;
import koffice_opc;
import koffice_xlsx;

const BULK_PART: const u8[:] = "xl/worksheets/sheet1.xml";

fn spill_sheet(book: opc::Book&, rows: const u8[:]) {
    var zip: u8[>..] = [];
    assert(markup::create_blank_xlsx(zip) && opc::open(zip[..],book));
    let sheet = str("<x:worksheet xmlns:x=\"",markup::XL_NS,"\" xmlns:v=\"urn:vendor\"><x:dimension ref=\"A1\"/>",
                    "<x:sheetData>",rows,"</x:sheetData></x:worksheet>");
    assert(opc::set_part(book,BULK_PART,sheet[..]));
}

fn test_bulk_spills_merge_sorted_rows_preserving_siblings_and_metadata() {
    var book = opc::Book { .. };
    spill_sheet(book,"""
        <x:row r="1"><x:c r="A1"><x:f>SEQUENCE(4,2)</x:f></x:c><x:c r="D1"><x:f>SEQUENCE(4,2,11)</x:f></x:c></x:row>
        <x:row r="2" ht="17"/>
        <x:row r="4"><x:c r="B4" s="3" v:style="x"><x:extLst><v:keep/></x:extLst></x:c>
        <x:c r="C4"><x:v>900</x:v></x:c><x:c r="F4"><x:v>901</x:v></x:c><x:extLst><v:tail/></x:extLst></x:row>
    """);
    var report: u8[>..] = [];
    assert(xlsx_ops::calculate_report(book,report) == "");
    let xml = str(opc::read(book,BULK_PART));
    assert(find(xml[..],"""<x:row r="2" ht="17"><x:c r="A2"><x:v>3</x:v></x:c>""") >= 0);
    assert(find(xml[..],"""<x:row r="3"><x:c r="A3"><x:v>5</x:v></x:c>""") >= 0);
    assert(find(xml[..],"""<x:c r="B4" s="3" v:style="x"><x:v>8</x:v><x:extLst><v:keep/></x:extLst></x:c>""") >= 0);
    assert(find(xml[..],"""<x:c r="C4"><x:v>900</x:v></x:c><x:c r="D4"><x:v>17</x:v></x:c><x:c r="E4"><x:v>18</x:v></x:c><x:c r="F4"><x:v>901</x:v></x:c><x:extLst><v:tail/></x:extLst>""") >= 0);
    assert(find(report[..],"\"spillCellCount\":14") >= 0);
    assert(xlsx_ops::calculate_report(book,report) == "");
    assert(opc::read(book,BULK_PART) == xml[..]);
}

fn test_bulk_spills_transpose_sparse_inputs_and_reject_total_overflow() {
    var book = opc::Book { .. };
    spill_sheet(book,"""
        <x:row r="1"><x:c r="A1"><x:f>TRANSPOSE(A2:A1025)</x:f></x:c></x:row>
        <x:row r="2"><x:c r="A2"><x:v>2</x:v></x:c></x:row>
        <x:row r="1025"><x:c r="A1025"><x:v>9</x:v></x:c></x:row>
    """);
    var report: u8[>..] = [];
    assert(xlsx_ops::calculate_report(book,report) == "");
    assert(find(report[..],"\"spillCellCount\":1023") >= 0);
    assert(find(opc::read(book,BULK_PART),"""<x:c r="AMJ1"><x:v>9</x:v></x:c>""") >= 0);
    assert(xlsx_ops::calculate_report(book,report) == "");
    var crowded = opc::Book { .. };
    spill_sheet(crowded,"""
        <x:row r="1"><x:c r="A1"><x:f>SEQUENCE(1024)</x:f></x:c><x:c r="D1"><x:f>SEQUENCE(3)</x:f></x:c></x:row>
    """);
    let before = str(opc::read(crowded,BULK_PART));
    assert(xlsx_ops::calculate_report(crowded,report) == formula::SPILL_LIMIT);
    assert(report.len == 0 && before[..] == opc::read(crowded,BULK_PART));
}
