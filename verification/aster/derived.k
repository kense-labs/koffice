// Exercise the embedding API before the desktop save or any disk round trip.
import std;
import koffice_opc;
import koffice_docx;
import koffice_formula;
import koffice_xlsx;

fn main() {
    let argv = args();
    assert(argv.len == 3);
    var input: u8[>..] = [];
    assert(read_file(argv[1],input));
    var received: u8[>..] = [];
    var calls = 0;
    let count,error = xlsx_ops::derive_on_open(input[..]) { snapshot =>
        calls++;
        received.append(snapshot);
        true
    };
    assert(error.len == 0 && count > 0 && calls == 1);
    assert(write_file_atomic(argv[2],received[..]));
}
