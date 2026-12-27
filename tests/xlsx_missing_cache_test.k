import std;
import koffice_opc;
import koffice_xlsx;

fn cache_test_sheet(book: opc::Book&, cells: const u8[:]) {
    var blank: u8[>..] = [];
    assert(markup::create_blank_xlsx(blank));
    assert(opc::open(blank[..],book));
    var sheet: u8[>..] = [];
    sheet.append("<x:worksheet xmlns:x=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\">");
    sheet.append("<x:sheetData><x:row r=\"4\" ht=\"22\">");
    sheet.append(cells);
    sheet.append("</x:row></x:sheetData><x:mergeCells count=\"1\"><x:mergeCell ref=\"A1:G1\"/></x:mergeCells></x:worksheet>");
    assert(opc::set_part(book,"xl/worksheets/sheet1.xml",sheet[..]));
}

fn test_missing_numeric_cache_preserves_existing_values_and_xml() {
    var book = opc::Book { .. };
    var cells: u8[>..] = [];
    cells.append("<x:c r=\"C4\"><x:v>1</x:v></x:c><x:c r=\"D4\"><x:v>1</x:v></x:c><x:c r=\"E4\"><x:v>0</x:v></x:c>");
    cells.append("<x:c r=\"F4\" s=\"7\"><x:f>SUM(C4:E4)/3</x:f></x:c>");
    let cached = "<x:c r=\"G4\"><x:f>C4+D4</x:f><x:v>987</x:v></x:c>";
    cells.append(cached);
    cache_test_sheet(book,cells[..]);
    let written,ok = xlsx_ops::recalculate_book(book,true);
    assert(ok && written == 1);
    var first: u8[>..] = [];
    first.append(opc::read(book,"xl/worksheets/sheet1.xml"));
    assert(find(first[..],"<x:f>SUM(C4:E4)/3</x:f><x:v>0.6666666666666666</x:v>") >= 0);
    assert(find(first[..],"s=\"7\"") >= 0 && find(first[..],cached) >= 0);
    assert(find(first[..],"<x:mergeCell ref=\"A1:G1\"/>") >= 0);
    let second,again = xlsx_ops::recalculate_book(book,true);
    assert(again && second == 0 && first[..] == opc::read(book,"xl/worksheets/sheet1.xml"));
    let full,recalculated = xlsx_ops::recalculate_book(book);
    assert(recalculated && full == 2);
    assert(find(opc::read(book,"xl/worksheets/sheet1.xml"),"<x:f>C4+D4</x:f><x:v>2</x:v>") >= 0);
}

fn test_missing_cache_skips_shared_array_and_non_numeric_formulas() {
    var book = opc::Book { .. };
    var cells: u8[>..] = [];
    cells.append("<x:c r=\"C4\"><x:f t=\"shared\" ref=\"C4:C5\" si=\"1\">1+2</x:f></x:c>");
    cells.append("<x:c r=\"D4\"><x:f t=\"array\" ref=\"D4\">3+4</x:f></x:c>");
    cells.append("<x:c r=\"E4\"><x:f>1/0</x:f></x:c>");
    cells.append("<x:c r=\"F4\"><x:f>&quot;literal&quot;</x:f></x:c>");
    cache_test_sheet(book,cells[..]);
    var before: u8[>..] = [];
    before.append(opc::read(book,"xl/worksheets/sheet1.xml"));
    let written,ok = xlsx_ops::recalculate_book(book,true);
    assert(ok && written == 0 && before[..] == opc::read(book,"xl/worksheets/sheet1.xml"));
}

fn test_derived_host_atomic_snapshot_retry_and_reopen() {
    var book = opc::Book { .. };
    cache_test_sheet(book,"""<x:c r="C4"><x:f>1+1</x:f></x:c><x:c r="D4"><x:f>C4/3</x:f><x:v/></x:c><x:c r="E4"><x:f>2+2</x:f><x:v>987</x:v></x:c>""");
    var source: u8[>..] = [];
    assert(opc::save_book(book,source));
    var original: u8[>..] = [];
    original.append(source[..]);
    var calls = 0;
    let n,rejected = xlsx_ops::derive_on_open(source[..]) { bytes =>
        calls++;
        assert(bytes.len > 0);
        false
    };
    assert(n == 0 && rejected == "use.office.derived_change_rejected" && calls == 1);
    assert(original[..] == source[..]);
    var received: u8[>..] = [];
    let count,error = xlsx_ops::derive_on_open(source[..]) { bytes =>
        calls++;
        received.append(bytes);
        true
    };
    assert(error.len == 0 && calls == 2 && count == 2 && original[..] == source[..]);
    var reopened = opc::Book { .. };
    assert(opc::open(received[..],reopened));
    let sheet = opc::read(reopened,"xl/worksheets/sheet1.xml");
    assert(find(sheet,"<x:f>1+1</x:f><x:v>2</x:v>") >= 0);
    assert(find(sheet,"<x:f>C4/3</x:f><x:v>0.6666666666666666</x:v>") >= 0);
    assert(find(sheet,"<x:f>2+2</x:f><x:v>987</x:v>") >= 0);
    let again,issue = xlsx_ops::derive_on_open(received[..]) { bytes => calls++; bytes.len > 0 };
    assert(again == 0 && issue.len == 0 && calls == 2);
}

fn test_derived_host_silent_on_invalid_or_manual_import() {
    var calls = 0;
    let n,err = xlsx_ops::derive_on_open("bad") { bytes => calls++; bytes.len > 0 };
    assert(n == 0 && err.len > 0 && calls == 0);
    var book = opc::Book { .. };
    cache_test_sheet(book,"""<x:c r="C4"><x:f>1+1</x:f></x:c>""");
    for i in 3 {
        let xml = str("<workbook xmlns=\"",markup::XL_NS,"\" xmlns:r=\"",opc::R,"\">",
                      if i == 2 { "" } else { "<sheets><sheet name=\"Sheet1\" sheetId=\"1\" r:id=\"rId1\"/></sheets>" },
                      "<calcPr calcMode=\"manual\"/>",if i == 1 { "<calcPr/>" } else { "" },"</workbook>");
        assert(opc::set_part(book,"xl/workbook.xml",xml[..]));
        var input: u8[>..] = [];
        assert(opc::save_book(book,input));
        let count,error = xlsx_ops::derive_on_open(input[..]) { bytes => calls++; bytes.len > 0 };
        assert(count == 0 && calls == 0 && (error.len > 0) == (i != 0));
    }
}
