// Shared JSON Schema for native version-1 batch files and MCP arguments.
// A schema containing references must place definitions at its own root.
namespace mutation_schema;
import std;
import json;
import .mutation_validation;
import koffice_session.desktop_script;

const MATCH_MODES: const u8[:] = "literal regex";

fn describe(mcp: bool, out: u8[>..]&) {
    out.push('{');
    array_fields(out);
    definitions(mcp,out);
    out.push('}');
}

fn describe_file(out: u8[>..]&) {
    out.append("""{"type":"object","additionalProperties":false,"required":["schemaVersion","mutations"],"properties":{"schemaVersion":{"type":"integer","const":1},"mutations":{""");
    array_fields(out);
    out.append("}}");
    definitions(false,out);
    out.push('}');
}

fn replica(out: u8[>..]&) {
    out.append("""{"type":"object","oneOf":[""");
    variant(out,"type","markdown-replace","expectedMarkdown markdown");
    variant(out,"type","markdown-splice","indexUtf16:uint32 deleteUtf16:uint32 expectedSlice insert");
    variant(out,"type","markdown-replace-text","search replacement expectedMatches:matches",
            "occurrence:matches indexUtf16:uint32");
    variant(out,"type","document-insert-paragraph","anchorParagraphId position:blockSide paragraphId textId text");
    variant(out,"type","document-delete-paragraph document-delete-list-item","paragraphId expectedTextId expectedText");
    variant(out,"type","document-insert-list-item","anchorParagraphId expectedTextId position:blockSide paragraphId textId text");
    variant(out,"type","document-insert-section",
            "anchorSectionId expectedParagraphId expectedTextId position:blockSide sectionId paragraphId textId text");
    variant(out,"type","document-delete-section","sectionId paragraphId expectedTextId expectedText");
    variant(out,"type","document-insert-table-row",
            "anchorRowId expectedRowTextId position:blockSide rowId rowTextId paragraphId textId text");
    variant(out,"type","document-delete-table-row","rowId expectedRowTextId paragraphId expectedTextId expectedText");
    variant(out,"type","document-comment-create",
            "commentId paragraphId expectedTextId startUtf16:uint32 endUtf16:uint32 expectedText author createdAt text");
    variant(out,"type","document-comment-reply","commentId replyId author createdAt text");
    variant(out,"type","document-comment-set-resolved","commentId resolved:boolean");
    variant(out,"type","document-comment-delete","commentId","replyId:nullableString");
    variant(out,"type","document-suggestion-create",
            "paragraphId expectedTextId startUtf16:uint32 endUtf16:uint32 expectedText replacement author createdAt",
            "insertionId:nullableString deletionId:nullableString");
    variant(out,"type","document-suggestion-decide","suggestions:reviewChanges decision:reviewDecision decidedBy decidedAt");
    variant(out,"type","document-set-page-color","pageColor");
    variant(out,"type","document-set-track-changes","trackChanges:boolean");
    variant(out,"type","document-clear-page-color document-clear-track-changes","");
    variant(out,"type","document-splice","paragraphId textId indexUtf16:uint32 deleteUtf16:uint32 expectedSlice insert");
    variant(out,"type","document-replace-text","search replacement expectedMatches:matches",
            "occurrence:matches paragraphId textId indexUtf16:uint32");
    variant(out,"type","document-replace-paragraph","paragraphId expectedTextId expectedText replacement");
    variant(out,"type","spreadsheet-insert-rows spreadsheet-delete-rows","sheetId at:rowIndex count:axisCount");
    variant(out,"type","spreadsheet-insert-columns spreadsheet-delete-columns","sheetId at:columnIndex count:axisCount");
    variant(out,"type","spreadsheet-sort-rows",
            "sheetId row:rowIndex column:columnIndex rowCount:axisCount columnCount:sortWidth sourceRows:sortOrder expectedCells:sortValues");
    variant(out,"type","spreadsheet-create-table","sheetId table:object");
    variant(out,"type","spreadsheet-update-table","sheetId tableId expectedTable:object nextTable:object");
    variant(out,"type","spreadsheet-delete-table","sheetId tableId expectedTable:object");
    variant(out,"type","spreadsheet-set-cell","sheetId row:rowIndex column:columnIndex nextCell:cellValue","expectedCell:optionalCell");
    variant(out,"type","spreadsheet-delete-cell","sheetId row:rowIndex column:columnIndex expectedCell:cellValue");
    variant(out,"type","spreadsheet-batch-cells","sheetId changes:cellChanges");
    variant(out,"type","spreadsheet-splice","sheetId row:rowIndex column:columnIndex indexUtf16:uint32 deleteUtf16:uint32 expectedSlice insert");
    variant(out,"type","presentation-set-background","containerKind:sceneKind containerId",
            "expectedBackground:nullableString nextBackground:nullableString");
    variant(out,"type","presentation-set-group","containerKind:sceneKind containerId members:sceneMembers");
    variant(out,"type","presentation-create-element","containerKind:sceneKind containerId element:object","afterElementId:nullableString");
    variant(out,"type","presentation-update-element","containerKind:sceneKind containerId elementId expectedElement:object nextElement:object");
    variant(out,"type","presentation-delete-element","containerKind:sceneKind containerId expectedElement:object");
    variant(out,"type","presentation-move-element","containerKind:sceneKind containerId elementId",
            "expectedAfterElementId:nullableString afterElementId:nullableString");
    variant(out,"type","presentation-move-slide","slideId","expectedAfterSlideId:nullableString afterSlideId:nullableString");
    variant(out,"type","presentation-splice","containerKind:sceneKind containerId elementId indexUtf16:uint32 deleteUtf16:uint32 expectedSlice insert");
    variant(out,"type","pdf-create-annotation","annotationId pageIndex:uint32 annotation:object");
    variant(out,"type","pdf-update-annotation","annotationId expectedAnnotation:object nextAnnotation:object",
            "search indexUtf16:uint32");
    variant(out,"type","pdf-delete-annotation","annotationId expectedSource:annotationSource expectedPageIndex:uint32 expectedType:uint32");
    variant(out,"type","pdf-set-form-value","fieldId expectedValue value","search indexUtf16:uint32");
    variant(out,"type","presentation-replace-text","search replacement expectedMatches:matches",
            "occurrence:matches indexUtf16:uint32 containerKind:sceneKind containerId elementId");
    variant(out,"type","pdf-propose-redaction","proposalId pageIndex:uint32 rects:redactionRects proposedAt",
            "reason:nullableString text:nullableString");
    variant(out,"type","pdf-propose-page-rotation","pageOperationId pageIndices:pdfPages degrees:quarterTurn proposedAt");
    variant(out,"type","pdf-propose-page-deletion","pageOperationId pageIndices:pdfPages proposedAt");
    variant(out,"type","pdf-propose-page-reorder","pageOperationId pageOrder:pdfPages proposedAt");
    variant(out,"type","pdf-decide-review","decisionId targetKind:pdfTarget targetId decision:pdfDecision createdAt");
    out.append("]}");
}

