// One kcli command tree drives parsing, help, shell completion and agent discovery.
namespace office_catalog;
import std;
import kcli;
import .mutation_schema;
import .collab_watch_schema;
import .desktop_state;
import .desktop;
import .skills;
import koffice_collab;
import koffice_docx;
import koffice_xlsx;
import json;

const READ: i64 = 0;
const EDIT: i64 = 1;
const WRITE: i64 = 2;
const STORE: i64 = 3;
const NETWORK: i64 = 4;
const STREAM: i64 = 5;
const GROUP: i64 = 6;

fn command(app: kcli::AppSpec&, effects: i64[>..]&, name: const u8[:], summary: const u8[:],
           args: const u8[:], effect: i64, parent: i64 = 0, example: const u8[:] = "") -> i64 {
    var spec = kcli::CommandSpec { parent: parent, .. };
    spec.name.append(name);
    if name == "collab" { spec.alias.append("collaboration"); }
    if parent != 0 && app.commands[parent].name[..] == "collab" {
        if name == "diff" { spec.alias.append("sync"); }
        if name == "read" { spec.alias.append("project"); }
    }
    spec.summary.append(summary);
    spec.arguments.append(args);
    spec.examples.append(example);
    spec.require_subcommand = effect == GROUP;
    for arg in split(args,' ') {
        if arg.len == 0 { continue; }
        let required = arg[0] != '[';
        var field = kcli::PositionalSpec { command: app.commands.len, required: required, .. };
        field.name.append(if required { arg } else { arg[1..arg.len-1] });
        app.positionals.push(field);
        if required { spec.min_args++; }
        spec.max_args++;
    }
    effects.push(effect);
    return kcli::app_add_command(app,spec);
}

fn option(app: kcli::AppSpec&, id: i64, name: const u8[:], help: const u8[:], kind: i64 = kcli::KIND_TEXT,
          required: bool = false, repeated: bool = false, secret: bool = false) {
    var f = kcli::FlagSpec { command: id, kind: kind, repeatable: repeated, required: required,
                             inherit: id == 0, sensitive: secret, allow_dash_value: true, .. };
    f.name.append(name[2..]);
    f.summary.append(help);
    if name == "--output" { f.short = 'o'; }
    if name == "--boolean" { f.alias.append("bool"); }
    if name == "--language" { f.alias.append("lang"); }
    if name == "--align" { f.alias.append("alignment"); }
    if name == "--number-format" { f.alias.append("numfmt"); }
    if name == "--fill" { f.alias.append("fill-color"); }
    if name == "--vertical-align" { f.alias.append("valign"); }
    if name == "--wrap-text" { f.alias.append("wrap"); }
    if name == "--text-rotation" { f.alias.append("rotation"); }
    if name == "--reading-order" { f.alias.append("cell-direction"); }
    if name == "--link" { f.alias.append("href"); }
    if name == "--style" { f.alias.append("table-style"); }
    if name == "--type" && app.commands[id].name[..] == "add-part" { f.choices.append("header|footer|chart"); }
    if name == "--columns" { f.alias.append("cols"); }
    if name == "--ref" { f.alias.append("refers-to"); }
    if name == "--rule-type" { f.alias.append("cf-type"); }
    if name == "--rule-type" { f.choices.append(CF_TYPES); }
    if name == "--period" { f.choices.append(CF_PERIODS); }
    if name == "--icon-set" { f.alias.append("icons"); }
    if name == "--icon-set" { f.choices.append(CF_ICONS); }
    if name == "--above" { f.alias.append("above-average"); }
    if name == "--std-dev" { f.alias.append("standard-deviations"); }
    if name == "--color" { f.alias.append("bar-color"); }
    if name == "--midpoint" { f.alias.append("mid-point"); }
    if name == "--range" { f.alias.append("sqref"); }
    if name == "--validation-type" { f.choices.append("list|whole|decimal|date|time|text-length|custom"); }
    if name == "--operator" { f.choices.append("between|not-between|equal|not-equal|greater-than|greater-than-or-equal|less-than|less-than-or-equal|none"); }
    if name == "--error-style" { f.choices.append("stop|warning|information"); }
    if name == "--border-all" { f.alias.append("border"); }
    if starts_with(name,"--border-") && !ends_with(name,"-color") &&
       name != "--border-diagonal-up" && name != "--border-diagonal-down" { f.choices.append(xlsx_ops::BORDER_STYLES); }
    if name == "--header" && kind != kcli::KIND_SWITCH || name == "--case-sensitive" || name == "--boolean" || name == "--merge-cells" || name == "--wrap-text" || name == "--shrink-to-fit" ||
       name == "--header-row" || name == "--totals-row" || name == "--show-first-column" ||
       name == "--show-last-column" || name == "--show-row-stripes" || name == "--show-column-stripes" ||
       name == "--volatile" || name == "--stop-if-true" || name == "--percent" || name == "--bottom" ||
       name == "--above" || name == "--equal-average" || name == "--show-value" || name == "--reverse" ||
       name == "--allow-blank" || name == "--show-input" || name == "--show-error" || name == "--in-cell-dropdown" ||
       name == "--border-diagonal-up" || name == "--border-diagonal-down" || name == "--bold" || name == "--italic" || name == "--strikethrough" || name == "--double-strikethrough" {
        f.value_name.append("true|false");
    }
    // Keep text parsing for case-insensitive values and accepted aliases.
    if name == "--vertical-align" { f.choices.append(xlsx_ops::VERTICAL); }
    if name == "--reading-order" { f.choices.append(xlsx_ops::READING); }
    if name == "--align" { f.choices.append(docx_format::ALIGNMENTS); }
    if name == "--underline" { f.choices.append("none|single|double"); }
    if name == "--text-case" { f.choices.append(docx_format::CASES); }
    if name == "--script" { f.choices.append(docx_format::SCRIPTS); }
    if name == "--highlight" { f.choices.append(docx_format::HIGHLIGHTS); }
    app.flags.push(f);
}

