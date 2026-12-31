// Shared by desktop execution and command discovery. A script can save files,
// so every action must have a valid shape before the first one is dispatched.
namespace desktop_script;
import std;
import json;
import koffice_collab;
import koffice_docx;

const MAX_STEPS: i64 = 100000;

struct Step {
    action: u8[..32] = "",
    event: u8[..24] = "",
    required: u8[..96] = "",
    optional: u8[..128] = "",
}

fn add(steps: Step[>..]&, action: const u8[:], required: const u8[:] = "", optional: const u8[:] = "",
       event: const u8[:] = "") {
    var step = Step { .. };
    step.action.append(action);
    step.event.append(event);
    step.required.append(required);
    step.optional.append(optional);
    steps.push(step);
}

fn describe(steps: Step[>..]&) {
    steps.clear();
    add(steps,"switch_tab","index:uint32");
    add(steps,"close_tab","index:uint32","confirmDiscard:boolean");
    add(steps,"toggle_theme");
    add(steps,"set_locale","locale:desktopLocale");
    add(steps,"sync");
    add(steps,"restore_version","version:uint32","operationId:desktopToken");
    add(steps,"select_markdown","start:uint32","end:uint32");
    add(steps,"markdown_command","command","argument label operationId:desktopToken");
    add(steps,"select_text","paragraph:paragraphNumber start:uint32","end:uint32");
    add(steps,"set_heading","level:headingLevel");
    add(steps,"set_proofing_language","language:desktopProofingLanguage");
    add(steps,"format_text","style:desktopStyle","enabled:boolean operationId:desktopToken");
    add(steps,"replace_all","find replace","operationId:desktopToken");
    add(steps,"decide_revision","id:uint32 accept:boolean");
    add(steps,"add_comment","text","author:desktopToken paragraph:paragraphNumber operationId:desktopToken");
    add(steps,"reply_comment","id:uint32 text","author:desktopToken operationId:desktopToken");
    add(steps,"resolve_comment","id:uint32","author:desktopToken resolved:boolean operationId:desktopToken");
    add(steps,"ime_start");
    add(steps,"ime_update");
    add(steps,"ime_cancel");
    add(steps,"ime_commit","text","operationId:desktopToken");
    add(steps,"type_text","text","operationId:desktopToken");
    add(steps,"shortcut","key:desktopKey","mods:shortcutMods operationId:desktopToken");
    add(steps,"recover_copy","path");
    add(steps,"save");
    add(steps,"dismiss_escape");
    add(steps,"switch_sheet","name","index:uint32");
    add(steps,"switch_sheet","index:uint32");
    let cell = "row:rowIndex col:columnIndex sheetName sheetIndex:uint32";
    let write = "row:rowIndex col:columnIndex sheetName sheetIndex:uint32 operationId:desktopToken";
    for field in ["text","formula","number"] { add(steps,"set_cell",field,write); }
    add(steps,"select_cell","",cell);
    add(steps,"select_range","rows:rangeExtent cols:rangeExtent",cell);
    add(steps,"fill_range","rows:rangeExtent cols:rangeExtent text",write);
    add(steps,"pivot_range","row:rowIndex col:columnIndex aggregate");
    add(steps,"paste_range","text",write);
    add(steps,"select_slide","","index:uint32");
    add(steps,"set_master_background","color","index:uint32");
    add(steps,"set_theme_accent","color","index:uint32");
    add(steps,"set_transition","effect","index:uint32 advanceMs:uint32");
    add(steps,"set_notes","text","index:uint32 operationId:desktopToken");
    add(steps,"duplicate_slide");
    add(steps,"copy_slide");
    add(steps,"set_slide_view","mode:desktopSlideView");
    add(steps,"cut_slide");
    add(steps,"paste_slide");
    add(steps,"delete_slide");
    add(steps,"move_slide","index:uint32");
    add(steps,"add_slide","","text operationId:desktopToken");
    add(steps,"select_pdf_page","index:pdfPageIndex");
    add(steps,"reorder_pdf_pages","pageOrder:pdfPageIndexes");
    add(steps,"delete_pdf_pages","pageIndexes:pdfPageIndexes");
    add(steps,"rotate_pdf_pages","pageIndexes:pdfPageIndexes degrees:quarterTurn");
    add(steps,"extract_pdf_pages","pageIndexes:pdfPageIndexes");
    add(steps,"insert_blank_page");
    add(steps,"extract_pdf_page");
    add(steps,"split_pdf_after_page");
    add(steps,"merge_pdf","path");
    add(steps,"rotate_pdf","","delta:int32 operationId:desktopToken");
    add(steps,"open_dialog","","kind:dialogKind");
    add(steps,"open_pane","","pane:paneKind");
    add(steps,"open_context_menu","","x:int32 y:int32");
    add(steps,"export_pdf","output");
    for event in ["move","click","mousedown","mouseup","right_click","resize"] {
        add(steps,"input","x:int32 y:int32","mods:uint8",event);
    }
    add(steps,"input","deltaY:int32","x:int32 y:int32 mods:uint8","wheel");
    add(steps,"input","key:desktopKey","mods:keyMods","key");
    for event in ["text","ime_preedit","ime_commit"] { add(steps,"input","text:desktopText","mods:uint8",event); }
    add(steps,"input","","mods:uint8","ime_cancel");
}

