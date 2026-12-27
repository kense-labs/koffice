namespace office_cli;
import std;
import koffice_docx;
import koffice_opc;

fn comment_command(book: opc::Book&, cmd: const u8[:], file: const u8[:], target: const u8[:],
                   argv: const u8[:][:], output: const u8[:], as_json: bool) -> i64 {
    let add = cmd == "add";
    let usage = "use.cli.invalid_usage";
    var edit = ooxml::CommentEdit { .. };
    for i in (argv.len/2) {
        let name = argv[2*i];
        let value = argv[2*i+1];
        if (add && name == "type") || name == "output" { continue; }
        if name == "text" {
            if value.len == 0 { return emit_err(as_json,"use.office.comment_text_invalid","Comment text cannot be empty"); }
            edit.text.append(value);
        } else if name == "author" { edit.author.append(value); }
        else if name == "initials" { edit.initials.append(value); }
        else if name == "x-emu" || name == "y-emu" {
            let n,valid = parse_int(value);
            if !valid || n < -2147483648 || n > 2147483647 { return emit_err(as_json,usage,"Expected signed 32-bit coordinates"); }
            if name == "x-emu" { edit.x = n; } else { edit.y = n; }
            edit.positioned = true;
        } else { return emit_err(as_json,usage,str("Unexpected --",name," for a comment")); }
    }
    if add && (edit.author.len == 0 || edit.text.len == 0) {
        return emit_err(as_json,usage,"Adding a comment requires --author and --text");
    }
    if has_flag(argv,"--x-emu") != has_flag(argv,"--y-emu") {
        return emit_err(as_json,usage,"Specify both --x-emu and --y-emu for a slide comment");
    }
    var path: u8[>..] = [];
    var node: u8[>..] = [];
    let error = ooxml::edit_comment(book,cmd,target,edit,path);
    if error.len > 0 { return emit_err(as_json,error,"Cannot apply the comment to this target"); }
    if !ooxml::get_node_json(book,path[..],0,node) {
        return emit_err(as_json,"use.office.comment_part_invalid","Could not read the edited comment");
    }
    return save_node_edit(book,cmd,if add { "add-comment" } else { "set-comment" },file,target,path[..],node[..],output,as_json);
}

fn picture_command(book: opc::Book&, file: const u8[:], parent: const u8[:], argv: const u8[:][:],
                   output: const u8[:], as_json: bool) -> i64 {
    let usage = "use.cli.invalid_usage";
    var image = ooxml::OfficeImage { .. };
    for i in (argv.len/2) {
        let name = argv[2*i];
        let value = argv[2*i+1];
        if name == "type" || name == "output" || name == "input" { continue; }
        if name == "name" { image.name.append(trim(value)); }
        else if name == "alt" { image.alt.append(value); }
        else if name == "width" || name == "height" {
            let n,valid = parse_int(value);
            if !valid || n < 0 || n > 4294967295 { return emit_err(as_json,usage,"Expected unsigned image dimensions"); }
            if name == "width" { image.width = n; } else { image.height = n; }
        } else { return emit_err(as_json,usage,str("Unexpected --",name," for a picture")); }
    }
    let input = flag_val(argv,"--input");
    if input.len == 0 { return emit_err(as_json,usage,"A picture requires --input <image>"); }
    let kind = stat_kind(input,false);
    if kind == 0 { return emit_err(as_json,"use.office.image_input_open_failed","Image file not found"); }
    if kind != 1 { return emit_err(as_json,"use.office.image_input_invalid","Expected a regular image file"); }
    let opened = with_read_file(input) { read =>
        while image.data.len <= opc::MAX_FILE {
            let n = read(image.data,min(65536,opc::MAX_FILE+1-image.data.len));
            if n < 0 { return emit_err(as_json,"use.office.image_input_read_failed","Cannot read image"); }
            if n == 0 { break; }
        }
    };
    if !opened { return emit_err(as_json,"use.office.image_input_open_failed","Cannot open image"); }
    if image.data.len > opc::MAX_FILE { return emit_err(as_json,"use.office.image_input_too_large","Image exceeds package size limit"); }
    var path: u8[>..] = [];
    var receipt: u8[>..] = [];
    var node: u8[>..] = [];
    let error = ooxml::add_picture(book,parent,image,path,receipt);
    if error.len > 0 { return emit_err(as_json,error,"Cannot embed this image at the requested location"); }
    if !ooxml::get_node_json(book,path[..],0,node) {
        return emit_err(as_json,ooxml::IMAGE_INVALID,"Cannot read the inserted picture");
    }
    return save_node_edit(book,"add","add-image",file,parent,path[..],node[..],output,as_json,receipt[..]);
}