fn array_fields(out: u8[>..]&) {
    out.append("\"type\":\"array\",\"minItems\":1,\"maxItems\":4096,\"items\":{\"$ref\":\"#/definitions/OfficeMutation\"}");
}

fn comma(out: u8[>..]&) {
    if out[out.len-1] != '[' && out[out.len-1] != '{' { out.push(','); }
}

fn string_list(out: u8[>..]&, names: const u8[:]) {
    out.push('[');
    for name in split(names,' ') {
        comma(out);
        json::format_string(out,name);
    }
    out.push(']');
}

fn values(out: u8[>..]&, names: const u8[:]) {
    out.append("{\"type\":\"string\",\"enum\":");
    string_list(out,names);
    out.push('}');
}

fn definition(out: u8[>..]&, name: const u8[:]) {
    comma(out);
    format(out,"\"Office",name,"\":");
}

fn enumeration(out: u8[>..]&, name: const u8[:], names: const u8[:]) {
    definition(out,name);
    values(out,names);
}

fn scalar(out: u8[>..]&, name: const u8[:]) {
    let low,high,bounded = desktop_script::limits(name);
    if bounded {
        format(out,"{\"type\":\"integer\",\"minimum\":",low,",\"maximum\":",high,",\"description\":");
        let description = if name == "paragraphNumber" { "One-based paragraph number." }
            else if name == "rangeExtent" { "Rows or columns. The selection cannot exceed 1024 cells." }
            else if name == "dialogKind" { "Find and replace 1 (default), page setup 2, table 3, link 4, format cells 5, PDF organizer 6." }
            else if name == "paneKind" { "Outline 1, review 2 (default), format inspector 3." }
            else if name == "keyMods" { "Key event bitmask. Command 1, Control 2, Shift 4, Alt 8. Default 0. Control+Tab cycles files." }
            else { "Shortcut bitmask. Command or Control 1, Shift 2, Alt 4. Default 1. Tab cycles files with 1 or 3." };
        json::format_string(out,description);
        out.push('}');
        return;
    }
    if name == "desktopLocale" { values(out,"zh-CN en-US zh en"); return; }
    if name == "desktopSlideView" { values(out,"normal sorter slideshow presenter"); return; }
    if name == "desktopProofingLanguage" {
        out.append("""{"type":"string","minLength":2,"maxLength":35,"pattern":"^([A-Za-z]{2,8}|[xX])(-[A-Za-z0-9]{1,8})*$","description":"Latin proofing language for the nonempty selection in one local DOCX paragraph. Preserves East Asian and complex-script language settings."}""");
        return;
    }
    if name == "desktopStyle" { values(out,"bold italic underline strike"); return; }
    if name == "desktopToken" { out.append("""{"type":"string","minLength":1,"maxLength":64,"x-maxUtf8Bytes":64}"""); return; }
    if name == "desktopKey" { out.append("""{"type":"string","minLength":1,"maxLength":32,"x-maxUtf8Bytes":32}"""); return; }
    if name == "desktopText" { out.append("""{"type":"string","maxLength":256,"x-maxUtf8Bytes":256}"""); return; }
    if name == "string" || name == "boolean" { format(out,"{\"type\":\"",name,"\"}"); }
    else if name == "cellValue" || name == "object" { out.append("""{"type":"object"}"""); }
    else if name == "optionalCell" { out.append("""{"type":["object","null"]}"""); }
    else if name == "nullableString" { out.append("""{"type":["string","null"]}"""); }
    else if name == "axisCount" { out.append("""{"type":"integer","minimum":1,"maximum":1024}"""); }
    else if name == "sortWidth" { out.append("""{"type":"integer","minimum":1,"maximum":256}"""); }
    else if name == "sortOrder" {
        out.append("""{"type":"array","minItems":1,"maxItems":1024,"uniqueItems":true,"items":{"type":"integer","minimum":0,"maximum":1023}}""");
    }
    else if name == "sortValues" {
        out.append("""{"type":"array","minItems":1,"maxItems":4096,"items":{"type":["object","null"]}}""");
    }
    else if name == "pdfTarget" { values(out,"redaction page-operation"); }
    else if name == "pdfDecision" { values(out,"approve reject"); }
    else if name == "quarterTurn" { out.append("""{"type":"integer","enum":[90,180,270]}"""); }
    else if name == "pdfPageIndex" { out.append("""{"type":"integer","minimum":0,"maximum":4095}"""); }
    else if name == "pdfPageIndexes" {
        out.append("""{"type":"array","minItems":1,"maxItems":4096,"uniqueItems":true,"items":{"type":"integer","minimum":0,"maximum":4095}}""");
    }
    else if name == "pdfPages" {
        out.append("""{"type":"array","minItems":1,"maxItems":1000000,"uniqueItems":true,"items":{"type":"integer","minimum":0,"maximum":4294967295}}""");
    }
    else if name == "redactionRects" {
        out.append("""{"type":"array","minItems":1,"maxItems":10000,"items":{"type":"object","additionalProperties":false,"required":["left","top","right","bottom"],"properties":""");
        out.append("""{"left":{"type":"number"},"top":{"type":"number"},"right":{"type":"number"},"bottom":{"type":"number"}}}}""");
    }
    else if name == "annotationSource" { values(out,"base created"); }
    else if name == "blockSide" { values(out,"before after"); }
    else if name == "reviewDecision" { values(out,"accept reject"); }
    else if name == "reviewChanges" {
        out.append("""{"type":"array","minItems":1,"maxItems":4096,"items":{"type":"object","additionalProperties":false,"required":["id","kind","expectedAuthor","expectedCreatedAt","expectedText"],"properties":""");
        out.append("""{"id":{"type":"string"},"kind":{"type":"string","enum":["insertion","deletion"]},"expectedActorId":{"type":["string","null"]},"expectedAuthor":{"type":"string"},"expectedCreatedAt":{"type":"string"},"expectedText":{"type":"string"}}}}""");
    }
    else if name == "sceneMembers" {
        out.append("""{"type":"array","minItems":1,"maxItems":64,"items":{"type":"object","additionalProperties":false,"required":["elementId","expectedGroupIds","nextGroupIds"],"properties":""");
        out.append("""{"elementId":{"type":"string"},"expectedGroupIds":{"type":"array","maxItems":8,"items":{"type":"string"}},"nextGroupIds":{"type":"array","maxItems":8,"items":{"type":"string"}}}}}""");
    }
    else if name == "headingLevel" { out.append("""{"type":"integer","minimum":0,"maximum":3}"""); }
    else if name == "rowIndex" { out.append("""{"type":"integer","minimum":0,"maximum":1048575}"""); }
    else if name == "columnIndex" { out.append("""{"type":"integer","minimum":0,"maximum":16383}"""); }
    else if name == "sceneKind" { values(out,"slide master layout"); }
    else if name == "cellChanges" {
        out.append("""{"type":"array","minItems":1,"maxItems":4096,"items":{"type":"object","additionalProperties":false,"required":["row","column"],"properties":""");
        out.append("""{"row":{"type":"integer","minimum":0,"maximum":1048575},"column":{"type":"integer","minimum":0,"maximum":16383},"expectedCell":{"type":["object","null"]},"nextCell":{"type":["object","null"]}}}}""");
    }
    else if name == "matches" { out.append("""{"type":"integer","minimum":1,"maximum":4096}"""); }
    else if name == "int32" { out.append("{\"type\":\"integer\",\"minimum\":-2147483648,\"maximum\":2147483647}"); }
    else if starts_with(name,"uint") {
        out.append("{\"type\":\"integer\",\"minimum\":0");
        if name == "uint8" { out.append(",\"maximum\":255"); }
        else if name == "uint16" { out.append(",\"maximum\":65535"); }
        else if name == "uint32" { out.append(",\"maximum\":4294967295"); }
        out.push('}');
    } else { format(out,"{\"$ref\":\"#/definitions/Office",name,"\"}"); }
}