const CF_TYPES: const u8[:] = "cell-is|formula|contains-text|not-contains-text|begins-with|ends-with|top|bottom|above-average|below-average|duplicate-values|unique-values|contains-blanks|not-contains-blanks|contains-errors|not-contains-errors|time-period|data-bar|color-scale|icon-set";
const CF_PERIODS: const u8[:] = "today|yesterday|tomorrow|last7Days|thisWeek|lastWeek|nextWeek|thisMonth|lastMonth|nextMonth";
const CF_ICONS: const u8[:] = "3Arrows|3ArrowsGray|3Flags|3TrafficLights1|3TrafficLights2|3Signs|3Symbols|3Symbols2|4Arrows|4ArrowsGray|4RedToBlack|4Rating|4TrafficLights|5Arrows|5ArrowsGray|5Rating|5Quarters";

fn hyperlink_options(app: kcli::AppSpec&, id: i64) {
    option(app,id,"--url","External hyperlink URL");
    option(app,id,"--link","Alias for --url");
    option(app,id,"--location","Internal bookmark, sheet reference or slide[N]");
    option(app,id,"--display","Hyperlink display text for a paragraph or cell");
    option(app,id,"--tooltip","Hyperlink tooltip");
}

fn table_options(app: kcli::AppSpec&, id: i64) {
    option(app,id,"--display-name","XLSX table display name or none to reset on update");
    option(app,id,"--table-column","Column name, one per column from left to right",kcli::KIND_TEXT,false,true);
    option(app,id,"--style","XLSX table style: none, light:1-21, medium:1-28 or dark:1-11");
    option(app,id,"--header-row","Include a table header row");
    option(app,id,"--totals-row","Include a totals row");
    option(app,id,"--show-first-column","Highlight the first column");
    option(app,id,"--show-last-column","Highlight the last column");
    option(app,id,"--show-row-stripes","Alternate table row colors");
    option(app,id,"--show-column-stripes","Alternate table column colors");
    option(app,id,"--filter","XLSX filter column as JSON with zero-based column and criteria",kcli::KIND_TEXT,false,true);
    option(app,id,"--clear-filters","Clear filters when editing a table or worksheet AutoFilter",kcli::KIND_SWITCH);
}

fn named_options(app: kcli::AppSpec&, id: i64) {
    option(app,id,"--name","Defined name or table name");
    option(app,id,"--ref","Formula or reference for a defined name");
    option(app,id,"--scope","Workbook or worksheet scope for a defined name");
    option(app,id,"--comment","Comment for a defined name");
    option(app,id,"--volatile","Mark a defined name as volatile");
}

fn conditional_options(app: kcli::AppSpec&, id: i64) {
    option(app,id,"--rule-type","XLSX conditional format rule, e.g. cell-is or data-bar");
    option(app,id,"--stop-if-true","Skip later rules after this condition matches");
    option(app,id,"--rank","Number or percentage of top or bottom values",kcli::KIND_INTEGER);
    option(app,id,"--percent","Interpret rank as a percentage");
    option(app,id,"--bottom","Match bottom values instead of top values");
    option(app,id,"--above","Match values above the average");
    option(app,id,"--equal-average","Include values equal to the average");
    option(app,id,"--std-dev","Standard deviation count for average rules",kcli::KIND_INTEGER);
    option(app,id,"--period","Relative time period");
    option(app,id,"--color","RGB color of the data bar");
    option(app,id,"--show-value","Show the cell value with a data bar or icon");
    option(app,id,"--min-length","Minimum data bar length, 0 to 100",kcli::KIND_INTEGER);
    option(app,id,"--max-length","Maximum data bar length, 0 to 100",kcli::KIND_INTEGER);
    option(app,id,"--min","Minimum scale or bar threshold, e.g. min or number:0");
    option(app,id,"--max","Maximum scale or bar threshold, e.g. max or number:100");
    option(app,id,"--min-color","Low RGB color on the scale");
    option(app,id,"--mid-color","Middle RGB color, or none to clear the midpoint");
    option(app,id,"--max-color","High RGB color on the scale");
    option(app,id,"--midpoint","Middle threshold, e.g. percentile:50 or none");
    option(app,id,"--icon-set","Standard 3, 4 or 5 icon set");
    option(app,id,"--threshold","Repeat once per icon, e.g. percent:33",kcli::KIND_TEXT,false,true);
    option(app,id,"--reverse","Reverse icon order");
}

