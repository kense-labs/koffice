// Loopback development adapter. PostgreSQL must authenticate using SCRAM.
// All variable fields travel in a Bind frame, including the JSON payload.
namespace ko_ledger;
import std;
import os;
import net.pg;

const SUCCESS: i64 = 0;
const REJECTED: i64 = -1;
const UNAVAILABLE: i64 = -2;
const COMMIT_UNKNOWN: i64 = -3;

fn connect(client: pg::Client&, port: i32, login: const u8[:], password: const u8[:]) -> bool {
    if login.len == 0 || login.len > 63 || password.len == 0 || password.len > 256 { return false; }
    var entropy: u8[24] = [0;24];
    if !random_bytes(entropy[..]) { return false; }
    var nonce: u8[>..] = [];
    let hex = "0123456789abcdef";
    for byte in entropy {
        nonce.push(hex[byte >> 4]);
        nonce.push(hex[byte & 15]);
    }
    return pg::connect_scram(client,"127.0.0.1",port,login,password,"postgres",nonce[..],5000);
}

fn disconnect(client: pg::Client&) { pg::close(client); }

// Return the scalar in PostgreSQL text format (JSON number, object or null).
// A receipt of null is inconclusive. Never report a write as committed until
// the server has acknowledged COMMIT and returned to idle.
fn submit(client: pg::Client&, tenant: const u8[:], document: const u8[:], actor: const u8[:],
          op: const u8[:], action: const u8[:], payload: const u8[:], result: u8[>..]&) -> i64 {
    result.clear();
    if !pg::is_connected(client) || client.tx_status != 'I' { return UNAVAILABLE; }
    if payload.len > 16384 || payload.len == 0 { return REJECTED; }
    let params: const u8[:][6] = [tenant,document,actor,op,action,payload];
    var rows = pg::ResultRows { .. };
    client.last_err_code.clear();
    client.last_err_msg.clear();
    if !pg::query_simple(client,"BEGIN",rows) || client.tx_status != 'T' {
        disconnect(client);
        return UNAVAILABLE;
    }
    let sql = "SELECT koffice.submit($1,$2,$3,$4,$5,$6::jsonb)";
    if !pg::exec_prepared(client,"",sql,params[..],rows) {
        if client.tx_status == 'E' && pg::query_simple(client,"ROLLBACK",rows) && client.tx_status == 'I' {
            return REJECTED;
        }
        disconnect(client);
        return UNAVAILABLE;
    }
    var value: u8[>..] = [];
    var missing = false;
    if client.tx_status != 'T' || pg::rows_count(rows) != 1 ||
        !pg::row_field(rows,0,0,missing,value) || missing || value.len == 0 {
        disconnect(client);
        return UNAVAILABLE;
    }
    if !pg::query_simple(client,"COMMIT",rows) || client.tx_status != 'I' {
        disconnect(client);
        return COMMIT_UNKNOWN;
    }
    result.append(value[..]);
    return SUCCESS;
}

fn lookup(client: pg::Client&, tenant: const u8[:], document: const u8[:], actor: const u8[:],
          key: const u8[:], query: const u8[:], result: u8[>..]&) -> i64 {
    result.clear();
    if !pg::is_connected(client) || client.tx_status != 'I' { return UNAVAILABLE; }
    if query != "receipt" && query != "read_review" && query != "read_version" { return REJECTED; }
    let sql = if query == "receipt" { "SELECT koffice.receipt($1,$2,$3,$4)" }
        else if query == "read_review" { "SELECT koffice.read_review($1,$2,$3,$4)" }
        else { "SELECT koffice.read_version($1,$2,$3,$4::boolean)" };
    let params: const u8[:][4] = [tenant,document,actor,key];
    var rows = pg::ResultRows { .. };
    var missing = false;
    if !pg::exec_prepared(client,"",sql,params[..],rows) || client.tx_status != 'I' ||
        pg::rows_count(rows) != 1 || !pg::row_field(rows,0,0,missing,result) {
        disconnect(client);
        return UNAVAILABLE;
    }
    if missing { result.append("null"); }
    return SUCCESS;
}