// These script fields have narrower domains than their wire integer types.
// Use the same bounds for validation and CLI discovery.
fn limits(kind: const u8[:]) -> i64,i64,bool {
    if kind == "paragraphNumber" { return 1,4294967295,true; }
    if kind == "dialogKind" { return 1,6,true; }
    if kind == "paneKind" { return 1,3,true; }
    if kind == "rangeExtent" { return 1,1024,true; }
    if kind == "keyMods" { return 0,15,true; }
    if kind == "shortcutMods" { return 0,7,true; }
    return 0,0,false;
}

fn field_value(value: json::Node&, kind: const u8[:]) -> bool {
    if kind == "pdfPageIndexes" {
        match value.val {
            Arr a => { if a.count == 0 || a.count > 4096 { return false; } },
            _ => { return false; },
        }
        var used: bool[4096] = [false;4096];
        json::each(value) { item =>
            let page,ok = json::as_i64(item);
            if !ok || page < 0 || page >= 4096 || used[page] { return false; }
            used[page] = true;
        }
        return true;
    }
    if kind == "boolean" { let _,ok = json::as_bool(value); return ok; }
    if kind == "string" || starts_with(kind,"desktop") {
        let text,ok = json::as_string(value);
        if !ok { return false; }
        if kind == "desktopProofingLanguage" {
            var patch = docx_format::RunPatch { .. };
            return docx_format::set_language(patch,text);
        }
        if kind == "desktopToken" { return room::valid_string(text,1,64); }
        if kind == "desktopKey" { return text.len > 0 && text.len <= 32; }
        if kind == "desktopText" { return text.len <= 256; }
        if kind == "desktopLocale" { return text == "en" || text == "zh" || text == "en-US" || text == "zh-CN"; }
        if kind == "desktopSlideView" { return text == "normal" || text == "sorter" || text == "presenter" || text == "slideshow"; }
        if kind == "desktopStyle" { return text == "bold" || text == "italic" || text == "underline" || text == "strike"; }
        return kind == "string";
    }
    let number,ok = json::as_i64(value);
    if !ok { return false; }
    if kind == "int32" { return number >= -2147483648 && number <= 2147483647; }
    let low,high,bounded = limits(kind);
    if bounded { return number >= low && number <= high; }
    if number < 0 { return false; }
    if kind == "headingLevel" { return number <= 3; }
    if kind == "rowIndex" { return number < 1048576; }
    if kind == "columnIndex" { return number < 16384; }
    if kind == "quarterTurn" { return number == 90 || number == 180 || number == 270; }
    if kind == "pdfPageIndex" { return number < 4096; }
    if kind == "uint8" { return number <= 255; }
    return kind == "uint32" && number <= 4294967295;
}

fn fields(step: json::Node&, names: const u8[:], required: bool, seen: i64&) -> bool {
    for field in split(names,' ') {
        if field.len == 0 { continue; }
        let colon = find(field,":");
        let name = if colon < 0 { field } else { field[..colon] };
        let kind = if colon < 0 { "string" } else { field[colon+1..] };
        let value = json::member(step,name);
        if value {
            if !field_value(value,kind) { return false; }
            seen++;
        } else if required { return false; }
    }
    return true;
}

fn valid(step: json::Node&, choices: const Step[:]) -> bool {
    var count = 0;
    match step.val {
        Obj fields => { count = fields.count; },
        _ => { return false; },
    }
    let action,ok = json::as_string(json::member(step,"action"));
    if !ok { return false; }
    let event,_ = json::as_string(json::member(step,"type"));
    for choice in choices {
        if action != choice.action[..] || event != choice.event[..] { continue; }
        var seen = if choice.event.len > 0 { 2 } else { 1 };
        // Count each declared field once. Extra and duplicate keys both leave
        // more object members than the number matched here.
        if fields(step,choice.required[..],true,seen) && fields(step,choice.optional[..],false,seen) &&
           seen == count {
            return true;
        }
    }
    return false;
}

// Both dimensions have passed rangeExtent validation (1..1024).
fn range_area_ok(cells: i64) -> bool
    ensures bounded_area: !result || (cells > 0 && cells <= 1024)
    ensures legal_area: cells < 1 || cells > 1024 || result
{
    return cells >= 1 && cells <= 1024;
}