fn validation_options(app: kcli::AppSpec&, id: i64) {
    option(app,id,"--range","XLSX range. Repeat or separate areas with spaces for validation and conditional formatting",kcli::KIND_TEXT,false,true);
    option(app,id,"--validation-type","XLSX data validation type");
    option(app,id,"--operator","Comparison operator. Use none to clear on set");
    option(app,id,"--formula1","First operand, list source or custom formula");
    option(app,id,"--formula2","Second operand for between or not-between");
    option(app,id,"--allow-blank","Accept empty cells");
    option(app,id,"--show-input","Show the prompt when a cell is selected");
    option(app,id,"--show-error","Show an alert on invalid input");
    option(app,id,"--in-cell-dropdown","Show an in-cell list dropdown");
    option(app,id,"--prompt-title","Input prompt title, up to 32 characters");
    option(app,id,"--prompt","Input prompt, up to 255 characters");
    option(app,id,"--error-title","Validation error title, up to 32 characters");
    option(app,id,"--error-message","Validation error message, up to 225 characters");
    option(app,id,"--error-style","Validation alert severity");
}

fn build(app: kcli::AppSpec&, effects: i64[>..]&, program: const u8[:], version: const u8[:]) {
    kcli::app_init(app,program,version,"Inspect, edit and exchange Office files. Use schema --json for agent discovery.");
    app.commands[0].require_subcommand = true;
    effects.push(GROUP);
    option(app,0,"--json","Return a versioned JSON response",kcli::KIND_SWITCH);
    command(app,effects,"schema","Describe every command or one command path","[command] [subcommand]",READ);
    command(app,effects,"version","Print the product version","",READ);
    command(app,effects,"validate","Check a document","file",READ);
    let create = command(app,effects,"create","Create a blank Office package","file",WRITE);
    option(app,create,"--force","Replace an existing destination",kcli::KIND_SWITCH);
    let get = command(app,effects,"get","Read a document node","file [path]",READ,0,"get book.xlsx /Sheet1/C2 --json");
    option(app,get,"--depth","Child depth from 0 to 64",kcli::KIND_INTEGER);
    command(app,effects,"query","Select nodes by type","file selector",READ);
    let find_cmd = command(app,effects,"find","Search an Office subtree, Markdown source or PDF text (/ or /page[N])","file [path]",READ);
    option(app,find_cmd,"--find","Search expression",kcli::KIND_TEXT,true);
    option(app,find_cmd,"--regex","Interpret the expression as a regular expression",kcli::KIND_SWITCH);
    option(app,find_cmd,"--limit","Return 1 to 200 hits (default 50), including UTF-8 byte offsets for Markdown and PDF",kcli::KIND_INTEGER);
    let view = command(app,effects,"view","Render text, outline, stats, issues, annotated, html, svg or screenshot (png)","file mode",WRITE);
    option(app,view,"--type","Issue type");
    option(app,view,"--timeout-ms","Screenshot timeout in milliseconds, 1 to 120000, default 30000",kcli::KIND_INTEGER);
    option(app,view,"--limit","Maximum annotated entries or issues, 1 to 1000",kcli::KIND_INTEGER);
    option(app,view,"--output","Export to a new .png for screenshots, or use a new path or - for html and svg");
    let raw = command(app,effects,"raw","Read XML or export the original part bytes","file part",WRITE);
    option(app,raw,"--output","Export to a new file without overwriting existing paths");
    let raw_set = command(app,effects,"raw-set","Replace an XML part","file part",EDIT);
    option(app,raw_set,"--input","XML input file",kcli::KIND_TEXT,true);
    let add = command(app,effects,"add","Insert content, tables, filters, named ranges, data validation or conditional formats","file parent",EDIT);
    option(app,add,"--type","Element type",kcli::KIND_TEXT,true);
    option(app,add,"--text","Content");
    option(app,add,"--rows","Table rows",kcli::KIND_INTEGER);
    option(app,add,"--columns","Table columns",kcli::KIND_INTEGER);
    option(app,add,"--index","Zero-based position of a new presentation table column",kcli::KIND_INTEGER);
    hyperlink_options(app,add);
    option(app,add,"--author","Comment author");
    option(app,add,"--initials","Author initials");
    option(app,add,"--input","Image file");
    option(app,add,"--alt","Image description");
    option(app,add,"--width","Image width in pixels",kcli::KIND_INTEGER);
    option(app,add,"--height","Image height in pixels",kcli::KIND_INTEGER);
    option(app,add,"--x-emu","Horizontal position in EMU",kcli::KIND_INTEGER);
    option(app,add,"--y-emu","Vertical position in EMU",kcli::KIND_INTEGER);
    option(app,add,"--formula","Conditional expression without a leading equals sign");
    option(app,add,"--fill","Conditional RGB fill");
    option(app,add,"--text-color","Conditional RGB text color");
    option(app,add,"--bold","Conditional bold text");
    table_options(app,add);
    named_options(app,add);
    conditional_options(app,add);
    validation_options(app,add);
    let edit = command(app,effects,"set","Edit DOCX text and styles, XLSX cells, tables, filters, names and worksheet rules","file path",EDIT,0,
                       "set book.xlsx /Sheet1/C2 --formula 'SUM(A2:B2)' -o result.xlsx --json");
    hyperlink_options(app,edit);
    table_options(app,edit);
    named_options(app,edit);
    conditional_options(app,edit);
    validation_options(app,edit);
    option(app,edit,"--text","Literal text");
    option(app,edit,"--author","Update the comment author");
    option(app,edit,"--initials","Update Word or slide comment initials");
    option(app,edit,"--x-emu","Slide comment horizontal position in EMU",kcli::KIND_INTEGER);
    option(app,edit,"--y-emu","Slide comment vertical position in EMU",kcli::KIND_INTEGER);
    option(app,edit,"--width-emu","Presentation table column width in EMU",kcli::KIND_INTEGER);
    option(app,edit,"--bold","Bold a text run, spreadsheet cell or conditional format");
    option(app,edit,"--italic","Italicize a text run or spreadsheet cell");
    option(app,edit,"--underline","Set text or cell underline to none, single or double");
    option(app,edit,"--strikethrough","Set single strikethrough on a Word run or spreadsheet cell");
    option(app,edit,"--double-strikethrough","Set double strikethrough on a DOCX run");
    option(app,edit,"--align","Set DOCX paragraph or XLSX cell alignment");
    option(app,edit,"--merge-cells","Merge or unmerge an exact XLSX range, e.g. /Sheet1/A1:C2");
    option(app,edit,"--border-all","XLSX border style for left, right, top and bottom");
    option(app,edit,"--border-color","Default RGB for styled outer edges");
    option(app,edit,"--border-left","XLSX left border style");
    option(app,edit,"--border-left-color","RGB for the left border");
    option(app,edit,"--border-right","XLSX right border style");
    option(app,edit,"--border-right-color","RGB for the right border");
    option(app,edit,"--border-top","XLSX top border style");
    option(app,edit,"--border-top-color","RGB for the top border");
    option(app,edit,"--border-bottom","XLSX bottom border style");
    option(app,edit,"--border-bottom-color","RGB for the bottom border");
    option(app,edit,"--border-diagonal","XLSX diagonal border style");
    option(app,edit,"--border-diagonal-color","RGB for the diagonal border");
    option(app,edit,"--border-diagonal-up","Toggle the upward diagonal border");
    option(app,edit,"--border-diagonal-down","Toggle the downward diagonal border");
    option(app,edit,"--number-format","XLSX format code or alias, e.g. percent, date, currency");
    option(app,edit,"--fill","XLSX solid RGB color, optional # prefix, or none to clear");
    option(app,edit,"--vertical-align","XLSX cell vertical alignment");
    option(app,edit,"--wrap-text","Wrap XLSX cell text");
    option(app,edit,"--shrink-to-fit","Shrink text to fit the XLSX cell");
    option(app,edit,"--text-rotation","XLSX text rotation, 0 to 180 or 255 for vertical text");
    option(app,edit,"--indent","XLSX indentation level, 0 to 255");
    option(app,edit,"--reading-order","XLSX text reading direction");
    option(app,edit,"--font-family","Word or spreadsheet font family, 1 to 255 UTF-8 bytes");
    option(app,edit,"--font-size","Font size in points, 1 to 400. Word uses half-points and XLSX accepts hundredths");
    option(app,edit,"--text-color","Text or conditional RGB color, six hexadecimal digits with optional #");
    option(app,edit,"--highlight","DOCX highlight color");
    option(app,edit,"--language","DOCX language tag such as zh-CN");
    option(app,edit,"--script","Vertical text position in a run or cell");
    option(app,edit,"--text-case","DOCX capitalization without changing the underlying text");
    option(app,edit,"--number","Numeric cell value");
    option(app,edit,"--boolean","Boolean cell value");
    option(app,edit,"--formula","Spreadsheet expression");
    option(app,edit,"--find","Text to replace");
    option(app,edit,"--replace","Replacement text");
    option(app,edit,"--regex","Interpret --find as a pattern and expand capture references",kcli::KIND_SWITCH);
    option(app,edit,"--occurrence","One-based match index",kcli::KIND_INTEGER);
    command(app,effects,"remove","Delete a node or clear saved sort state","file path",EDIT);
    command(app,effects,"swap","Exchange two document nodes","file first second",EDIT);
    let merge = command(app,effects,"merge","Fill a template and save a new file","template destination",WRITE);
    option(app,merge,"--data","Template JSON",kcli::KIND_TEXT,true);
    option(app,merge,"--force","Replace the destination",kcli::KIND_SWITCH);
    let batch = command(app,effects,"batch","Apply a JSON mutation batch","file",EDIT);
    option(app,batch,"--input","Version 1 JSON file or dump artifact. Use schema batch --json for the mutation schema",kcli::KIND_TEXT,true);
    let pdf = command(app,effects,"export-pdf","Write a PDF rendering","file",WRITE);
    option(app,pdf,"--output","Write a PDF and overwrite any existing destination. The source path is rejected",kcli::KIND_TEXT,true);
    let dump = command(app,effects,"dump","Export verified replay operations for the full document","file [scope]",WRITE);
    option(app,dump,"--output","New replay JSON file or - for inline output");
    for name in split("move copy",' ') {
        let id = command(app,effects,name,if name == "move" { "Move a DOCX block or run, worksheet or presentation table column" }
                         else { "Copy a DOCX block or run, worksheet or presentation table column" },"file path",EDIT,0,
                         str(name," report.docx /body/p[2] --before /body/p[1] -o draft.docx --json")[..]);
        if name == "copy" { option(app,id,"--name","Name of the new worksheet"); }
        option(app,id,"--to","Parent block, paragraph, workbook root or presentation table");
        option(app,id,"--index","Zero-based index among siblings of the same type, excluding a moved source. Exclusive with --before and --after",kcli::KIND_INTEGER);
        option(app,id,"--before","Insert before a sibling. Exclusive with --index and --after");
        option(app,id,"--after","Insert after a sibling. Exclusive with --index and --before");
    }
    let part = command(app,effects,"add-part","Add a DOCX header or footer, or an Office chart","file parent",EDIT);
    option(app,part,"--type","header, footer or chart",kcli::KIND_TEXT,true);
    option(app,part,"--text","Initial content");
    let watch = command(app,effects,"watch","Serve a read-only live HTML preview on loopback","file",NETWORK);
    option(app,watch,"--port","Loopback TCP port, 0 to 65535 (default 0 for automatic selection)",kcli::KIND_INTEGER);
    option(app,watch,"--poll-ms","Reload interval, 50 to 10000 ms (default 250)",kcli::KIND_INTEGER);
    option(app,watch,"--timeout-ms","Stop after 1 to 86400000 ms (default until interrupted)",kcli::KIND_INTEGER);
    spreadsheet(app,effects);
    collaboration(app,effects);
    utilities(app,effects);
    for mode,i in effects {
        if mode == EDIT {
            option(app,i,"--output","Use a new path for a copy. This option can overwrite existing files, including the source if the path points to it");
        }
    }
}

