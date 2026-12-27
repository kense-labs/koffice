// Stable text and import receipts shared by direct CLI and batch results.
namespace office_receipt;
import std;
import koffice_docx;
import koffice_xlsx;

fn text_receipt(out: u8[>..]&, target: const u8[:], pattern: bool, changes: const office_text::Changes&, parts: const u8[:]) {
    let matches = if changes.occurrence > 0 { 1 } else { changes.found };
    out.push('{');
    office_dump::field(out,"path",target);
    office_dump::field(out,"mode",if pattern { "regex" } else { "literal" });
    format(out,",\"matchCount\":",matches,",\"changed\":",parts.len > 0,",\"changedParts\":[",parts,"]");
    if changes.occurrence > 0 { format(out,",\"occurrence\":",changes.occurrence); }
    out.push('}');
}

fn import_receipt(sheet: const u8[:], r: i64, c: i64, tsv: bool, header: bool, rows: i64, cols: i64,
                  area: const u8[:], data: u8[>..]&) {
    var first: u8[>..] = [];
    xlsx_ops::make_a1(r,c,first);
    let changed = rows > 0;
    data.push('{');
    office_dump::field(data,"path",str(sheet,if changed { "/" } else { "" },area)[..]);
    office_dump::field(data,"sheet",sheet);
    format(data,",\"startCell\":\"",first[..],"\",\"header\":",header,",\"rowCount\":",rows,",\"columnCount\":",cols,
                ",\"changed\":",changed,",\"format\":\"",if tsv { "tsv" } else { "csv" },"\"");
    if changed { office_dump::field(data,"range",area); }
    if header && changed {
        office_dump::field(data,"filterPath",str(sheet,"/autofilter")[..]);
        office_dump::field(data,"freezePath",str(sheet,"/freeze")[..]);
    }
    data.push('}');
}
