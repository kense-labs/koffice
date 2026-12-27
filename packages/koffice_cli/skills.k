// Keep guidance available to standalone executables. A filesystem path is
// advertised only when the packaged companion matches the embedded content.
namespace office_cli;
import path;

const PRIMARY_SKILL: const u8[:] = "koffice-native";
const SKILL_NAMES: const u8[:] = "koffice-native koffice-collab koffice-formulas koffice-pdf";
const WORKSHEETS: const u8[:] = "references/worksheets.md";

fn skill_doc(name: const u8[:]) -> const u8[:] {
    if name == PRIMARY_SKILL { return embed_file("../../assets/skills/koffice-native/SKILL.md"); }
    if name == "koffice-collab" { return embed_file("../../assets/skills/koffice-collab/SKILL.md"); }
    if name == "koffice-formulas" { return embed_file("../../assets/skills/koffice-formulas/SKILL.md"); }
    if name == "koffice-pdf" { return embed_file("../../assets/skills/koffice-pdf/SKILL.md"); }
    return "";
}

fn skill_title(name: const u8[:]) -> const u8[:] {
    if name == PRIMARY_SKILL { return "KOffice Native OOXML"; }
    if name == "koffice-collab" { return "KOffice Yjs v1 Collaboration"; }
    if name == "koffice-formulas" { return "KOffice Spreadsheet Formulas"; }
    return "KOffice PDF & Evidence Overlay";
}

fn skill_reference(name: const u8[:]) -> const u8[:] {
    if name == PRIMARY_SKILL { return embed_file("../../assets/skills/koffice-native/references/worksheets.md"); }
    return "";
}

fn skill_path(root: const u8[:], name: const u8[:], value: u8[>..]&) -> bool {
    if root.len == 0 { return false; }
    path::join3(root,name,"SKILL.md",value);
    let guide = skill_doc(name);
    var disk: u8[>..] = [];
    if stat_size(value[..],false) != guide.len || !read_file(value[..],disk) || disk[..] != guide { return false; }
    let ref = skill_reference(name);
    if ref.len == 0 { return true; }
    var doc: u8[>..] = [];
    path::join3(root,name,WORKSHEETS,doc);
    disk.clear();
    return stat_size(doc[..],false) == ref.len && read_file(doc[..],disk) && disk[..] == ref;
}

fn skill_info(root: const u8[:], name: const u8[:], out: u8[>..]&) {
    format(out,"{\"name\":\"",name,"\",\"title\":");
    json::format_string(out,skill_title(name));
    out.append(",\"description\":");
    var desc: u8[>..] = [];
    for line in split(skill_doc(name),'\n') {
        if starts_with(line,"description: ") { desc.append(line[13..]); break; }
    }
    json::format_string(out,desc[..]);
    out.append(",\"path\":");
    var file: u8[>..] = [];
    if skill_path(root,name,file) { json::format_string(out,file[..]); }
    else { out.append("null"); }
}

fn cmd_skills(pos: const u8[:][:], full: bool, as_json: bool) -> i64 {
    let sub = pos[1];
    var base: u8[>..] = [];
    var root: u8[>..] = [];
    if resource_dir(base) { path::join(base[..],"skills",root); }
    var data: u8[>..] = [];
    var human: u8[>..] = [];
    if sub == "list" {
        data.append("{\"skills\":[");
        for id in split(SKILL_NAMES,' ') {
            if human.len > 0 { human.push('\n'); data.push(','); }
            format(human,id,"  ",skill_title(id));
            skill_info(root[..],id,data);
            data.push('}');
        }
        data.append("]}");
        emit_ok(as_json,human[..],data[..]);
        return 0;
    }
    let name = if pos.len > 2 { pos[2] } else { "" };
    let content = skill_doc(name);
    if pos.len > 2 && content.len == 0 {
        return emit_err(as_json,"use.office.skill_not_found","Unknown packaged skill. Run koffice skills list");
    }
    if sub == "path" {
        for id in split(SKILL_NAMES,' ') {
            if name.len > 0 && name != id { continue; }
            var file: u8[>..] = [];
            if !skill_path(root[..],id,file) {
                return emit_err(as_json,"use.office.skills_missing","Companion files are unavailable. Use skills get NAME --full");
            }
        }
        if name.len == 0 { human.append(root[..]); }
        else { path::join(root[..],name,human); }
        data.append("{\"path\":");
        json::format_string(data,human[..]);
        data.push('}');
    } else {
        let ref = skill_reference(name);
        skill_info(root[..],name,data);
        format(data,",\"action\":\"",sub,"\",\"version\":\"",VERSION,"\"");
        if sub == "get" {
            human.append(content);
            if full && ref.len > 0 { format(human,"\n## ",WORKSHEETS,"\n\n",ref); }
            format(data,",\"full\":",full,",\"content\":");
            json::format_string(data,human[..]);
            data.push('}');
        } else if sub == "manifest" {
            let digest = sha256_hex(content);
            format(human,name,"\nSKILL.md ",content.len," bytes sha256 ",digest[..]);
            format(data,",\"contentBytes\":",content.len,",\"contentSha256\":\"",digest[..],"\",\"references\":[");
            if ref.len > 0 {
                let hash = sha256_hex(ref);
                format(human,"\n",WORKSHEETS," ",ref.len," bytes sha256 ",hash[..]);
                format(data,"{\"name\":\"",WORKSHEETS,"\",\"bytes\":",ref.len,",\"sha256\":\"",hash[..],"\"}");
            }
            data.append("]}");
        } else { return emit_err(as_json,"use.cli.invalid_usage","Unknown skills command"); }
    }
    emit_ok(as_json,human[..],data[..]);
    return 0;
}