fn spreadsheet(app: kcli::AppSpec&, effects: i64[>..]&) {
    command(app,effects,"recalculate","Calculate spreadsheet formulas and store results","file",EDIT);
    let load = command(app,effects,"import","Import CSV or TSV from one source. An initial = marks a formula.",
        "file sheet [source]",EDIT,0,"import book.xlsx /Sheet1 data.csv --header --start-cell B2 -o result.xlsx --json");
    option(app,load,"--file","Delimited source file");
    option(app,load,"--stdin","Read delimited data from stdin",kcli::KIND_SWITCH);
    option(app,load,"--format","csv or tsv");
    option(app,load,"--start-cell","First cell in A1 notation");
    option(app,load,"--header","Freeze through the header row and set a filter",kcli::KIND_SWITCH);
    let order = command(app,effects,"sort","Stably reorder a sheet or a rectangular range","file range",EDIT,0,
                        "sort book.xlsx /Sheet1/A1:C8 --key A --key B:desc --header true -o result.xlsx --json");
    option(app,order,"--key","Column with optional :asc or :desc suffix, in priority order",kcli::KIND_TEXT,true,true);
    option(app,order,"--header","Exclude the first row");
    option(app,order,"--case-sensitive","Compare text with case preserved");
    for name in split("insert-rows delete-rows insert-columns delete-columns",' ') {
        let detail = if ends_with(name,"columns") { "Shift columns starting at a column letter or one-based number" }
                     else { "Shift rows starting at a one-based row number" };
        let id = command(app,effects,name,detail,"file sheet start",EDIT);
        option(app,id,"--count","Number of rows or columns, 1 to 10000",kcli::KIND_INTEGER);
    }
    command(app,effects,"rename-sheet","Rename a worksheet","file sheet name",EDIT);
    let copy = command(app,effects,"copy-sheet","Duplicate a worksheet","file sheet name",EDIT);
    option(app,copy,"--position","One-based tab position",kcli::KIND_INTEGER);
    command(app,effects,"move-sheet","Reorder a worksheet","file sheet position",EDIT);
}

