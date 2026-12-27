import std;
import koffice_opc;
import koffice_xlsx;

fn test_accounting_amounts_survive_calculation_and_reopen() {
    var blank: u8[>..] = [];
    assert(markup::create_blank_xlsx(blank));
    var book = opc::Book { .. };
    assert(opc::open(blank[..],book));
    let csv = "Amount\r\n$500\r\n\"1,250.25\"\r\n(123.45)\r\n=SUM(A2:A4)\r\n";
    let rows,ok = xlsx_ops::import_delimited(book,"/Sheet1",csv,false,0,0);
    assert(ok && rows == 5);
    let count,done = xlsx_ops::recalculate_book(book);
    assert(done && count == 1);
    var bytes: u8[>..] = [];
    assert(opc::save_book(book,bytes));
    var again = opc::Book { .. };
    assert(opc::open(bytes[..],again));
    let xml = opc::read(again,"xl/worksheets/sheet1.xml");
    assert(find(xml,"<v>500</v>") >= 0 && find(xml,"<v>1250.25</v>") >= 0 && find(xml,"<v>-123.45</v>") >= 0);
    assert(find(xml,"<f>SUM(A2:A4)</f><v>1626.8</v>") >= 0);
}

fn test_import_number_fallback_preserves_non_numbers_and_plain_spelling() {
    let raw = "0012.00E+3\t +003.0 \t($1,240.00)\t(0)\t　$12　\t1e999\t$ 3\tUSD 4\t(4\t€4\t1,2.3.4";
    var data = xlsx_ops::ImportTable { .. };
    assert(xlsx_ops::parse_import(raw,'\t',0,0,false,data) == "");
    let expected: const u8[:][11] = ["0012.00E+3","3","-1240","-0","12","1e999","$ 3","USD 4","(4","€4","1,2.3.4"];
    assert(data.fields.len == expected.len);
    for f,i in data.fields {
        assert(f.numeric == (i < 5));
        assert(data.bytes[f.start..f.end] == expected[i]);
    }
    var rejected = xlsx_ops::ImportTable { .. };
    assert(xlsx_ops::parse_import("$1e128",',',0,0,false,rejected) == "use.office.spreadsheet_number_invalid");
}

fn test_delimited_timestamp_and_workbook_epoch() {
    let t,valid = xlsx_ops::import_timestamp("2024-02-29T12:00:00Z",false);
    assert(valid && t == 45351.5);
    let next,ok = xlsx_ops::import_timestamp("2024-03-01 06:00:00.500",false);
    assert(ok && next == 45352.250005787035);
    let prior,compatible = xlsx_ops::import_timestamp("2024-03-01T06:00:00.500Z",true);
    assert(compatible && prior == next-1462.0);
    let cases: const u8[:][6] = ["2023-02-29T07:00:00","2026-04-15T24:00:00","2026-04-15T09:30:00.1Z",
        "2026-02-01T12:00:60","2026-01-01T12:00:00+08:00","2026-02-03 12:00:01."];
    for item in cases {
        let _,parsed = xlsx_ops::import_timestamp(item,false);
        assert(!parsed);
    }
}
