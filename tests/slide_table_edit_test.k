import std;
import koffice_opc;
import koffice_docx;
import koffice_pptx;
import koffice_xml;

const TABLE: const u8[:] = "/slide[1]/table[1]";
const PART: const u8[:] = "ppt/slides/slide1.xml";

fn start(book: opc::Book&) {
    var data: u8[>..] = [];
    assert(markup::create_blank_pptx(data) && opc::open(data[..],book));
    assert(slide_save::apply(book,true,0,"演示") && slide_save::apply(book,true,0,"未修改"));
    var path: u8[>..] = [];
    assert(slide_tables::insert(book,"/slide[1]",2,2,path) == "");
    assert(path[..] == TABLE);
}

fn test_columns_and_extents() {
    var book = opc::Book { .. };
    start(book);
    let original = str(opc::read(book,"ppt/slides/slide2.xml"));
    var result: u8[>..] = [];
    let first = "/slide[1]/table[1]/tr[1]/tc[1]";
    let second = "/slide[1]/table[1]/col[2]";
    let fill = slide_tables::Edit { kind:slide_tables::SET_TEXT, text:"<&甲>", .. };
    assert(slide_tables::apply(book,first,fill,result) == "");
    assert(find(opc::read(book,PART),"&lt;&amp;甲&gt;") > 0);
    result.clear();
    var add = slide_tables::Edit { kind:slide_tables::ADD_COLUMN, text:"插入", .. };
    add.position.index = 1;
    assert(slide_tables::apply(book,TABLE,add,result) == "" && result[..] == second);
    assert(find(opc::read(book,PART),"cx=\"12344400\"") > 0);
    result.clear();
    let size = slide_tables::Edit { kind:slide_tables::SET_WIDTH, width:2000000, .. };
    assert(slide_tables::apply(book,second,size,result) == "");
    assert(find(opc::read(book,PART),"cx=\"10229600\"") > 0);
    let move = slide_tables::Edit { kind:slide_tables::MOVE, .. };
    result.clear();
    assert(slide_tables::apply(book,second,move,result) == "" && result[..] == "/slide[1]/table[1]/col[3]");
    assert(find(opc::read(book,PART),"w=\"2000000\"/></a:tblGrid>") > 0);
    assert(opc::read(book,"ppt/slides/slide2.xml") == original[..]);
}

fn test_unchanged_on_grid_failure() {
    var book = opc::Book { .. };
    start(book);
    let original = str(opc::read(book,PART));
    let bytes = book.buffer.len;
    var result: u8[>..] = [];
    let col = "/slide[1]/table[1]/col[1]";
    let row = "/slide[1]/table[1]/tr[1]";
    let cell = "/slide[1]/table[1]/tr[1]/tc[1]";
    assert(slide_tables::insert(book,"/slide[1]",5000,5000,result) == slide_tables::LIMIT);
    assert(slide_tables::insert(book,"/slide[1]",0,1,result) == "use.office.presentation_table_dimensions_invalid");
    let huge = slide_tables::Edit { kind:slide_tables::SET_WIDTH, width:slide_tables::MAX_EMU, .. };
    assert(slide_tables::apply(book,col,huge,result) == slide_tables::WIDTH);
    let narrow = slide_tables::Edit { kind:slide_tables::ADD_ROW, columns:1, .. };
    assert(slide_tables::apply(book,TABLE,narrow,result) == "use.office.presentation_table_row_grid_mismatch");
    let append = slide_tables::Edit { kind:slide_tables::ADD_CELL, .. };
    assert(slide_tables::apply(book,row,append,result) == "use.office.presentation_table_cell_grid_full");
    let remove = slide_tables::Edit { kind:slide_tables::REMOVE, .. };
    assert(slide_tables::apply(book,cell,remove,result) == "use.office.presentation_table_cell_grid_invalid");
    let bad = slide_tables::Edit { kind:slide_tables::SET_TEXT, text:"control\x03", .. };
    assert(slide_tables::apply(book,cell,bad,result) == slide_tables::INVALID);
    assert(book.buffer.len == bytes && opc::read(book,PART) == original[..]);
    let tc = find(original[..],"<a:tc>");
    let merged = str(original[..tc],"<a:tc gridSpan=\"2\">",original[tc+6..]);
    assert(opc::set_part(book,PART,merged[..]));
    assert(slide_tables::apply(book,row,remove,result) == slide_tables::MERGED);
    assert(slide_tables::apply(book,col,remove,result) == slide_tables::MERGED);
    let add = slide_tables::Edit { kind:slide_tables::ADD_COLUMN, .. };
    assert(slide_tables::apply(book,TABLE,add,result) == slide_tables::MERGED);
    assert(opc::read(book,PART) == merged[..]);
}

