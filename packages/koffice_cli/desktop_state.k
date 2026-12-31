// Workspace receipts describe the native state object in --output-state and
// in the data field of --json. They do not introduce a separate command.
namespace mutation_schema;
import std;
import json;
import .mutation_schema;
import koffice_session.desktop_script;
import koffice_collab;

fn state_field(out: u8[>..]&, key: const u8[:], kind: const u8[:]) {
    comma(out);
    format(out,"\"",key,"\":");
    if kind == "ok" { out.append("""{"type":"boolean","const":true}"""); }
    else if kind == "positive" { out.append("""{"type":"integer","minimum":1}"""); }
    else if kind == "index" { out.append("""{"type":"integer","minimum":0,"description":"Zero-based index."}"""); }
    else if kind == "path" { out.append("""{"type":"string","minLength":1}"""); }
    else if kind == "theme" { values(out,"light dark"); }
    else if kind == "locale" { values(out,"zh-CN en-US"); }
    else if kind == "surface" { values(out,"document spreadsheet presentation markdown pdf"); }
    else if kind == "angle" { out.append("""{"type":"integer","enum":[0,90,180,270],"description":"Rotation in degrees of the first loaded PDF page, or 0."}"""); }
    else if kind == "pageNumber" { out.append("""{"type":"integer","minimum":1,"description":"One-based active PDF page."}"""); }
    else if kind == "result" { out.append("""{"type":"integer","minimum":0,"description":"One-based current PDF search result, or 0 when none is active."}"""); }
    else if kind == "pdfByte" { out.append("""{"type":"integer","minimum":0,"maximum":256,"description":"UTF-8 byte count or position in the active free text annotation. The placement hint is excluded."}"""); }
    else if kind == "annotation" { out.append("""{"type":"integer","minimum":0,"description":"Annotation ID being edited, or 0 when inactive."}"""); }
    else if kind == "paragraph" { out.append("""{"type":"integer","minimum":0,"description":"One-based paragraph number, or 0 when no paragraph is selected."}"""); }
    else if kind == "byte" { out.append("""{"type":"integer","minimum":0,"description":"UTF-8 byte offset within the paragraph."}"""); }
    else if kind == "styles" { out.append("""{"type":"integer","minimum":0,"maximum":15,"description":"Common selection styles. Bold 1, italic 2, underline 4, strike 8."}"""); }
    else if kind == "dialog" { out.append("""{"type":"integer","minimum":0,"maximum":7,"description":"None 0, find and replace 1, page setup 2, table 3, link 4, format cells 5, PDF organizer 6, proofing language 7."}"""); }
    else if kind == "pane" { out.append("""{"type":"integer","minimum":0,"maximum":3,"description":"None 0, outline 1, review 2, format inspector 3."}"""); }
    else if kind == "mode" { out.append("""{"type":"integer","enum":[0,1,2],"description":"Markdown view. Visual 0, source 1, split 2."}"""); }
    else if kind == "promptFocus" { values(out,"label url none"); }
    else if kind == "offset" { out.append("""{"type":"integer","minimum":-1,"description":"Offset in UTF-16 code units, or -1 when unset."}"""); }
    else if kind == "tabs" {
        out.append("""{"type":"array","description":"Open files in --open order. Use index with switch_tab or close_tab. Indexes stay stable across closes. A dirty tab needs save or explicit confirmDiscard. The final tab cannot be closed by script.","minItems":1,"items":{"type":"object","additionalProperties":false,"required":["index","path","name","surface","dirty","undoDepth","redoDepth"],"properties":{""");
        out.append(""""index":{"type":"integer","minimum":0},"path":{"type":"string","minLength":1},"name":{"type":"string","minLength":1},"surface":""");
        values(out,"document spreadsheet presentation markdown pdf");
        out.append(""","dirty":{"type":"boolean"},"undoDepth":{"type":"integer","minimum":0},"redoDepth":{"type":"integer","minimum":0}}}}""");
    } else if kind == "exports" {
        out.append("""{"type":"array","description":"Files written by the last successful PDF export, extraction or split. Empty before any export.","maxItems":2,"items":{"type":"object","additionalProperties":false,"required":["path","bytes","sha256"],"properties":{""");
        out.append(""""path":{"type":"string","minLength":1},"bytes":{"type":"integer","minimum":1},"sha256":{"type":"string","pattern":"^[0-9a-f]{64}$"}}}}""");
    } else if kind == "total" {
        out.append("""{"type":"integer","minimum":0,"description":"Sum of bytes in lastPdfExports."}""");
    } else if kind == "room" {
        out.append("""{"type":"object","description":"Present in a connected desktop room session.","additionalProperties":false,"required":["revision","online","role","actor","members","versions"],"properties":{""");
        out.append(""""revision":{"type":"integer","minimum":0},"online":{"type":"boolean"},"role":""");
        values(out,"owner edit suggest comment view");
        out.append(""","actor":{"type":"string"},"members":{"type":"string"},"versions":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["version","time","kind","actor"],"properties":{""");
        out.append(""""version":{"type":"integer","minimum":1},"time":{"type":"integer","description":"Unix time in milliseconds."},"kind":{"type":"integer"},"actor":{"type":"string"},"restoredFrom":{"type":"integer","minimum":0}},"if":{"properties":{"kind":{"const":""");
        format(out,room::RESTORE);
        out.append("""}}},"then":{"required":["restoredFrom"]},"else":{"properties":{"restoredFrom":false}}}}}}""");
    } else { scalar(out,kind); }
}