// A bare field is a string. Explicit field:type entries refer to a primitive
// or a named definition. Required and optional fields are kept separate.
fn fields(out: u8[>..]&, names: const u8[:], required: u8[>..]&, mandatory: bool) {
    for field in split(names,' ') {
        if field.len == 0 { continue; }
        let colon = find(field,":");
        let key = if colon < 0 { field } else { field[..colon] };
        let kind = if colon < 0 { "string" } else { field[colon+1..] };
        comma(out);
        json::format_string(out,key);
        out.push(':');
        if ends_with(kind,"[]") {
            out.append("{\"type\":\"array\",\"items\":");
            scalar(out,kind[..kind.len-2]);
            out.push('}');
        } else { scalar(out,kind); }
        if mandatory {
            comma(required);
            json::format_string(required,key);
        }
    }
}

fn object(out: u8[>..]&, mandatory: const u8[:], optional: const u8[:], tag: const u8[:] = "", value: const u8[:] = "", event: const u8[:] = "") {
    out.append("{\"type\":\"object\",\"additionalProperties\":false,\"properties\":{");
    var required = str("[");
    if tag.len > 0 {
        format(out,"\"",tag,"\":{\"type\":\"string\",\"const\":\"",value,"\"}");
        json::format_string(required,tag);
    }
    if event.len > 0 {
        format(out,",\"type\":{\"type\":\"string\",\"const\":\"",event,"\"}");
        required.append(",\"type\"");
    }
    fields(out,mandatory,required,true);
    fields(out,optional,required,false);
    out.push('}');
    if required.len > 1 { format(out,",\"required\":",required[..],"]"); }
    out.push('}');
}

