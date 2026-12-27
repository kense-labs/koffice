// Emit cells before structural edits and workbook names after all sheet edits.
namespace office_dump;
import std;
import json;
import encoding.xml;
import koffice_xml;
import koffice_opc;
import .semantic;
import .dump_rules;
import .sheet_sort;
import .dump_arrays;

// A blank workbook can reproduce its first custom date style and differential
// rules. The final package comparison also checks the inherited font and styles.
struct ReplayFormats {
    count: i64 = 0,
    date: i64 = -1,
}

fn replay_formats(src: const u8[:], formats: ReplayFormats&) -> bool {
    if src.len == 0 { return true; }
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"cellXfs",2,spans) || spans.len != 1 { return false; }
    let xfs = src[spans[0].start..spans[0].end];
    if !xml_dom::find_spans_at_depth(xfs,"xf",2,spans) { return false; }
    formats.count = spans.len;
    if spans.len != 2 || spans[1].inner_start != spans[1].end { return true; }
    let xf = xfs[spans[1].start..spans[1].end];
    for key in split("fontId borderId fillId xfId",' ') {
        if ooxml::element_attr(xf,key)[..] != "0" { return true; }
    }
    let id = ooxml::element_attr(xf,"numFmtId");
    let n,ok = parse_int(id[..]);
    if !ok || n < 164 || !xml_dom::find_spans_at_depth(src,"numFmt",3,spans) || spans.len != 1 { return true; }
    let custom = src[spans[0].start..spans[0].end];
    if ooxml::element_attr(custom,"numFmtId")[..] == id[..] &&
       ooxml::element_attr(custom,"formatCode")[..] == "yyyy-mm-dd" { formats.date = 1; }
    return true;
}

fn sheet_cells(src: const u8[:], sheet: const u8[:], plan: Plan&, cached: bool&,
               formats: ReplayFormats = ReplayFormats { .. }) -> bool {
    var cells: xml_dom::Span[>..] = [];
    var formulas: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"c",4,cells) { return false; }
    var spills: SpillCell[>..] = [];
    if !spill_index(src,cells[..],sheet,plan,spills) { return false; }
    var dates: xml_dom::Span[>..] = [];
    var value: u8[>..] = [];
    var address: u8[>..] = [];
    var pool: u8[>..] = [];
    var offsets: i64[>..] = [];
    for span in cells {
        let cell = src[span.start..span.end];
        if !ooxml::extract_cell_value(cell,pool[..],offsets[..],offsets[..],value,address) { return false; }
        let attrs = ooxml::validation_attrs(cell);
        let kind = xml_dom::get_attr(attrs,"t","n");
        let path = str(sheet,"/",address[..]);
        if !xml_dom::find_spans_at_depth(cell,"f",2,formulas) || formulas.len > 1 { return false; }
        let formula = formulas.len == 1;
        let style,valid = parse_int(xml_dom::get_attr(attrs,"s","0")[..]);
        if !valid || style < 0 || (style > 0 && style >= formats.count) {
            plan.style_invalid = true;
            plan.path.append(path[..]);
            return false;
        }
        if spill_child(spills[..],address[..]) {
            if formula { plan.path.append(path[..]); return false; }
            continue;
        }
        if (kind[..] != "inlineStr" && kind[..] != "n" && kind[..] != "b" && !formula) ||
           (style != 0 && style != formats.date) {
            plan.path.append(path[..]);
            return false;
        }
        if !formula && value.len == 0 && kind[..] == "n" { continue; }
        if style == formats.date { dates.push(span); }
        if !start(plan,"set-cell-value") { return false; }
        field(plan.mutations,"path",path[..]);
        plan.mutations.append(",\"value\":{");
        if formula {
            let f = formulas[0];
            if value.len > 0 { cached = true; }
            value.clear();
            if !xml::unescape(cell[f.inner_start..f.inner_end],value) { return false; }
            field(plan.mutations,"type","formula");
            field(plan.mutations,"expression",value[..]);
        } else if kind[..] == "b" {
            format(plan.mutations,"\"type\":\"boolean\",\"value\":",value[..] == "true");
        } else {
            field(plan.mutations,"type",if kind[..] == "n" { "number" } else { "text" });
            field(plan.mutations,"value",value[..]);
        }
        plan.mutations.append("}}");
    }
    var merges: ooxml::CellRect[>..] = [];
    if !ooxml::read_merges(src,merges) { return false; }
    for area in merges {
        if !start(plan,"merge-cells") { return false; }
        field(plan.mutations,"path",str(sheet,"/",ooxml::rect_ref(area,true)[..])[..]);
        plan.mutations.push('}');
    }
    for date in dates {
        let address = ooxml::element_attr(src[date.start..date.end],"r");
        if !start(plan,"set-cell-format") { return false; }
        field(plan.mutations,"path",str(sheet,"/",address[..])[..]);
        plan.mutations.append(",\"format\":{\"numberFormat\":\"yyyy-mm-dd\"}}");
    }
    return true;
}

