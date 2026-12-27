// Build and validate the new dependency graph on a staged OPC package.
// The original workbook and its children remain available for all reads.
namespace xlsx_ops;
import std;
import encoding.xml;
import koffice_docx;
import koffice_opc;
import koffice_xml;
import .sheet_copy_graph;
import .sheet_copy_formulas;

fn copied_content_types(book: const opc::Book&, graph: const SheetGraph&, out: u8[>..]&) -> bool {
    let types = opc::read(book,"[Content_Types].xml");
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(types,"Override",2,spans) { return false; }
    for span in spans {
        let fragment = types[span.start..span.end];
        let path = xml_dom::get_attr(ooxml::validation_attrs(fragment),"PartName");
        let index = opc::index(book,path[..]);
        if index < 0 { continue; }
        let slot = graph.slots[index];
        if slot > 0 && !copy_attribute(fragment,"PartName",str("/",copied_path(graph,slot))[..],out) { return false; }
    }
    return true;
}

fn write_sheet_graph(book: const opc::Book&, stage: opc::Book&, graph: const SheetGraph&,
                     refs: const SheetReferences&) -> const u8[:] {
    var table_count = 0;
    for item,i in graph.parts {
        let src = opc::read(book,opc::name(book,item.source));
        let dest = copied_path(graph,i);
        if src.len == 0 { return COPY_INVALID; }
        if item.kind == COPY_SHEET || item.kind == COPY_TABLE || item.kind == COPY_CHART {
            var renamed: u8[>..] = [];
            var edited: u8[>..] = [];
            if item.kind == COPY_TABLE {
                if !copy_table_identity(src,i,refs,renamed) { return COPY_INVALID; }
                table_count++;
            }
            let data = if item.kind == COPY_TABLE { renamed[..] } else { src };
            if !rewrite_sheet_xml(data,refs,edited) { return COPY_FORMULA; }
            if !xml_dom::validate(edited[..]) || !opc::set_part(stage,dest,edited[..]) { return COPY_INVALID; }
        } else if !opc::set_part(stage,dest,src) { return COPY_INVALID; }
    }
    let dest = copied_path(graph,0);
    var parts = ooxml::TableParts { .. };
    if !ooxml::read_table_parts(stage,dest,parts) || parts.items.len != table_count { return COPY_INVALID; }
    for i in parts.items.len {
        var table = ooxml::Table { .. };
        var filter = ooxml::AutoFilter { .. };
        if !ooxml::read_table(opc::read(stage,ooxml::table_part(parts,i)),table,filter) { return COPY_INVALID; }
    }
    return "";
}

fn copy_worksheet(book: const opc::Book&, stage: opc::Book&, sheets: const ooxml::SheetList&, source: i64,
                  target: const u8[:], name: const u8[:], at: i64, adjusted: const u8[:],
                  wb: u8[>..]&, types: u8[>..]&) -> const u8[:] {
    var graph = SheetGraph { .. };
    let planned = plan_sheet_copy(book,stage,ooxml::sheet_part(sheets,source),target,graph);
    if planned.len > 0 { return planned; }
    if !copied_content_types(book,graph,types) { return COPY_INVALID; }
    var names = ooxml::NamedRanges { .. };
    let issue = ooxml::read_named_ranges(book,sheets,names);
    if issue.len > 0 { return issue; }
    var refs = SheetReferences { .. };
    refs.old.append(ooxml::sheet_name(sheets,source));
    refs.name.append(name);
    let identity = plan_copy_tables(book,graph,names,refs);
    if identity.len > 0 { return identity; }
    var extra: u8[>..] = [];
    let error = copy_sheet_names(opc::read(book,"xl/workbook.xml"),names,refs,source,at,extra);
    if error.len > 0 { return error; }
    var workbook: u8[>..] = [];
    if extra.len > 0 {
        var group: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(adjusted,"definedNames",2,group) || group.len != 1 { return COPY_INVALID; }
        let end = group[0].inner_end;
        format(workbook,adjusted[..end],extra[..],adjusted[end..]);
    } else { workbook.append(adjusted); }
    if !mark_import_recalc(workbook[..],wb) { return COPY_INVALID; }
    return write_sheet_graph(book,stage,graph,refs);
}