fn record(out: u8[>..]&, name: const u8[:], mandatory: const u8[:], optional: const u8[:] = "") {
    definition(out,name);
    object(out,mandatory,optional);
}

fn variants(out: u8[>..]&, name: const u8[:]) {
    definition(out,name);
    out.append("{\"oneOf\":[");
}

fn variant(out: u8[>..]&, tag: const u8[:], names: const u8[:], mandatory: const u8[:] = "", optional: const u8[:] = "") {
    for name in split(names,' ') {
        comma(out);
        object(out,mandatory,optional,tag,name);
    }
}

fn operation(out: u8[>..]&, names: const u8[:], mandatory: const u8[:] = "", optional: const u8[:] = "") {
    variant(out,"operation",names,mandatory,optional);
}

fn mutations(out: u8[>..]&) {
    variants(out,"Mutation");
    operation(out,"replace-text","path replacement:TextReplacement");
    operation(out,"replace-placeholder","key replace","path expectedMatches:uint32");
    operation(out,"set-text","path text");
    operation(out,"set-text-format","path format:TextFormat");
    operation(out,"set-cell-format","path format:CellFormat");
    operation(out,"set-hyperlink","path hyperlink:Hyperlink");
    operation(out,"set-comment","path update:CommentUpdate");
    operation(out,"set-table-column-width","path widthEmu:uint64");
    operation(out,"set-cell-value","path value:CellValue");
    operation(out,"recalculate-spreadsheet-formulas");
    operation(out,"add-spreadsheet-table","sheet table:SpreadsheetTable");
    operation(out,"set-spreadsheet-table","path table:SpreadsheetTable");
    operation(out,"add-spreadsheet-auto-filter","sheet filter:SpreadsheetAutoFilter");
    operation(out,"set-spreadsheet-auto-filter","path filter:SpreadsheetAutoFilter");
    operation(out,"sort-spreadsheet-range","path sort:SpreadsheetSort");
    operation(out,"import-spreadsheet-delimited","sheet import:SpreadsheetDelimitedImport");
    operation(out,"set-spreadsheet-frozen-pane","sheet pane:SpreadsheetFrozenPane");
    operation(out,"add-named-range","namedRange:NamedRange");
    operation(out,"set-named-range","path namedRange:NamedRange");
    operation(out,"add-data-validation","sheet validation:DataValidation");
    operation(out,"set-data-validation","path validation:DataValidation");
    operation(out,"add-conditional-format","sheet conditionalFormat:ConditionalFormat");
    operation(out,"set-conditional-format","path conditionalFormat:ConditionalFormat");
    operation(out,"merge-cells unmerge-cells","path");
    operation(out,"add-paragraph","parent text");
    operation(out,"add-table","parent rows:uint columns:uint");
    operation(out,"add-table-row","parent","columns:uint");
    operation(out,"add-table-column","parent","index:uint text");
    operation(out,"add-table-cell","parent text");
    operation(out,"add-slide","parent title");
    operation(out,"add-shape","parent text");
    operation(out,"add-image","parent image:Image");
    operation(out,"add-comment","parent comment:Comment");
    operation(out,"add-part","parent type:PartType");
    operation(out,"add-worksheet","name");
    operation(out,"insert-rows delete-rows","sheet start:uint32 count:uint32");
    operation(out,"insert-columns delete-columns","sheet start count:uint32");
    operation(out,"rename-worksheet","path name");
    operation(out,"move-worksheet","path position:uint");
    operation(out,"copy-worksheet","path name","position:uint");
    operation(out,"move","path","to position:InsertPosition");
    operation(out,"copy","path","to position:InsertPosition name");
    operation(out,"swap","path with");
    operation(out,"replace-xml-part","part xml");
    operation(out,"remove","path");
    out.append("]}");
}