fn collaboration(app: kcli::AppSpec&, effects: i64[>..]&) {
    let group = command(app,effects,"collab","Manage local replicas and exchange updates","",GROUP);
    let encode = command(app,effects,"encode-update","Wrap a Yjs update in a sync message","",WRITE,group);
    option(app,encode,"--input","Update bytes",kcli::KIND_TEXT,true);
    option(app,encode,"--output","Write the encoded message to a new file");
    for name in split("create join inspect read session find diff sync-step1 handle-message apply mutate watch checkpoint leave serve sync-ws",' ') {
        let creates = name == "create" || name == "join";
        let frames = name == "handle-message";
        let receives = name == "apply" || name == "checkpoint" || name == "leave" || frames;
        let writes = creates || receives || name == "mutate";
        let effect = if name == "serve" || name == "sync-ws" { NETWORK } else if writes || name == "session" { STORE }
                     else if name == "diff" || name == "sync-step1" { WRITE } else { READ };
        let id = command(app,effects,name,str("Replica ",name)[..],"store",effect,group);
        if receives {
            option(app,id,"--mode","Set --mode, --artifact-id and --kind together. Edit replicas allow omitting all three");
        } else { option(app,id,"--mode","Requested replica access mode"); }
        option(app,id,"--artifact-id","Document identity");
        option(app,id,"--kind","Document kind");
        if writes {
            if frames {
                option(app,id,"--actor-id","Required for SyncStep2 and Update. Omit for SyncStep1");
                option(app,id,"--operation-id","Required for SyncStep2 and Update. Omit for SyncStep1");
            } else {
                option(app,id,"--actor-id","Actor identity");
                option(app,id,"--operation-id","Operation identity");
            }
            if !creates {
                option(app,id,"--if-state-vector","Expected Yjs v1 state vector in Base64. Exclusive with --if-state-vector-input");
                option(app,id,"--if-state-vector-input","Expected Yjs v1 state vector file. Exclusive with --if-state-vector");
            }
        }
        if name == "session" {
            option(app,id,"--poll-ms","Start a POSIX JSONL session with 50 to 10000 ms polling",kcli::KIND_INTEGER);
            option(app,id,"--timeout-ms","Stop a JSONL session after 1 to 86400000 ms",kcli::KIND_INTEGER);
            option(app,id,"--actor-name","Enable ephemeral Presence with this display name");
            option(app,id,"--actor-color","Presence color (requires --actor-name)");
            option(app,id,"--actor-avatar-url","Presence avatar URL (requires --actor-name)");
        }
        if name == "diff" {
            option(app,id,"--state-vector","Peer Yjs v1 state vector in Base64. Exclusive with --state-vector-input");
            option(app,id,"--state-vector-input","Peer Yjs v1 state vector file. Exclusive with --state-vector");
        }
        if creates {
            option(app,id,"--client-id","Replica client number from 1 to 9007199254740991. Omit to generate one or reuse it on retry",kcli::KIND_INTEGER);
            option(app,id,"--actor-kind","Replica actor kind (human, agent or system)");
            option(app,id,"--namespace","Yjs root namespace (1 to 41 ASCII characters)");
        }
        if frames {
            option(app,id,"--input","Binary sync frame. For SyncStep1, omit identity, scope and state vector",kcli::KIND_TEXT,true);
            option(app,id,"--output","Write a SyncStep1 response to a new file. Omit for SyncStep2 and Update");
        } else if name == "join" || name == "apply" {
            option(app,id,"--input","Binary Yjs v1 update",kcli::KIND_TEXT,true);
        } else if name == "diff" {
            option(app,id,"--output","Write the Yjs update to a new file");
        } else if name == "sync-step1" {
            option(app,id,"--output","Write the sync request to a new file");
        }
        if name == "read" {
            option(app,id,"--projection","Return typed content, addresses and the canonical state vector",kcli::KIND_SWITCH);
        }
        if name == "find" {
            option(app,id,"--find","Search text",kcli::KIND_TEXT,true);
            option(app,id,"--limit","Return 1 to 200 matches (default result page 50)",kcli::KIND_INTEGER);
        }
        if name == "mutate" {
            option(app,id,"--mutation","Inline JSON. Supply exactly one of --mutation and --mutation-input");
            option(app,id,"--mutation-input","JSON file. Supply exactly one of --mutation and --mutation-input");
        }
        if name == "watch" {
            option(app,id,"--after-sequence","Resume after the last delivered local sequence",kcli::KIND_INTEGER);
            option(app,id,"--poll-ms","Poll for replica updates every 50 to 10000 ms",kcli::KIND_INTEGER);
            option(app,id,"--timeout-ms","Stop streaming after 1 to 86400000 ms",kcli::KIND_INTEGER);
            option(app,id,"--max-events","Stop after 1 to 100000 updates or resets",kcli::KIND_INTEGER);
            option(app,id,"--include-updates","Include Base64 Yjs bytes for each update or snapshot reset",kcli::KIND_SWITCH);
        }
        if name == "serve" {
            option(app,id,"--host","Bind address");
            option(app,id,"--port","Port number",kcli::KIND_INTEGER);
            option(app,id,"--max-sessions","Session limit",kcli::KIND_INTEGER);
            option(app,id,"--port-file","Bound port destination");
        }
        if name == "sync-ws" { option(app,id,"--url","WebSocket endpoint",kcli::KIND_TEXT,true); }
        if effect == NETWORK { option(app,id,"--auth-token","Access token",kcli::KIND_TEXT,false,false,true); }
    }
}

