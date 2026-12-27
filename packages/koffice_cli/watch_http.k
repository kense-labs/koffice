namespace office_cli;
import std;
import net;
import http.server;
import url;

const WATCH_PAGE: const u8[:] = """
<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>KOffice live preview</title>
<style>
body{margin:0;font:15px system-ui,sans-serif;background:#f1f4f5;color:#192f3b;display:grid;grid-template-rows:auto 1fr;height:100dvh}
header{background:#fff;border-bottom:1px solid #dce4e8;padding:14px 4%;display:flex;align-items:center;gap:1em;justify-content:space-between}
strong{color:#174c63}output{font-size:14px}output.warn{color:#9f400e}
iframe{border:0;width:100%;height:100%}
</style></head><body>
<header><strong>KOffice live preview</strong><output>Connecting…</output></header>
<iframe sandbox title="Document preview" referrerpolicy="no-referrer"></iframe>
<script src="/watch.js" defer></script></body></html>
""";

const WATCH_JS: const u8[:] = """
'use strict';
history.replaceState(null,'','/');
const label = document.querySelector('output');
const frame = document.querySelector('iframe');
const updates = new EventSource('/events');
let revision = 0;
function update(event) {
  const state = JSON.parse(event.data);
  if (state.version !== revision) {
    revision = state.version;
    frame.src = '/preview?version=' + revision;
  }
  label.className = state.healthy ? '' : 'warn';
  label.textContent = state.healthy ? 'Revision ' + revision : state.error.message;
}
updates.addEventListener('snapshot', update);
updates.addEventListener('render-error', update);
updates.onerror = () => { label.textContent = 'Reconnecting…'; };
""";

fn watch_authorized(req: const http_server::Request&, address: const u8[:], token: const u8[:]) -> bool {
    var host = false;
    var authorized = false;
    for h in req.headers {
        let key = req.hdr_buf[h.name_start..h.name_start+h.name_len];
        let value = req.hdr_buf[h.val_start..h.val_start+h.val_len];
        if http_server::eq_ci(key,"host") {
            if host || (value != address && !(address == "127.0.0.1:80" && value == "127.0.0.1")) { return false; }
            host = true;
        }
        if http_server::eq_ci(key,"cookie") {
            for pair in split(value,';') {
                let item = trim(pair);
                let prefix = "aster-office-watch=";
                if starts_with(item,prefix) && ct_eq(item[prefix.len..],token) { authorized = true; }
            }
        }
    }
    if !host || authorized { return host && authorized; }
    var value: u8[>..] = [];
    for pair in split(req.query[..],'&') {
        value.clear();
        if url::query_get(pair,"token",value) && ct_eq(value[..],token) { return true; }
    }
    return false;
}

fn watch_reply(fd: i64, status: const u8[:], mime: const u8[:], body: const u8[:], head: bool,
               token: const u8[:] = "", stream: bool = false) -> bool {
    var header: u8[>..] = [];
    format(header,"HTTP/1.1 ",status,"\r\nContent-Type: ",mime,"\r\nConnection: close\r\n",
        "Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\n",
        "Cross-Origin-Opener-Policy: same-origin\r\nCross-Origin-Resource-Policy: same-origin\r\n",
        "Permissions-Policy: camera=(), microphone=(), geolocation=()\r\nX-Frame-Options: SAMEORIGIN\r\n");
    if token.len > 0 {
        format(header,"Set-Cookie: aster-office-watch=",token,"; HttpOnly; SameSite=Strict; Path=/\r\n",
            "Content-Security-Policy: default-src 'none'; frame-src 'self'; script-src 'self'; style-src 'unsafe-inline'; ",
            "connect-src 'self'; img-src 'self' data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'\r\n");
    }
    if !stream { format(header,"Content-Length: ",body.len,"\r\n"); }
    header.append("\r\n");
    return net::write_all(fd,header[..]) && (head || net::write_all(fd,body));
}

// Only successful SSE handshakes transfer the connection to the event loop.
fn watch_request(fd: i64, address: const u8[:], token: const u8[:], preview: const WatchPreview&,
                 available: bool, stop: i64) -> bool {
    let deadline = min(stop,clock_ns()/1000000+250);
    if !net::set_timeout(fd,250,250) { return false; }
    var raw: u8[>..] = [];
    var req = http_server::Request { .. };
    while true {
        let remaining = deadline-clock_ns()/1000000;
        if remaining <= 0 || raw.len >= 16384 || net::poll_read(fd,remaining as! i32) <= 0 { return false; }
        if net::read(fd,raw,min(4096,16384-raw.len)) <= 0 { return false; }
        let parsed = http_server::parse_request(raw[..],req,16384,0);
        if parsed < 0 { return false; }
        if parsed == 1 { break; }
    }
    let route = req.path[..];
    let head = req.method[..] == "HEAD";
    let text = "text/plain; charset=utf-8";
    let html = "text/html; charset=utf-8";
    if !watch_authorized(req,address,token) {
        let _ = watch_reply(fd,"404 Not Found",text,"Not Found",head);
    } else if !head && req.method[..] != "GET" {
        let _ = watch_reply(fd,"405 Method Not Allowed",text,"Method Not Allowed",false);
    } else if route == "/" {
        let _ = watch_reply(fd,"200 OK",html,WATCH_PAGE,head,token);
    } else if route == "/watch.js" {
        let _ = watch_reply(fd,"200 OK","text/javascript; charset=utf-8",WATCH_JS,head);
    } else if route == "/preview" {
        let _ = watch_reply(fd,"200 OK",html,preview.html[..],head);
    } else if route == "/status" {
        let _ = watch_reply(fd,"200 OK","application/json",preview.status[..],head);
    } else if route == "/events" {
        if available {
            return watch_reply(fd,"200 OK","text/event-stream",preview.event[..],head,"",true) && !head;
        }
        let _ = watch_reply(fd,"503 Service Unavailable",text,"Service Unavailable",head);
    } else {
        let _ = watch_reply(fd,"404 Not Found",text,"Not Found",head);
    }
    return false;
}