fn test_table_add_cell_to_short_row_and_remove_rows() {
    var book = opc::Book { .. };
    start(book);
    var result: u8[>..] = [];
    let original = str(opc::read(book,PART));
    let begin = find(original[..],"<a:tc>");
    let end = find(original[..],"</a:tc>")+7;
    let short = str(original[..begin],original[end..]);
    assert(opc::set_part(book,PART,short[..]));
    let row = "/slide[1]/table[1]/tr[1]";
    let remove = slide_tables::Edit { kind:slide_tables::REMOVE, .. };
    assert(slide_tables::apply(book,"/slide[1]/table[1]/col[1]",remove,result) == "use.office.presentation_table_grid_mismatch");
    let cell = slide_tables::Edit { kind:slide_tables::ADD_CELL, text:"新", .. };
    assert(slide_tables::apply(book,row,cell,result) == "" && result[..] == "/slide[1]/table[1]/tr[1]/tc[2]");
    assert(find(opc::read(book,PART),"<a:t>新</a:t>") > 0);
    result.clear();
    let add = slide_tables::Edit { kind:slide_tables::ADD_ROW, .. };
    assert(slide_tables::apply(book,TABLE,add,result) == "" && result[..] == "/slide[1]/table[1]/tr[3]");
    assert(find(opc::read(book,PART),"cy=\"1112520\"") > 0);
    for i in 0..2 {
        result.clear();
        assert(slide_tables::apply(book,row,remove,result) == "");
    }
    assert(find(opc::read(book,PART),"cy=\"370840\"") > 0);
    assert(slide_tables::apply(book,row,remove,result) == "use.office.presentation_last_table_row");
    assert(slide_tables::apply(book,TABLE,remove,result) == "");
    assert(find(opc::read(book,PART),"<p:graphicFrame") < 0);
}

fn test_native_cm_rounding() {
    let emu: i64[7] = [6465078,18,54,11250,33750,-1,9223372036854775807];
    let expected: const u8[:][7] = ["17.9585cm","0.0001cm","0.0001cm","0.0312cm","0.0938cm","-0.0000cm","25620477880152.1562cm"];
    for n,i in emu {
        let xml = str("<a:off x=\"",n,"\"/>");
        var props = ooxml::ViewProperties { .. };
        ooxml::drawing_cm(props,xml[..],"x","x");
        assert(props.fields.len == 1 && ooxml::field_value(props,props.fields[0]) == expected[i]);
    }
}

fn test_compact_vertical_merge_rejects_overfull_append() {
    var book = opc::Book { .. };
    start(book);
    let original = str(opc::read(book,PART));
    let first = find(original[..],"<a:tc>");
    let second = rfind(original[..],"<a:tr ");
    let begin = second+find(original[second..],"<a:tc>");
    let end = begin+find(original[begin..],"</a:tc>")+7;
    let compact = str(original[..first],"<a:tc rowSpan=\"2\">",original[first+6..begin],original[end..]);
    assert(opc::set_part(book,PART,compact[..]));
    var node: u8[>..] = [];
    assert(ooxml::get_node_json(book,TABLE,0,node));
    let append = slide_tables::Edit { kind:slide_tables::ADD_CELL, text:"X", .. };
    var result: u8[>..] = [];
    assert(slide_tables::apply(book,"/slide[1]/table[1]/tr[2]",append,result) == "use.office.batch_validation_failed");
    assert(opc::read(book,PART) == compact[..]);
}

fn test_cell_text_checks_inherited_and_rebound_namespaces() {
    var book = opc::Book { .. };
    start(book);
    let original = str(opc::read(book,PART));
    let cell = "/slide[1]/table[1]/tr[1]/tc[1]";
    let root = find(original[..],"<p:sld ")+7;
    let first = find(original[..],"<a:tc>");
    let at = first+find(original[first..],"<a:p>")+5;
    let before = str(original[..root],"xmlns:mc=\"http://schemas.openxmlformats.org/markup-compatibility/2006\" ",
                     "xmlns:v=\"urn:vendor\" mc:Ignorable=\"v\" xmlns:d=\"",markup::DRAW_NS,"\" ",original[root..at]);
    let edit = slide_tables::Edit { kind:slide_tables::SET_TEXT, text:"New", .. };
    var result: u8[>..] = [];
    let run = "<d:r><d:t>VISIBLE</d:t></d:r>";
    let foreign = str(before[..],"<v:r><v:t>PRIVATE</v:t></v:r>",run,original[at..]);
    assert(opc::set_part(book,PART,foreign[..]));
    assert(slide_tables::apply(book,cell,edit,result) == slide_tables::INVALID);
    assert(opc::read(book,PART) == foreign[..]);
    let rebound = str(before[..],run,"<a:r><a:t xmlns:a=\"urn:vendor\">PRIVATE</a:t></a:r>",original[at..]);
    assert(opc::set_part(book,PART,rebound[..]));
    assert(slide_tables::apply(book,cell,edit,result) == slide_tables::INVALID);
    assert(opc::read(book,PART) == rebound[..]);
    let nested = str(before[..],"<d:r><d:t>VISIBLE<v:other>PRIVATE</v:other></d:t></d:r>",original[at..]);
    assert(opc::set_part(book,PART,nested[..]));
    assert(slide_tables::apply(book,cell,edit,result) == slide_tables::INVALID);
    assert(opc::read(book,PART) == nested[..]);
    let safe = str(before[..],"<v:other>PRIVATE</v:other>",run,original[at..]);
    assert(opc::set_part(book,PART,safe[..]));
    assert(slide_tables::apply(book,cell,edit,result) == "");
    assert(find(opc::read(book,PART),"<v:other>PRIVATE</v:other><d:r><d:t>New</d:t></d:r>") > 0);
}