// Identity errors belong to the replica protocol. Describe its requirements
// after parsing so help and schema agree without changing legacy error codes.
fn replica_discovery(app: kcli::AppSpec&) {
    for i in app.flags.len {
        var flag = app.flags[i];
        let cmd = app.commands[flag.command];
        if cmd.parent == 0 || app.commands[cmd.parent].name[..] != "collab" { continue; }
        let name = cmd.name[..];
        let creates = name == "create" || name == "join";
        let field = flag.name[..];
        if field == "actor-id" || field == "operation-id" { flag.required = name != "handle-message"; }
        if creates {
            if field == "artifact-id" || field == "kind" { flag.required = true; }
            if field == "actor-kind" { flag.default_value.append("agent"); }
            if field == "namespace" { flag.default_value.append(ycrdt::DEFAULT_NS); }
        }
        if (creates || name == "mutate") && field == "mode" { flag.default_value.append("edit"); }
        flag.has_default = flag.default_value.len > 0;
        app.flags[i] = flag;
    }
}

fn utilities(app: kcli::AppSpec&, effects: i64[>..]&) {
    let skills = command(app,effects,"skills","Inspect bundled skills","",GROUP);
    command(app,effects,"list","List skill names","",READ,skills);
    let get = command(app,effects,"get","Read a packaged agent guide","name",READ,skills);
    option(app,get,"--full","Append the guide's reference material",kcli::KIND_SWITCH);
    command(app,effects,"manifest","Read byte counts and SHA-256 hashes for a guide and its references","name",READ,skills);
    command(app,effects,"path","Locate the packaged guides or one guide directory","[name]",READ,skills);
    let compat = command(app,effects,"compat","Compatibility provider","",GROUP);
    command(app,effects,"status","Check provider availability","",READ,compat);
    command(app,effects,"install","Install a compatibility provider","",WRITE,compat);
    for name in split("encrypt decrypt",' ') {
        let id = command(app,effects,name,"Read or write a password-protected vault","file",WRITE);
        option(app,id,"--output","Choose a new path. This can overwrite existing files, including the source",kcli::KIND_TEXT,true);
        option(app,id,"--password","Vault password",kcli::KIND_TEXT,true,false,true);
        if name == "encrypt" { option(app,id,"--iterations","Key derivation iterations",kcli::KIND_INTEGER); }
    }
    let sign = command(app,effects,"sign","Sign an audit receipt","file",WRITE);
    option(app,sign,"--key-stdin","Read the signing seed from stdin",kcli::KIND_SWITCH);
    option(app,sign,"--key-hex","Signing seed",kcli::KIND_TEXT,false,false,true);
    option(app,sign,"--output","Choose a new receipt path. This can overwrite existing files, including the source");
    let verify = command(app,effects,"verify-sig","Verify a file signature","file",READ);
    option(app,verify,"--pub-hex","Public key",kcli::KIND_TEXT,true);
    option(app,verify,"--sig-hex","Signature",kcli::KIND_TEXT,true);
    command(app,effects,"bench","Measure local workload performance","",READ);
    command(app,effects,"mcp","Serve MCP JSON-RPC on stdin and stdout","",STREAM);
}

