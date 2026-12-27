namespace office_cli;
import std;
import os;
import path;
import json;
import koffice_docx;
import koffice_opc;
import koffice_raster;

// Resolve only the executable's shipped assets or a source checkout's target/bin layout.
fn bundled_font_directory(dir: u8[>..]&) -> bool {
    var raw: u8[>..] = [];
    var base: u8[>..] = [];
    dir.clear();
    if !resource_dir(raw) { return false; }
    path::clean(raw[..],base);
    path::join(base[..],"assets/fonts",dir);
    if stat_kind(dir[..],false) == 0 && path::base(base[..]) == "bin" {
        dir.clear();
        path::join(base[..],"../assets/fonts",dir);
        if stat_kind(dir[..],false) == 0 && path::base(path::dir(base[..])) == "target" {
            dir.clear();
            path::join(base[..],"../../assets/fonts",dir);
        }
    }
    return true;
}

fn load_preview_fonts(c: raster::Canvas&) -> bool {
    var dir: u8[>..] = [];
    if !bundled_font_directory(dir) { return false; }
    let names: const u8[:][5] = ["noto-sans-regular.ttf","noto-naskh-arabic-regular.ttf",
                                "noto-sans-hebrew-regular.ttf","noto-sans-hans-regular.otf","noto-emoji-regular.ttf"];
    var file: u8[>..] = [];
    var bytes: u8[>..] = [];
    for name in names {
        file.clear();
        bytes.clear();
        path::join(dir[..],name,file);
        if stat_kind(file[..],false) != 1 || stat_size(file[..],false) > 16777216 ||
           !read_file(file[..],bytes) { return false; }
        if name == "noto-emoji-regular.ttf" {
            if !raster::add_emoji_font(c,bytes[..]) { return false; }
        } else if !raster::add_fallback_font(c,bytes[..]) { return false; }
    }
    return true;
}

fn capture_preview(book: const opc::Book&, output: const u8[:], timeout: i64, as_json: bool) -> i64 {
    var result: u8[>..] = [];
    var message: u8[>..] = [];
    let error = capture_preview_data(book,output,timeout,result,message);
    if error.len > 0 { return emit_err(as_json,error,message[..]); }
    let data = str("{\"view\":\"screenshot\",\"result\":",result[..],"}");
    emit_ok(as_json,str("Wrote semantic Office preview to '",output,"'."),data[..]);
    return 0;
}

fn capture_preview_data(book: const opc::Book&, output: const u8[:], timeout: i64,
                        data: u8[>..]&, reason: u8[>..]&) -> const u8[:] {
    let start = clock_ns();
    let deadline = start + timeout*1000000;
    var html: u8[>..] = [];
    var meta: u8[>..] = [];
    let error = ooxml::render_document(book,"html",output,html,meta);
    if clock_ns() >= deadline { reason.append("Preview timed out. Increase --timeout-ms."); return office_preview::TIMEOUT; }
    if error.len > 0 { reason.append("Cannot generate a semantic preview for this document"); return error; }
    var canvas = raster::Canvas { .. };
    if !load_preview_fonts(canvas) {
        reason.append("Install the bundled Noto font files under assets/fonts"); return office_preview::FONT_INVALID;
    }
    var png: u8[>..] = [];
    let status = office_preview::encode_html(html[..],canvas,deadline,png);
    if status.len > 0 {
        let message = if status == office_preview::TOO_LARGE { "Preview exceeds a single PNG. Use view html for long documents." }
                      else if status == office_preview::TIMEOUT { "Preview timed out. Increase --timeout-ms." }
                      else { "Cannot rasterize this document with the installed fonts" };
        reason.append(message); return status;
    }
    let elapsed = (clock_ns()-start)/1000000;
    if stat_kind(output,false) != 0 {
        reason.append("Choose a new PNG output path"); return "use.office.screenshot_output_exists";
    }
    if !write_file_atomic(output,png[..]) {
        reason.append("Cannot save PNG preview"); return "use.office.screenshot_output_failed";
    }
    format(data,"{\"kind\":\"",opc::kind_name(opc::detect_kind(book)),"\",\"outputPath\":");
    json::format_string(data,output);
    format(data,",\"mediaType\":\"image/png\",\"widthPx\":",canvas.width,",\"heightPx\":",canvas.height,
           ",\"byteLength\":",png.len,",\"sha256\":\"",sha256_hex(png[..])[..],"\",\"sourceHtmlSha256\":\"",
           sha256_hex(html[..])[..],"\",\"rendererElapsedMs\":",elapsed,"}");
    return "";
}
