// Read-only public entry for callers that retain a shared document.
namespace ooxml;
import std;
import koffice_opc;
import .editor;

fn find_text_json(book: const opc::Book&, scope_path: const u8[:], needle: const u8[:], limit: i64,
                  out_json: u8[>..]&, match_count: i64&) -> bool {
    var snapshot = opc::Book { .. };
    opc::clone_book(book,snapshot);
    return ooxml_edit::search_document(snapshot,scope_path,needle,limit,false,out_json,match_count).len == 0;
}
