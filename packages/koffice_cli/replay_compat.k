// Earlier KOffice v1 artifacts used the original table, slide and cache
// writers. Try those bytes only after a fully validated replay on a KOffice
// blank. Both the input and the result must retain their declared digests.
namespace office_batch;
import std;
import json;
import koffice_opc;
import koffice_docx;
import koffice_xlsx;
import koffice_pptx;
import .batch;

fn restore_v1(book: opc::Book&, ops: json::Node?, base: const u8[:], expected: const u8[:]) -> bool {
    guard ops else { return false; }
    if native_template::matches(book) { return false; }
    let kind = opc::detect_kind(book);
    var candidate = opc::Book { .. };
    if !office_dump::blank(kind,candidate) || office_dump::fingerprint(candidate)[..] != base { return false; }
    // Older K templates used unconditional xml:space and unsorted cfRule attributes.
    // Only try that writer for affected plans whose current digest did not match.
    var classic = false;
    json::each(ops) { op =>
        let cmd = office_dump::string(op,"operation");
        if cmd == "add-paragraph" || cmd == "add-conditional-format" { classic = true; }
    }
    if classic {
        var prior = opc::Book { .. };
        opc::clone_book(candidate,prior);
        var result = Result { .. };
        if apply(prior,ops,0,result,false,true,false).len == 0 && office_dump::fingerprint(prior)[..] == expected {
            opc::clone_book(prior,book);
            return true;
        }
    }
    var receipts = Receipts { .. };
    var path: u8[>..] = [];
    var node: u8[>..] = [];
    json::each(ops) { op =>
        path.clear();
        let cmd = office_dump::string(op,"operation");
        let parent = office_dump::string(op,"parent");
        if kind == opc::KIND_WORD {
            if parent != "/body" { return false; }
            if cmd == "add-table" {
                if !ooxml_rich::replay_v1_table(candidate,office_dump::number(op,"rows"),office_dump::number(op,"columns")) { return false; }
            } else if cmd != "add-paragraph" || step(candidate,kind,op,cmd,false,path,receipts,false).len > 0 { return false; }
        } else if kind == opc::KIND_PRESENTATION {
            if cmd == "add-slide" {
                if parent != "/" { return false; }
                let title = office_dump::string(op,"title");
                // Only sequential appends to the original blank can use the
                // old dense slide numbering. No page removal is admitted here.
                if title.len == 0 {
                    if !ooxml_edit::add_slide(candidate,path,node) { return false; }
                } else if !slide_save::apply(candidate,true,0,title) { return false; }
            } else if (cmd != "add-table" && cmd != "set-text" && cmd != "set-table-column-width") ||
                      step(candidate,kind,op,cmd,false,path,receipts,false).len > 0 { return false; }
        } else if cmd == "recalculate-spreadsheet-formulas" {
            let _,ok = xlsx_ops::recalculate_book(candidate);
            if !ok { return false; }
        } else {
            if cmd != "set-cell-value" && cmd != "merge-cells" && cmd != "rename-worksheet" &&
               cmd != "add-spreadsheet-table" && cmd != "add-spreadsheet-auto-filter" &&
               cmd != "add-data-validation" && cmd != "add-conditional-format" && cmd != "add-named-range" { return false; }
            if step(candidate,kind,op,cmd,false,path,receipts,false).len > 0 { return false; }
        }
        opc::compact(candidate);
    }
    if kind == opc::KIND_SPREADSHEET && !xlsx_ops::replay_v1_flags(candidate) { return false; }
    if office_dump::fingerprint(candidate)[..] != expected { return false; }
    opc::clone_book(candidate,book);
    return true;
}
