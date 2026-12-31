// These root options belong to the desktop executable. Native file commands
// keep their own option scopes, including flags with the same spelling.
namespace office_desktop;
import std;
import kcli;

fn flag(app: kcli::AppSpec&, name: const u8[:], summary: const u8[:], kind: i64 = kcli::KIND_TEXT,
        choices: const u8[:] = "", repeatable: bool = false, arity: i64 = 1) {
    var f = kcli::FlagSpec { kind: kind, repeatable: repeatable, arity: arity, allow_dash_value: true, .. };
    if arity == 2 { f.value_name.append("<ID> <NEW_FILE>"); }
    f.name.append(name);
    f.summary.append(summary);
    f.choices.append(choices);
    kcli::app_add_flag(app,f);
}

fn build(app: kcli::AppSpec&) {
    kcli::app_init(app,"koffice","","Desktop options for koffice. Use these directly without a subcommand.");
    app.commands[0].examples.append("  koffice --open notes.md --gui\n  koffice --open notes.md --script actions.json --json\n  koffice schema desktop --json");
    flag(app,"json","Return a versioned JSON response. Workspace state files keep their native shape",kcli::KIND_SWITCH);
    flag(app,"home","List desktop templates and preferences",kcli::KIND_SWITCH);
    flag(app,"library","List workspace tabs",kcli::KIND_SWITCH);
    flag(app,"create-template","Template ID and new destination path. Refuses to overwrite",kcli::KIND_TEXT,"",false,2);
    flag(app,"open","Open a file. Repeat for multiple tabs",kcli::KIND_TEXT,"",true);
    flag(app,"script","Run a workspace action file with --open. Save actions can overwrite open files");
    flag(app,"output-state","Write workspace state with --open. Can overwrite an existing file");
    flag(app,"headless-capture","Write a PNG of the workspace or selected surface. Can overwrite an existing file");
    flag(app,"surface","Choose a stand-alone surface",kcli::KIND_CHOICE,"document|spreadsheet|presentation|markdown|pdf");
    flag(app,"width","Logical width, default 1280. Rendered width cannot exceed 4096 pixels",kcli::KIND_INTEGER);
    flag(app,"height","Logical height, default 800. Rendered height cannot exceed 4096 pixels",kcli::KIND_INTEGER);
    flag(app,"dpr","Pixel scale, default 1",kcli::KIND_CHOICE,"1|2");
    flag(app,"theme","Desktop theme, default light",kcli::KIND_CHOICE,"light|dark");
    flag(app,"locale","Interface language, default zh-CN",kcli::KIND_CHOICE,"zh-CN|en-US|zh|en");
    flag(app,"pdf-read-only","View one local PDF without editing or saving",kcli::KIND_SWITCH);
    flag(app,"reduce-motion","Disable desktop dialog animations",kcli::KIND_SWITCH);
    flag(app,"ribbon-collapsed","Collapse the stand-alone ribbon",kcli::KIND_SWITCH);
    flag(app,"gui","Launch the native window",kcli::KIND_SWITCH);
    flag(app,"gui-max-frames","Nonnegative frame limit for --gui. Zero means unlimited",kcli::KIND_INTEGER);
    flag(app,"probe-gpu","Report native graphics availability",kcli::KIND_SWITCH);
    flag(app,"init-room-tls","Provision a new TLS identity directory with --room-host");
    flag(app,"serve-room","Host a room with --open and --members using this journal");
    flag(app,"members","Path to the room member file");
    flag(app,"port-file","Write the bound room port to this file");
    flag(app,"room-port","Room port, 1 to 65535. Servers can use 0 to choose a free port",kcli::KIND_INTEGER);
    flag(app,"room-host","Remote TLS server identity or host name to provision");
    flag(app,"room-bind","Explicit server bind address. Requires --room-tls");
    flag(app,"room-tls","Server TLS identity directory");
    flag(app,"room-ca","Client trust anchor file");
    flag(app,"room-fetch","Fetch the source to a new --open path over TLS",kcli::KIND_SWITCH);
}

fn selected(app: const kcli::AppSpec&, words: const u8[:][:]) -> bool {
    for word in words {
        if word == "--json" { continue; }
        if !starts_with(word,"--") { return false; }
        let end = find(word,"=");
        let name = if end < 0 { word[2..] } else { word[2..end] };
        return kcli::find_flag_by_name(app,0,name) >= 0;
    }
    return words.len == 0;
}