fn describe(app: const kcli::AppSpec&, effects: const i64[:], target: i64, out: u8[>..]&) {
    let modes: const u8[:][7] = ["read","edit","write","replica","network","stdio","group"];
    format(out,"{\"version\":\"",app.version[..],"\",\"kcliApiVersion\":",kcli::API_VERSION,",\"formats\":");
    let scope = if target == 0 { "" } else { app.commands[target].name[..] };
    let parent = app.commands[target].parent;
    if scope == "collab" || (parent > 0 && app.commands[parent].name[..] == "collab") {
        mutation_schema::string_list(out,collab::ARTIFACT_KINDS);
        out.append(",\"encoding\":\"yjs-v1\",\"syncProtocol\":\"y-sync-v1\",\"modes\":");
        mutation_schema::string_list(out,collab::ACCESS_MODES);
    } else {
        out.append("[\"docx\",\"xlsx\",\"pptx\",\"pdf\",\"md\"]");
        if scope == "skills" || (parent > 0 && app.commands[parent].name[..] == "skills") {
            out.append(",\"primary\":");
            json::format_string(out,office_cli::PRIMARY_SKILL);
        }
        if target == 0 || scope == "batch" || scope == "dump" {
            format(out,",\"atomicBatch\":true,\"maxBatchBytes\":",office_dump::MAX_BYTES,
                   ",\"replayFormat\":\"",office_dump::FORMAT,"\",\"maxReplayMutations\":",office_dump::MAX_MUTATIONS);
        }
        if target == 0 || scope == "find" || scope == "replace" {
            out.append(",\"textReplacementModes\":");
            mutation_schema::string_list(out,mutation_schema::MATCH_MODES);
        }
        if target == 0 {
            out.append(",\"runtimeDependencies\":[],\"desktop\":");
            desktop_document(true,out);
        }
    }
    out.append(",\"commands\":[");
    var first = true;
    for i in 1..app.commands.len {
        let c = app.commands[i];
        if target != 0 && target != i && c.parent != target { continue; }
        if !first { out.push(','); }
        first = false;
        out.append("{\"name\":\"");
        if c.parent > 0 { format(out,app.commands[c.parent].name[..]," "); }
        format(out,c.name[..],"\",\"effect\":\"",modes[effects[i]],"\",\"inPlaceByDefault\":",effects[i] == EDIT,",\"summary\":");
        json::format_string(out,c.summary[..]);
        if c.alias.len > 0 {
            out.append(",\"alias\":");
            json::format_string(out,c.alias[..]);
        }
        if c.examples.len > 0 {
            out.append(",\"example\":");
            json::format_string(out,c.examples[..]);
        }
        out.append(",\"arguments\":[");
        var comma = false;
        for field in app.positionals {
            if field.command != i { continue; }
            if comma { out.push(','); }
            comma = true;
            format(out,"{\"name\":\"",field.name[..],"\",\"required\":",field.required,"}");
        }
        out.append("],\"options\":");
        describe_options(app,i,out);
        if c.name[..] == "batch" {
            out.append(",\"inputSchema\":");
            mutation_schema::describe_file(out);
        } else if c.name[..] == "mutate" {
            out.append(",\"inputSchema\":");
            mutation_schema::replica(out);
        } else if c.name[..] == "watch" && c.parent > 0 && app.commands[c.parent].name[..] == "collab" {
            mutation_schema::describe_watch(out);
        }
        out.push('}');
    }
    out.append("]}");
}