fn sheet_names(book: const opc::Book&, sheets: const ooxml::SheetList&, plan: Plan&) -> bool {
    var names = ooxml::NamedRanges { .. };
    if ooxml::read_named_ranges(book,sheets,names).len > 0 { return false; }
    for i in names.items.len {
        var item = ooxml::NamedValue { .. };
        ooxml::named_record(names,sheets,i,item);
        if ooxml::named_reserved(item.name[..]) {
            plan.path.append(ooxml::named_path(item.name[..],item.scope[..])[..]);
            return false;
        }
        if !start(plan,"add-named-range") { return false; }
        plan.mutations.append(",\"namedRange\":{");
        field(plan.mutations,"name",item.name[..]);
        field(plan.mutations,"ref",item.reference[..]);
        if item.local >= 0 { field(plan.mutations,"scope",item.scope[..]); }
        if item.has_comment { field(plan.mutations,"comment",item.comment[..]); }
        if item.volatile { plan.mutations.append(",\"volatile\":true"); }
        plan.mutations.append("}}");
    }
    return true;
}

fn filter_columns(filter: const ooxml::AutoFilter&, key: const u8[:], out: u8[>..]&) {
    if filter.columns.len == 0 { return; }
    format(out,",\"",key,"\":[");
    for column,i in filter.columns {
        if i > 0 { out.push(','); }
        let kind = column.kind[..];
        format(out,"{\"column\":",column.column,",\"criteria\":{");
        field(out,"type",kind);
        if kind == "values" {
            out.append(",\"values\":[");
            for j in column.count {
                if j > 0 { out.push(','); }
                json::format_string(out,ooxml::filter_value(filter,column.first+j));
            }
            out.push(']');
            format(out,",\"includeBlanks\":",column.blanks);
        } else if kind == "dynamic" {
            for pair in split(ooxml::FILTER_DYNAMIC,' ') {
                let colon = find(pair,":");
                if column.dynamic[..] == pair[colon+1..] { field(out,"kind",pair[..colon]); break; }
            }
        } else if column.count == 2 {
            field(out,"lower",ooxml::filter_value(filter,column.first));
            field(out,"upper",ooxml::filter_value(filter,column.first+1));
        } else if column.count == 1 { field(out,"value",ooxml::filter_value(filter,column.first)); }
        else if column.amount > 0 {
            format(out,if ends_with(kind,"-percent") { ",\"percent\":" } else { ",\"count\":" },column.amount);
        }
        out.append("}}");
    }
    out.push(']');
}

fn sheet_tables(book: const opc::Book&, part: const u8[:], sheet: const u8[:], plan: Plan&) -> bool {
    var parts = ooxml::TableParts { .. };
    if !ooxml::read_table_parts(book,part,parts) { return false; }
    for j in parts.items.len {
        var table = ooxml::Table { .. };
        var filter = ooxml::AutoFilter { .. };
        if !ooxml::read_table(opc::read(book,ooxml::table_part(parts,j)),table,filter) || !table.mutable || table.unknown {
            format(plan.path,sheet,"/table[",j+1,"]");
            return false;
        }
        if !start(plan,"add-spreadsheet-table") { return false; }
        field(plan.mutations,"sheet",sheet);
        plan.mutations.append(",\"table\":{");
        field(plan.mutations,"name",table.name[..]);
        if table.name[..] != table.display_name[..] { field(plan.mutations,"displayName",table.display_name[..]); }
        field(plan.mutations,"range",table.refs[..]);
        plan.mutations.append(",\"columns\":[");
        for i in table.columns.len {
            if i > 0 { plan.mutations.push(','); }
            plan.mutations.push('{');
            field(plan.mutations,"name",ooxml::table_column(table,i));
            plan.mutations.push('}');
        }
        plan.mutations.push(']');
        filter_columns(filter,"filters",plan.mutations);
        let family = ooxml::table_style_family(table.style[..]);
        format(plan.mutations,",\"headerRow\":",table.header_row,",\"totalsRow\":",table.totals_row,",\"style\":{");
        field(plan.mutations,"family",family);
        if family != "none" {
            let n,_ = parse_int(table.style[10+family.len..]);
            format(plan.mutations,",\"number\":",n);
        }
        format(plan.mutations,"},\"showFirstColumn\":",table.show_first_column,",\"showLastColumn\":",table.show_last_column,
               ",\"showRowStripes\":",table.show_row_stripes,",\"showColumnStripes\":",table.show_column_stripes,"}}");
    }
    return true;
}