fn definitions(mcp: bool, out: u8[>..]&) {
    out.append(",\"definitions\":{");
    mutations(out);
    record(out,"TextReplacement","find replace mode:TextMatchMode","occurrence:uint32");
    enumeration(out,"TextMatchMode",MATCH_MODES);
    record(out,"TextFormat","","bold:boolean italic:boolean underline:Underline script:TextScript strikethrough:boolean doubleStrikethrough:boolean textCase:TextCase highlight:HighlightColor language fontFamily fontSizeCentipoints:uint32 textColor:RgbColor alignment:HorizontalAlignment");
    enumeration(out,"Underline","none single double");
    enumeration(out,"TextScript","baseline superscript subscript");
    enumeration(out,"TextCase","none small-caps all-caps");
    enumeration(out,"HighlightColor","none black blue cyan dark-blue dark-cyan dark-gray dark-green dark-magenta dark-red dark-yellow green light-gray magenta red white yellow");
    enumeration(out,"HorizontalAlignment","left center right justify");
    record(out,"RgbColor","red:uint8 green:uint8 blue:uint8");
    record(out,"Hyperlink","target:HyperlinkTarget","display tooltip");
    variants(out,"HyperlinkTarget");
    variant(out,"kind","external","uri");
    variant(out,"kind","internal","location");
    out.append("]}");
    record(out,"CommentUpdate","","author text initials position:CommentPosition");
    record(out,"Comment","author text","initials position:CommentPosition");
    record(out,"CommentPosition","xEmu:int32 yEmu:int32");
    if mcp {
        record(out,"Image","dataBase64","name altText widthPx:uint32 heightPx:uint32");
    } else {
        record(out,"Image","format:ImageFormat data","name altText widthPx:uint32 heightPx:uint32 presentationPosition:ImagePosition");
        enumeration(out,"ImageFormat","png jpeg jpg gif");
        record(out,"ImagePosition","xEmu:uint32 yEmu:uint32");
    }
    enumeration(out,"PartType","chart header footer");
    variants(out,"InsertPosition");
    variant(out,"kind","index","index:uint");
    variant(out,"kind","before after","path");
    out.append("]}");
    spreadsheet(out);
    out.push('}');
}

