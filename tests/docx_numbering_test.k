import std;
import koffice_docx;

fn test_numbering_instance_start_override_is_imported() {
    let xml = """
        <w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:abstractNum w:abstractNumId="7">
            <w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="decimal"/>
              <w:lvlText w:val="%1)"/></w:lvl>
          </w:abstractNum>
          <w:num w:numId="12">
            <w:abstractNumId w:val="7"/>
            <w:lvlOverride w:ilvl="0"><w:startOverride w:val="5"/></w:lvlOverride>
          </w:num>
          <w:num w:numId="13"><w:abstractNumId w:val="7"/></w:num>
        </w:numbering>
    """;
    var rules: writer::NumberingRule[>..] = [];
    writer::parse_numbering_rules(xml, rules);
    assert(rules.len == 2 && rules[0].num_id == 12 && rules[0].ilvl == 0 && rules[0].start_val == 5);
    assert(rules[1].num_id == 13 && rules[1].ilvl == 0 && rules[1].start_val == 1);

    var doc = writer::WriterDocument { .. };
    writer::doc_init(doc, "", "");
    let idx = writer::add_paragraph(doc, "Item", 24);
    let para = """
        <w:p xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="12"/></w:numPr></w:pPr>
          <w:r><w:t>Item</w:t></w:r>
        </w:p>
    """;
    var styles: writer::StyleVisual[>..] = [];
    var counters: writer::ListCounter[>..] = [];
    writer::apply_paragraph_visuals(doc, idx, para, styles[..], rules[..], counters);
    assert(doc.blocks[idx].list_prefix[..] == "5)");
}

fn test_numbering_letter_and_roman_formats_render_visible_labels() {
    let xml = """
        <w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:abstractNum w:abstractNumId="8">
            <w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="lowerLetter"/>
              <w:lvlText w:val="%1-"/></w:lvl>
          </w:abstractNum>
          <w:abstractNum w:abstractNumId="9">
            <w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="upperRoman"/>
              <w:lvlText w:val="%1."/></w:lvl>
          </w:abstractNum>
          <w:num w:numId="18"><w:abstractNumId w:val="8"/></w:num>
          <w:num w:numId="19"><w:abstractNumId w:val="9"/></w:num>
        </w:numbering>
    """;
    var rules: writer::NumberingRule[>..] = [];
    writer::parse_numbering_rules(xml, rules);
    assert(rules.len == 2 && rules[0].number_kind == 1 && rules[1].number_kind == 4);

    var doc = writer::WriterDocument { .. };
    writer::doc_init(doc, "", "");
    let first = writer::add_paragraph(doc, "Alpha", 24);
    let second = writer::add_paragraph(doc, "Roman", 24);
    let para_a = """
        <w:p xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="18"/></w:numPr></w:pPr>
          <w:r><w:t>Alpha</w:t></w:r>
        </w:p>
    """;
    let para_r = """
        <w:p xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="19"/></w:numPr></w:pPr>
          <w:r><w:t>Roman</w:t></w:r>
        </w:p>
    """;
    var styles: writer::StyleVisual[>..] = [];
    var counters: writer::ListCounter[>..] = [];
    writer::apply_paragraph_visuals(doc, first, para_a, styles[..], rules[..], counters);
    writer::apply_paragraph_visuals(doc, second, para_r, styles[..], rules[..], counters);
    assert(doc.blocks[first].list_prefix[..] == "a-");
    assert(doc.blocks[second].list_prefix[..] == "I.");
}
