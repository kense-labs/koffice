import std;
import koffice_docx;
import koffice_opc;
import koffice_xlsx;

fn test_filter_read_sparse_offsets() {
    var filter = ooxml::AutoFilter { .. };
    assert(ooxml::read_filter("""
      <worksheet><autoFilter ref="D2:H8">
        <filterColumn colId="1"><filters blank="1"><filter val="one"/><filter val="two"/></filters></filterColumn>
        <filterColumn colId="4"><dynamicFilter type="M1"/></filterColumn>
      </autoFilter></worksheet>
    """,filter));
    assert(filter.refs[..] == "D2:H8" && filter.columns.len == 2 && filter.mutable);
    var out: u8[>..] = [];
    var total = 0;
    assert(ooxml::query_filter_nodes(filter,"/Sheet1/autofilter","filtercolumn[column=1]",5,out,total));
    assert(total == 1 && find(out[..],"filterColumn[2]") >= 0);
    var child: u8[>..] = [];
    assert(ooxml::get_filter_node(filter,"/Sheet1/autofilter","filterColumn[2]",0,child));
    assert(child[..] == out[..]);
    var other = ooxml::AutoFilter { .. };
    other.refs.append("A1:C3");
    assert(ooxml::append_filter_json("""{"column":1,"criteria":{"type":"values","values":["a","b"]}}""",other).len == 0);
    assert(ooxml::validate_filter(other).len == 0);
}

fn test_filter_validation_errors_and_json_shape() {
    var filter = ooxml::AutoFilter { .. };
    filter.refs.append("B1:D2");
    let invalid = "use.cli.invalid_usage";
    assert(ooxml::append_filter_json("""{"column":1,"criteria":{"type":"blanks"},"unknown":true}""",filter) == invalid);
    assert(ooxml::append_filter_json("""{"column":1,"criteria":{"type":"blanks","value":1}}""",filter) == invalid);
    assert(ooxml::append_filter_json("""{"column":1,"column":1,"criteria":{"type":"blanks"}}""",filter) == invalid);
    assert(ooxml::append_filter_json("""{"column":1,"criteria":{"type":"top","count":1.5}}""",filter) == invalid);
    assert(ooxml::append_filter_json("""{"column":1,"criteria":{"type":"top","count":1.0}}""",filter) == invalid);
    assert(ooxml::append_filter_json("""{"column":1,"criteria":{"type":"values","values":[1]}}""",filter) == invalid);
    assert(ooxml::append_filter_json("""{"column":1,"criteria":{"type":"values","values":["a"],"includeBlanks":1}}""",filter) == invalid);
    assert(ooxml::append_filter_json("""{"column":1,"criteria":{"type":"dynamic","kind":"thisMonth"}}""",filter) == invalid);
    assert(ooxml::append_filter_json("""{"column":1,"criteria":{"type":"blanks"}}""",filter).len == 0);
    assert(ooxml::append_filter_json("""{"column":1,"criteria":{"type":"non-blanks"}}""",filter).len == 0);
    assert(ooxml::validate_filter(filter) == "use.office.spreadsheet_filter_column_duplicate");
    filter.columns[1].column = 3;
    assert(ooxml::validate_filter(filter) == "use.office.spreadsheet_filter_column_invalid");
    filter.columns[1].column = 0;
    assert(ooxml::append_filter_json("""{"column":2,"criteria":{"type":"values","values":["a","b","a"]}}""",filter).len == 0);
    assert(ooxml::validate_filter(filter) == "use.office.spreadsheet_filter_value_duplicate");
    ooxml::clear_filter_columns(filter);
    assert(filter.refs[..] == "B1:D2" && filter.columns.len == 0 && filter.values.len == 0 && filter.pool.len == 0);
}

fn test_filter_unknown_or_invalid_content() {
    var filter = ooxml::AutoFilter { .. };
    assert(ooxml::read_filter("""
      <x:table xmlns:x="urn:sheet" xmlns:f="urn:foreign">
        <f:autoFilter ref="A0"/>
        <x:autoFilter ref="C3:F7">
          <x:filterColumn colId="0"><x:customFilters><x:customFilter val="a*b"/></x:customFilters></x:filterColumn>
          <x:filterColumn colId="1"><x:dynamicFilter type="unknown"/></x:filterColumn>
          <x:filterColumn colId="2"><x:filters><x:filter val="A"/><f:filter val="B"/></x:filters></x:filterColumn>
          <x:filterColumn colId="3"><x:top10 percent="1" top="0" val="101"/></x:filterColumn>
        </x:autoFilter>
      </x:table>
    """,filter));
    assert(!filter.mutable && filter.columns.len == 4);
    for i in 3 { assert(filter.columns[i].kind[..] == "unsupported"); }
    assert(filter.columns[3].kind[..] == "bottom-percent" && filter.columns[3].amount == 101);
    var malformed = ooxml::AutoFilter { .. };
    assert(!ooxml::read_filter("<worksheet><autoFilter ref=\"C3\"><filterColumn colId=\"0\"><filters blank=\"yes\"/></filterColumn></autoFilter></worksheet>",malformed));
    var scoped = ooxml::AutoFilter { .. };
    assert(ooxml::read_filter("<worksheet><autoFilter xmlns:v=\"urn:vendor\" ref=\"C3\"/></worksheet>",scoped));
    assert(scoped.mutable && scoped.unknown);
    var duplicate = ooxml::AutoFilter { .. };
    assert(!ooxml::read_filter("<worksheet><autoFilter ref=\"C3\"/><autoFilter ref=\"D1\"/></worksheet>",duplicate));
}