fn spreadsheet(out: u8[>..]&) {
    variants(out,"CellValue");
    variant(out,"type","text number","value");
    variant(out,"type","boolean","value:boolean");
    variant(out,"type","formula","expression");
    out.append("]}");
    record(out,"CellFormat","","numberFormat fill:CellFill border:CellBorder verticalAlignment:CellVerticalAlignment wrapText:boolean textRotation:uint16 indent:uint8 shrinkToFit:boolean readingOrder:CellReadingOrder");
    variants(out,"CellFill");
    variant(out,"kind","none");
    variant(out,"kind","solid","color:RgbColor");
    out.append("]}");
    record(out,"CellBorder","","left:CellBorderLine right:CellBorderLine top:CellBorderLine bottom:CellBorderLine diagonal:CellBorderLine diagonalUp:boolean diagonalDown:boolean");
    variants(out,"CellBorderLine");
    variant(out,"kind","none");
    variant(out,"kind","line","style:CellBorderStyle","color:RgbColor");
    out.append("]}");
    enumeration(out,"CellBorderStyle","thin medium thick double dashed dotted dashDot dashDotDot hair mediumDashed mediumDashDot mediumDashDotDot slantDashDot");
    enumeration(out,"CellVerticalAlignment","top center bottom justify distributed");
    enumeration(out,"CellReadingOrder","context left-to-right right-to-left");
    record(out,"SpreadsheetTable","name range columns:SpreadsheetTableColumn[]","displayName filters:SpreadsheetFilterColumn[] headerRow:boolean totalsRow:boolean style:SpreadsheetTableStyle showFirstColumn:boolean showLastColumn:boolean showRowStripes:boolean showColumnStripes:boolean");
    record(out,"SpreadsheetTableColumn","name");
    variants(out,"SpreadsheetTableStyle");
    variant(out,"family","none");
    variant(out,"family","light medium dark","number:uint8");
    out.append("]}");
    record(out,"SpreadsheetFilterColumn","column:uint32 criteria:SpreadsheetFilterCriteria");
    variants(out,"SpreadsheetFilterCriteria");
    variant(out,"type","values","values:string[]","includeBlanks:boolean");
    variant(out,"type","equals not-equals contains does-not-contain begins-with ends-with greater-than greater-than-or-equal less-than less-than-or-equal","value");
    variant(out,"type","between not-between","lower upper");
    variant(out,"type","blanks non-blanks");
    variant(out,"type","top bottom","count:uint16");
    variant(out,"type","top-percent bottom-percent","percent:uint8");
    variant(out,"type","dynamic","kind:SpreadsheetDynamicFilter");
    out.append("]}");
    enumeration(out,"SpreadsheetDynamicFilter","above-average below-average tomorrow today yesterday next-week this-week last-week next-month this-month last-month next-quarter this-quarter last-quarter next-year this-year last-year year-to-date quarter1 quarter2 quarter3 quarter4 month1 month2 month3 month4 month5 month6 month7 month8 month9 month10 month11 month12");
    record(out,"SpreadsheetAutoFilter","range","columns:SpreadsheetFilterColumn[]");
    record(out,"SpreadsheetSort","keys:SpreadsheetSortKey[]","header:boolean caseSensitive:boolean");
    record(out,"SpreadsheetSortKey","column","direction:SpreadsheetSortDirection");
    enumeration(out,"SpreadsheetSortDirection","ascending descending");
    record(out,"SpreadsheetDelimitedImport","content format:SpreadsheetDelimitedFormat","header:boolean startCell");
    enumeration(out,"SpreadsheetDelimitedFormat","csv tsv");
    record(out,"SpreadsheetFrozenPane","frozenRows:uint32 frozenColumns:uint32 topLeftCell");
    record(out,"NamedRange","name ref","scope comment volatile:boolean");
    record(out,"DataValidation","type:DataValidationType ranges:string[] formula1","operator:DataValidationOperator formula2 allowBlank:boolean showInput:boolean showError:boolean promptTitle prompt errorTitle error errorStyle:DataValidationErrorStyle inCellDropdown:boolean");
    enumeration(out,"DataValidationType","list whole decimal date time textLength custom");
    let operators = "between notBetween equal notEqual greaterThan greaterThanOrEqual lessThan lessThanOrEqual";
    enumeration(out,"DataValidationOperator",operators);
    enumeration(out,"DataValidationErrorStyle","stop warning information");
    record(out,"ConditionalFormat","ranges:string[] rule:ConditionalFormatRule","stopIfTrue:boolean");
    variants(out,"ConditionalFormatRule");
    variant(out,"type","cellIs","operator:ConditionalFormatOperator formula1","formula2 format:DifferentialFormat");
    variant(out,"type","formula","formula","format:DifferentialFormat");
    variant(out,"type","containsText notContainsText beginsWith endsWith","text","format:DifferentialFormat");
    variant(out,"type","top","rank:uint32","percent:boolean bottom:boolean format:DifferentialFormat");
    variant(out,"type","aboveAverage","","above:boolean equal:boolean standardDeviations:uint32 format:DifferentialFormat");
    variant(out,"type","duplicateValues uniqueValues containsBlanks notContainsBlanks containsErrors notContainsErrors","","format:DifferentialFormat");
    variant(out,"type","timePeriod","period:ConditionalFormatTimePeriod","format:DifferentialFormat");
    variant(out,"type","dataBar","color:RgbColor","min:ConditionalFormatThreshold max:ConditionalFormatThreshold showValue:boolean minLength:uint8 maxLength:uint8");
    variant(out,"type","colorScale","min:ConditionalFormatThreshold minColor:RgbColor max:ConditionalFormatThreshold maxColor:RgbColor","mid:ConditionalFormatThreshold midColor:RgbColor");
    variant(out,"type","iconSet","","iconSet:ConditionalFormatIconSet thresholds:ConditionalFormatThreshold[] reverse:boolean showValue:boolean");
    out.append("]}");
    enumeration(out,"ConditionalFormatOperator",operators);
    record(out,"DifferentialFormat","","fill:RgbColor fontColor:RgbColor bold:boolean");
    enumeration(out,"ConditionalFormatTimePeriod","today yesterday tomorrow last7Days thisWeek lastWeek nextWeek thisMonth lastMonth nextMonth");
    record(out,"ConditionalFormatThreshold","kind:ConditionalFormatThresholdKind","value");
    enumeration(out,"ConditionalFormatThresholdKind","min max number percent percentile formula");
    enumeration(out,"ConditionalFormatIconSet","3Arrows 3ArrowsGray 3Flags 3TrafficLights1 3TrafficLights2 3Signs 3Symbols 3Symbols2 4Arrows 4ArrowsGray 4RedToBlack 4Rating 4TrafficLights 5Arrows 5ArrowsGray 5Rating 5Quarters");
}

fn desktop_actions(out: u8[>..]&) {
    var steps: desktop_script::Step[>..] = [];
    desktop_script::describe(steps);
    format(out,"{\"type\":\"array\",\"maxItems\":",desktop_script::MAX_STEPS,",\"items\":{\"oneOf\":[");
    for step in steps {
        comma(out);
        object(out,step.required[..],step.optional[..],"action",step.action[..],step.event[..]);
    }
    out.append("]}}");
}
