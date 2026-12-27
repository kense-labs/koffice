import std;
import json;
import koffice_docx;
import koffice_opc;
import koffice_pptx;
import koffice_xml;

fn test_slide_table_paths_only_select_canonical_physical_positions() {
    var path = ooxml::SlideTablePath { .. };
    assert(ooxml::slide_table_path("/slide[2]/table[3]/tr[4]/tc[5]",path));
    assert(path.slide==2 && path.table==3 && path.row==4 && path.cell==5 && path.col==0);
    assert(ooxml::slide_table_path("/slide[2]/table[3]/col[4]",path));
    assert(path.col==4 && path.row==0 && path.cell==0);
    assert(ooxml::slide_table_path("/slide[1]/table[1]",path));
    assert(path.col==0 && path.row==0 && path.cell==0);
    let bad: const u8[:][7] = ["/slide[0]/table[1]","/slide[1]/table[01]","/slide[1]/table[1]/tc[1]",
        "/slide[1]/table[1]/col[1]/tc[2]","/slide[1]/table[1]/tr[2]/","/slide[1]//table[1]","/slide[1]/table[1]/tr[2]/tc[0]"];
    for value in bad { assert(!ooxml::slide_table_path(value,path)); }
}

fn test_slide_table_frames_skip_charts_and_nested_extension_tables() {
    let source = "<p:sld><p:cSld><p:spTree><p:graphicFrame><a:graphic><a:graphicData><c:chart/><v:ext><v:tbl/></v:ext></a:graphicData></a:graphic></p:graphicFrame><p:graphicFrame><a:graphic><a:graphicData><a:tbl/></a:graphicData></a:graphic></p:graphicFrame></p:spTree></p:cSld></p:sld>";
    var frames: xml_dom::Span[>..] = [];
    assert(ooxml::slide_table_frames(source,frames) && frames.len==1);
    assert(ooxml::slide_frame_table(source[frames[0].start..frames[0].end])=="<a:tbl/>");
}

fn test_slide_table_grid_explicit_and_compact_merges() {
    let table = "<tbl><tr><tc gridSpan=\"2\" rowSpan=\"2\"/><tc hMerge=\"1\"/><tc/></tr><tr><tc/></tr></tbl>";
    var grid = ooxml::SlideGrid { .. };
    assert(ooxml::read_slide_grid(table,grid) && grid.columns == 3);
    assert(grid.cells[0].width == 2 && grid.cells[1].anchor == 0);
    assert(grid.cells[3].ordinal == 1 && grid.cells[3].column == 3);
    let bad: const u8[:][4] = ["<tbl><tr><tc vMerge=\"1\"/></tr></tbl>","<tbl><tr><tc rowSpan=\"2\"/></tr></tbl>",
        "<tbl><tr><tc gridSpan=\"1000001\"/></tr></tbl>","<tbl><tr><tc gridSpan=\"2\"/><tc vMerge=\"true\"/></tr></tbl>"];
    for src in bad {
        var invalid = ooxml::SlideGrid { .. };
        assert(!ooxml::read_slide_grid(src,invalid));
    }
}

fn test_slide_table_get_query_and_limited_results() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_PRESENTATION,book));
    var path: u8[>..] = [];
    var node: u8[>..] = [];
    assert(ooxml_edit::add_slide(book,path,node));
    let src = "<sld><cSld><spTree><sp><txBody><p><r><t>First</t></r></p></txBody></sp><graphicFrame><nvGraphicFramePr><cNvPr id=\"3\" name=\"Data\"/></nvGraphicFramePr><graphic><graphicData><tbl><tblGrid><gridCol w=\"345\"/><gridCol w=\"789\"/></tblGrid><tr><tc><txBody><p><r><t>Name</t></r></p></txBody></tc><tc/></tr><tr><tc/><tc/></tr></tbl></graphicData></graphic></graphicFrame><sp><txBody><p><r><t>Last</t></r></p></txBody></sp></spTree></cSld></sld>";
    assert(opc::set_part(book,"ppt/slides/slide1.xml",src));
    assert(ooxml::get_node_json(book,"/",2,node));
    assert(find(node[..],"First\\nName\\t\\n\\t\\nLast")>0);
    let table = find(node[..],"/slide[1]/table[1]");
    assert(find(node[..],"/slide[1]/shape[1]") < table && table < find(node[..],"/slide[1]/shape[2]"));
    assert(find(node[..],"/tr[1]")<0);
    assert(ooxml::get_node_json(book,"/slide[1]/table[1]",4,node));
    assert(find(node[..],"Name\\t\\n\\t")>0 && find(node[..],"/paragraph[1]/run[1]")>0);
    assert(ooxml::get_node_json(book,"/slide[1]/table[1]/col[2]",0,node));
    assert(find(node[..],"\"widthEmu\":\"789\"")>0);
    assert(!ooxml::get_node_json(book,"/slide[1]/table[1]/tr[1]/tc[3]",0,node));
    var total = 0;
    assert(ooxml::query_json(book,"tc[column=1]",1,node,total));
    assert(total==2 && find(node[..],"Name")>0 && find(node[..],"/tr[2]")<0);
    assert(ooxml::query_json(book,"cell[text=name][row=1]",5,node,total) && total==1);
    assert(ooxml::query_json(book,"tbl[columns=2][name=Data]",5,node,total) && total==1);
    assert(ooxml::query_json(book,"col",5,node,total) && total==0);
}

fn test_slide_table_dump_separates_title_cell_and_resized_width() {
    var book = opc::Book { .. };
    assert(office_dump::blank(opc::KIND_PRESENTATION,book));
    assert(slide_save::apply(book,true,0,"A & B"));
    var path: u8[>..] = [];
    assert(slide_tables::insert(book,"/slide[1]",2,7,path)=="");
    assert(ooxml::slide_column_width(7,0)==1175657 && ooxml::slide_column_width(7,6)==1175658);
    let cell = "/slide[1]/table[1]/tr[2]/tc[7]";
    let column = "/slide[1]/table[1]/col[2]";
    let text = "报告 <Q4> & \"A\" \\";
    let edit = slide_tables::Edit { kind:slide_tables::SET_TEXT,text:text,.. };
    assert(slide_tables::apply(book,cell,edit,path)=="");
    let resize = slide_tables::Edit { kind:slide_tables::SET_WIDTH,width:2100000,.. };
    assert(slide_tables::apply(book,column,resize,path)=="");
    var plan = office_dump::Plan { .. };
    assert(office_dump::collect(book,plan)=="" && plan.count==4);
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let root,issue = json::parse(plan.mutations[..],nodes,decoded);
    assert(issue.len==0);
    guard root else { assert(false); return; }
    var i = 0;
    json::each(root) { op =>
        let operation = office_dump::string(op,"operation");
        if i==0 { assert(operation=="add-slide" && office_dump::string(op,"title")=="A & B"); }
        if i==1 { assert(operation=="add-table" && office_dump::number(op,"columns")==7); }
        if i==2 {
            assert(operation=="set-text" && office_dump::string(op,"path")==cell);
            assert(office_dump::string(op,"text")==text);
        }
        if i==3 {
            assert(operation=="set-table-column-width" && office_dump::string(op,"path")==column);
            assert(office_dump::number(op,"widthEmu")==2100000);
        }
        i++;
    }
    assert(i==4);
}