fn desktop_document(structured: bool, out: u8[>..]&) {
    var desktop = kcli::AppSpec { .. };
    office_desktop::build(desktop);
    if !structured {
        kcli::render_help(desktop,0,92,false,out);
        out.append("\nDesktop schemas in koffice schema desktop --json\n");
        out.append("  scriptSchema       Actions accepted by --script\n");
        out.append("  stateSchema        Workspace state in --output-state or the data field of --json\n");
        out.append("  scriptErrorSchema  Script failure with phase, reason and optional zero-based stepIndex\n");
        return;
    }
    out.append("{\"program\":\"koffice\",\"options\":");
    describe_options(desktop,0,out);
    out.append(",\"scriptSchema\":");
    mutation_schema::desktop_actions(out);
    out.append(",\"stateSchema\":");
    mutation_schema::desktop_state(out);
    out.append(",\"scriptErrorSchema\":");
    mutation_schema::desktop_error(out);
    out.push('}');
}

fn complete(app: const kcli::AppSpec&, words: const u8[:][:], out: u8[>..]&) {
    // Help and schema share paths. A documentation topic is not an executable command.
    if words.len >= 2 && (words[0] == "help" || words[0] == "schema") {
        var path: const u8[:][>..] = [];
        path.push("help");
        path.append(words[1..]);
        kcli::complete_words(app,path[..],out);
        if words.len == 2 { kcli::suggest_if_prefix(out,"desktop",words[1]); }
        return;
    }
    if app.commands[0].name[..] == "koffice" && words.len > 0 && starts_with(words[0],"-") {
        var desktop = kcli::AppSpec { .. };
        office_desktop::build(desktop);
        if office_desktop::selected(desktop,words[..words.len-1]) {
            kcli::complete_words(desktop,words,out);
            if words.len == 1 { kcli::suggest_if_prefix(out,"--version",words[0]); }
            return;
        }
    }
    kcli::complete_words(app,words,out);
}

fn describe_options(app: const kcli::AppSpec&, command_id: i64, out: u8[>..]&) {
    out.push('[');
    var comma = false;
    for flag in app.flags {
        if !kcli::flag_visible(app,command_id,flag) { continue; }
        if comma { out.push(','); }
        comma = true;
        let kind = if flag.kind == kcli::KIND_SWITCH { "switch" } else if flag.kind == kcli::KIND_INTEGER { "integer" }
                   else if flag.value_name[..] == "true|false" { "boolean" } else { "string" };
        format(out,"{\"name\":\"--",flag.name[..],"\",\"type\":\"",kind,"\",\"required\":",flag.required,
               ",\"repeatable\":",flag.repeatable,",\"sensitive\":",flag.sensitive);
        if flag.arity != 1 { format(out,",\"arity\":",flag.arity); }
        if flag.has_default && !flag.sensitive {
            out.append(",\"default\":");
            json::format_string(out,flag.default_value[..]);
        }
        if flag.choices.len > 0 {
            out.append(",\"choices\":[");
            for choice,n in split(flag.choices[..],'|') {
                if n > 0 { out.push(','); }
                json::format_string(out,choice);
            }
            out.push(']');
        }
        if flag.alias.len > 0 { format(out,",\"alias\":\"--",flag.alias[..],"\""); }
        if flag.short != 0 { out.append(",\"short\":\"-"); out.push(flag.short); out.push('"'); }
        out.append(",\"summary\":");
        json::format_string(out,flag.summary[..]);
        out.push('}');
    }
    out.push(']');
}