// Derive both the conditional properties and their required lists from the
// same field declarations. Inactive surfaces must not leak selection fields.
fn state_fields(out: u8[>..]&, names: const u8[:], required: u8[>..]&, rules: u8[>..]&, surface: const u8[:] = "") {
    var keys = str("[");
    var absent = str("{");
    for field in split(names,' ') {
        let p = find(field,":");
        let key = if p < 0 { field } else { field[..p] };
        let kind = if p < 0 { "uint" } else { field[p+1..] };
        state_field(out,key,kind);
        if surface.len == 0 {
            comma(required);
            json::format_string(required,key);
        } else {
            comma(keys);
            json::format_string(keys,key);
            comma(absent);
            format(absent,"\"",key,"\":false");
        }
    }
    if surface.len == 0 { return; }
    comma(rules);
    format(rules,"{\"if\":{\"properties\":{\"surface\":{\"const\":\"",surface,"\"}");
    if surface == "presentation" { rules.append(",\"deckSlides\":{\"minimum\":1}"); }
    format(rules,"}},\"then\":{\"required\":",keys[..],"]},\"else\":{\"properties\":",absent[..],"}}}");
}

fn desktop_state(out: u8[>..]&) {
    out.append("""{"type":"object","description":"Workspace state after --open with optional --script. This object is emitted directly and written to --output-state. With --json it appears under data. Tab, sheet, cell and slide indexes start at zero. PDF page numbers start at one.","additionalProperties":false,"properties":{""");
    var required = str("[");
    var rules = str("""[{"if":{"properties":{"lastPdfExportBytes":{"const":0}}},"then":{"properties":{"lastPdfExports":{"maxItems":0}}},"else":{"properties":{"lastPdfExports":{"minItems":1}}}}""");
    state_fields(out,"ok:ok activeTab:index tabCount:positive tabs:tabs eventsProcessed theme:theme locale:locale lastPdfExportBytes:total lastPdfExports:exports",required,rules);
    state_fields(out,"surface:surface path:path dirty:boolean contentGen savedGen undoDepth redoDepth saveCount zoomPct:positive dialog:dialog pane:pane reducedMotion:boolean lastTransitionMs transitionActive:boolean",required,rules);
    state_fields(out,"comments replies resolvedComments docBlocks deckSlides mdBytes pdfPages pdfAnnotations pdfRotation0:angle",required,rules);
    state_fields(out,"paragraph:paragraph caretByte:byte anchorByte:byte formatSpans selectionFormats:styles proofingOwner",required,rules,"document");
    state_fields(out,"sheetCount:positive activeSheet:index activeRow:rowIndex activeCol:columnIndex rangeRow:rowIndex rangeCol:columnIndex formatFocus:boolean",required,rules,"spreadsheet");
    state_fields(out,"activeSlide:index noteBytes firstVisibleSlide:index notesFocused:boolean slideView:desktopSlideView slideClipboard:boolean",required,rules,"presentation");
    state_fields(out,"mdMode:mode mdAnchor:offset mdHead:offset mdPromptOpen:boolean mdInvalid:boolean mdPromptAddEnabled:boolean mdPromptFocus:promptFocus mdEditorFocused:boolean mdInvoker mdPromptCancelled:boolean",required,rules,"markdown");
    state_fields(out,"pdfPage:pageNumber pdfReadOnly:boolean pdfEditing:annotation pdfSearchFocused:boolean pdfResult:result pdfMatches pdfQueryBytes pdfOrganizer:boolean pdfConfirmDelete:boolean",required,rules,"pdf");
    state_field(out,"pdfTextBytes","pdfByte");
    state_field(out,"pdfAnchorByte","pdfByte");
    state_field(out,"pdfCaretByte","pdfByte");
    rules.append(""",{"if":{"required":["pdfEditing"],"properties":{"pdfEditing":{"minimum":1}}},"then":{"required":["pdfTextBytes","pdfAnchorByte","pdfCaretByte"]},"else":{"properties":{"pdfTextBytes":false,"pdfAnchorByte":false,"pdfCaretByte":false}}}""");
    state_field(out,"room","room");
    state_field(out,"headingLevel","headingLevel");
    state_field(out,"proofingFocus","uint");
    state_field(out,"proofingExpanded","boolean");
    rules.append(""",{"if":{"properties":{"dialog":{"const":7}}},"then":{"required":["proofingFocus","proofingExpanded"],"properties":{"surface":{"const":"document"},"paragraph":{"minimum":1},"room":false}},"else":{"properties":{"proofingFocus":false,"proofingExpanded":false}}}""");
    rules.append(""",{"if":{"required":["headingLevel"]},"then":{"properties":{"surface":{"const":"document"},"paragraph":{"minimum":1},"room":false}}}""");
    format(out,"},\"required\":",required[..],"],\"allOf\":",rules[..],"]}");
}

fn desktop_error(out: u8[>..]&) {
    out.append("""{"type":"object","description":"Full --json response for a script validation or execution failure. Earlier actions can have persistent effects during execution.","additionalProperties":false,"required":["schemaVersion","ok","error"],"properties":{""");
    out.append(""""schemaVersion":{"type":"integer","const":1},"ok":{"type":"boolean","const":false},"error":{"type":"object","additionalProperties":false,"required":["code","message","details"],"properties":{""");
    out.append(""""code":{"type":"string","const":"use.office.script_failed"},"message":{"type":"string"},"details":{"type":"object","additionalProperties":false,"required":["phase","reason"],"properties":{""");
    out.append(""""phase":{"type":"string","enum":["validation","execution"]},"reason":{"type":"string","minLength":1,"description":"Machine-readable failure token."},"stepIndex":{"type":"integer","description":"Zero-based index in the script. Omitted for file-level syntax errors.","minimum":0,"maximum":""");
    format(out,desktop_script::MAX_STEPS);
    out.append("""}},"if":{"properties":{"phase":{"const":"execution"}}},"then":{"required":["stepIndex"]}}}}}}""");
}