fn sheet_sort(src: const u8[:], sheet: const u8[:], plan: Plan&) -> bool {
    var states: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"sortState",2,states) || states.len > 1 { return false; }
    if states.len == 0 { return true; }
    var sort = ooxml::SortPlan { .. };
    let state = src[states[0].start..states[0].end];
    if !ooxml::read_sort_state(state,sort) || !start(plan,"sort-spreadsheet-range") { return false; }
    field(plan.mutations,"path",str(sheet,"/",ooxml::element_attr(state,"ref")[..])[..]);
    plan.mutations.append(",\"sort\":{\"keys\":[");
    for key,i in sort.keys {
        if i > 0 { plan.mutations.push(','); }
        var column: u8[>..] = [];
        ooxml::col_to_letters(key.col,column);
        format(plan.mutations,"{\"column\":\"",column[..],"\",\"direction\":\"",
               if key.asc { "ascending" } else { "descending" },"\"}");
    }
    format(plan.mutations,"],\"header\":",sort.header,",\"caseSensitive\":",sort.sensitive,"}}");
    return true;
}

fn spreadsheet(book: const opc::Book&, plan: Plan&) -> bool {
    var sheets = ooxml::SheetList { .. };
    if !ooxml::list_sheets(book,sheets) || sheets.items.len == 0 { return false; }
    var formats = ReplayFormats { .. };
    if !replay_formats(opc::read(book,"xl/styles.xml"),formats) { return false; }
    var cached = false;
    for i in sheets.items.len {
        let name = ooxml::sheet_name(sheets,i);
        let sheet = str("/",name);
        if i > 0 {
            if !start(plan,"add-worksheet") { return false; }
            field(plan.mutations,"name",name);
            plan.mutations.push('}');
        } else if name != "Sheet1" {
            if !start(plan,"rename-worksheet") { return false; }
            field(plan.mutations,"path","/Sheet1");
            field(plan.mutations,"name",name);
            plan.mutations.push('}');
        }
        let part = ooxml::sheet_part(sheets,i);
        let src = opc::read(book,part);
        if !sheet_cells(src,sheet[..],plan,cached,formats) || !sheet_rules(book,src,sheet[..],plan) { return false; }
        var filter = ooxml::AutoFilter { .. };
        if !ooxml::read_filter(src,filter) || !filter.mutable || filter.unknown {
            format(plan.path,sheet[..],"/autofilter");
            return false;
        }
        if filter.refs.len > 0 {
            if !start(plan,"add-spreadsheet-auto-filter") { return false; }
            field(plan.mutations,"sheet",sheet[..]);
            plan.mutations.append(",\"filter\":{");
            field(plan.mutations,"range",filter.refs[..]);
            filter_columns(filter,"columns",plan.mutations);
            plan.mutations.append("}}");
        }
        var view = ooxml::SheetView { .. };
        if ooxml::sheet_view(src,view).len > 0 { return false; }
        if view.pane.end > 0 {
            var pane = ooxml::FrozenPane { .. };
            if !ooxml::frozen_values(src,view,pane) || !start(plan,"set-spreadsheet-frozen-pane") {
                format(plan.path,sheet[..],"/freeze");
                return false;
            }
            field(plan.mutations,"sheet",sheet[..]);
            format(plan.mutations,",\"pane\":{\"frozenRows\":",pane.rows,",\"frozenColumns\":",pane.cols);
            field(plan.mutations,"topLeftCell",pane.top[..]);
            plan.mutations.append("}}");
        }
        if !sheet_tables(book,part,sheet[..],plan) { return false; }
        if !sheet_sort(src,sheet[..],plan) {
            format(plan.path,sheet[..],"/sort");
            return false;
        }
    }
    if !sheet_names(book,sheets,plan) { return false; }
    if cached {
        if !start(plan,"recalculate-spreadsheet-formulas") { return false; }
        plan.mutations.push('}');
    }
    return true;
}
