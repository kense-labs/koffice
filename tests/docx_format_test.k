import std;
import koffice_docx;
import koffice_opc;
import koffice_xml;

fn make_format_doc(book: opc::Book&, body: const u8[:]) {
    var bytes: u8[>..] = [];
    assert(markup::create_blank_docx(bytes) && opc::open(bytes[..],book));
    let xml = str(opc::XML,"<w:document xmlns:w=\"",markup::WORD_NS,"\"><w:body>",body,"<w:sectPr/></w:body></w:document>");
    assert(opc::set_part(book,"word/document.xml",xml[..]));
}

fn test_docx_format_selected_bytes_across_runs() {
    var book = opc::Book { .. };
    make_format_doc(book,"""
        <w:p><w:r><w:t>unchanged</w:t></w:r></w:p>
        <w:p><w:pPr><w:keepNext/></w:pPr><w:bookmarkStart w:id="7" w:name="selection"/>
          <w:r w:rsidR="00000001"><w:rPr><w:i/><w:color w:val="004488"/></w:rPr><w:t>A中&#38; </w:t></w:r>
          <w:bookmarkEnd w:id="7"/>
          <w:r><w:rPr><w:u w:val="double" w:color="112233"/></w:rPr><w:t>😀B</w:t></w:r>
        </w:p>
    """);
    assert(docx_review::add(book,2,"审阅人","注释") == 1);
    var original = opc::Book { .. };
    opc::clone_book(book,original);
    assert(docx_format::apply(book,2,1,9,1,true));
    var spans: docx_format::Span[>..] = [];
    assert(docx_format::read(book,spans) && spans.len == 4);
    assert(spans[0].paragraph == 2 && spans[0].first == 0 && spans[0].count == 1 && spans[0].flags == 2);
    assert(spans[1].first == 1 && spans[1].count == 5 && spans[1].flags == 3);
    assert(spans[2].first == 6 && spans[2].count == 4 && spans[2].flags == 5);
    assert(spans[3].first == 10 && spans[3].count == 1 && spans[3].flags == 4);
    let xml = opc::read(book,"word/document.xml");
    assert(find(xml,"<w:t xml:space=\"preserve\">中&#38; </w:t>") >= 0);
    assert(find(xml,"<w:bookmarkEnd w:id=\"7\"/>") >= 0 && find(xml,"<w:commentReference w:id=\"1\"/>") >= 0);
    assert(find(xml,"<w:color w:val=\"004488\"/>") >= 0);
    var bytes: u8[>..] = [];
    var saved = opc::Book { .. };
    assert(opc::save_book(book,bytes) && opc::open(bytes[..],saved));
    assert(docx_format::read(saved,spans) && spans.len == 4);
    for _, i in original.parts {
        let key = opc::name(original,i);
        if key != "word/document.xml" { assert(opc::read(original,key) == opc::read(saved,key)); }
    }
}

fn test_docx_format_toggle_existing_properties_and_merge_spans() {
    var book = opc::Book { .. };
    make_format_doc(book,"""
        <w:p><w:hyperlink w:anchor="link"><w:r w:rsidR="00000002"><w:rPr>
          <w:rFonts w:ascii="Arial"/><w:b w:val="false"/><w:u w:color="123456" w:val="none"/>
        </w:rPr><w:t>A</w:t><w:t>B</w:t></w:r></w:hyperlink>
        <w:r><w:rPr/><w:t/><w:t>CD</w:t></w:r><w:r><w:t>EF</w:t></w:r></w:p>
        <w:p><w:r><w:rPr><w:b/><w:i w:val="off"/><w:strike w:val="0"/><w:u w:val="none"/></w:rPr><w:t>G</w:t></w:r></w:p>
    """);
    var spans: docx_format::Span[>..] = [];
    assert(docx_format::read(book,spans) && spans.len == 1);
    assert(spans[0].paragraph == 2 && spans[0].first == 0 && spans[0].flags == 1);
    for i in 4 {
        assert(docx_format::apply(book,1,1,4,i+1,true));
        assert(docx_format::read(book,spans) && spans.len == 2);
        assert(spans[0].paragraph == 1 && spans[0].first == 1 && spans[0].count == 4);
        assert(spans[0].flags == (1 << (i+1))-1);
        let n = book.buffer.len;
        assert(docx_format::apply(book,1,1,4,i+1,true) && book.buffer.len == n);
    }
    let styled = opc::read(book,"word/document.xml");
    assert(find(styled,"<w:u w:color=\"123456\" w:val=\"single\"/>") >= 0);
    assert(find(styled,"<w:rFonts w:ascii=\"Arial\"/>") >= 0);
    assert(find(styled,"<w:hyperlink w:anchor=\"link\">") >= 0);
    assert(docx_format::apply(book,1,2,2,3,false));
    assert(docx_format::read(book,spans) && spans.len == 4);
    assert(spans[0].count == 1 && spans[0].flags == 15);
    assert(spans[1].first == 2 && spans[1].count == 2 && spans[1].flags == 11);
    assert(spans[2].first == 4 && spans[2].flags == 15);
    for i in 4 { assert(docx_format::apply(book,1,1,4,i+1,false)); }
    assert(docx_format::read(book,spans) && spans.len == 1 && spans[0].paragraph == 2);
    var body: u8[>..] = [];
    assert(xml_dom::extract_t_text(opc::read(book,"word/document.xml"),body) && body[..] == "ABCDEFG");
}

fn test_docx_format_out_of_range_and_unsupported_structure_are_atomic() {
    var book = opc::Book { .. };
    make_format_doc(book,"""
        <w:p><w:r><w:t>甲😀</w:t></w:r></w:p>
        <w:p><w:ins w:id="1"><w:r><w:t>改</w:t></w:r></w:ins></w:p>
        <w:p><w:r><w:drawing/></w:r><w:r><w:t>A</w:t></w:r></w:p>
        <w:p><w:r><w:fldChar w:fldCharType="begin"/></w:r></w:p>
        <w:p><w:r><w:t>value</w:t></w:r></w:p>
        <w:p><w:r><w:fldChar w:fldCharType="end"/></w:r></w:p>
    """);
    let before = str(book.buffer[..]);
    assert(!docx_format::apply(book,1,0,0,1,true));
    assert(!docx_format::apply(book,1,-1,3,1,true));
    assert(!docx_format::apply(book,1,0,8,1,true));
    assert(!docx_format::apply(book,1,1,2,1,true));
    assert(!docx_format::apply(book,1,0,4,1,true));
    assert(!docx_format::apply(book,1,0,3,5,true));
    assert(!docx_format::apply(book,0,0,3,1,true));
    assert(!docx_format::apply(book,7,0,3,1,true));
    assert(!docx_format::apply(book,2,0,3,1,true));
    assert(!docx_format::apply(book,3,0,1,1,true));
    assert(!docx_format::apply(book,5,0,5,1,true));
    assert(book.buffer[..] == before[..]);
}

fn test_run_patch_preserves_unselected_content_and_properties() {
    var book = opc::Book { .. };
    make_format_doc(book,"""
        <w:p><w:r w:rsidR="A1"><w:rPr><w:b/><w:color w:val="004488"/><w:u w:color="336699" w:val="single"/></w:rPr><w:t>合同</w:t><w:t>版本</w:t></w:r><w:r><w:t>keep</w:t></w:r></w:p>
    """);
    let patch = docx_format::RunPatch { bold: 0, italic: 1, underline: 2, strike: 0, double_strike: 1 };
    assert(docx_format::update_run(book,1,1,patch,true," 中<&> ").len == 0);
    let xml = opc::read(book,"word/document.xml");
    assert(find(xml,"<w:r w:rsidR=\"A1\">") >= 0);
    assert(find(xml,"<w:u w:color=\"336699\" w:val=\"double\"/>") >= 0);
    assert(find(xml,"<w:color w:val=\"004488\"/>") >= 0);
    assert(find(xml,"<w:r><w:t>keep</w:t></w:r>") >= 0);
    var node: u8[>..] = [];
    assert(ooxml::get_node_json(book,"/body/p[1]/r[1]",0,node));
    assert(find(node[..],"\"text\":\" 中<&> \"") >= 0);
    assert(find(node[..],"\"strike\":\"false\"") >= 0 && find(node[..],"\"doubleStrike\":\"true\"") >= 0);
    assert(find(node[..],"\"bold\":\"false\"") >= 0 && find(node[..],"\"italic\":\"true\"") >= 0);
}

fn test_run_patch_rejects_structural_text_replacement_without_mutation() {
    var book = opc::Book { .. };
    make_format_doc(book,"""
        <w:p><w:r><w:rPr><w:rPrChange><w:rPr><w:b/></w:rPr></w:rPrChange></w:rPr><w:t>A</w:t><w:br/><w:t>B</w:t></w:r></w:p>
    """);
    let patch = docx_format::RunPatch { italic: 1, .. };
    let part = "word/document.xml";
    let original = str(opc::read(book,part));
    assert(docx_format::update_run(book,1,1,patch,true,"other") == "use.office.mutation_type_unsupported");
    assert(docx_format::update_run(book,1,2,patch,false,"") == "use.office.node_not_found");
    assert(opc::read(book,part) == original[..]);
    assert(docx_format::update_run(book,1,1,patch,false,"").len == 0);
    assert(find(opc::read(book,part),"<w:t>A</w:t><w:br/><w:t>B</w:t>") >= 0);
    var node: u8[>..] = [];
    assert(ooxml::get_node_json(book,"/body/p[1]",1,node));
    assert(find(node[..],"\"italic\":\"true\"") >= 0 && find(node[..],"\"bold\"") < 0);
}

fn test_docx_font_patch_overrides_themes_and_preserves_language_variants() {
    var book = opc::Book { .. };
    make_format_doc(book,"""
        <w:p><w:r><w:rPr><w:rFonts w:asciiTheme="minorHAnsi" w:hint="eastAsia"/>
        <w:color w:val="auto" w:themeColor="accent1" w:themeShade="88"/>
        <w:lang w:val="en" w:eastAsia="zh-CN"/></w:rPr><w:t>Mixed 中文</w:t></w:r></w:p>
    """);
    var patch = docx_format::RunPatch { .. };
    assert(docx_format::set_family(patch,"宋体 & \"Demo\""));
    assert(docx_format::set_language(patch,"fr-CA"));
    assert(docx_format::set_size(patch,"12.50pT").len == 0);
    assert(docx_format::set_color(patch,"#1a2B3c"));
    assert(docx_format::set_case(patch,"small_caps"));
    assert(docx_format::set_highlight(patch,"dark-grey"));
    assert(docx_format::set_script(patch,"superscript"));
    assert(docx_format::update_run(book,1,1,patch,false,"").len == 0);
    let xml = opc::read(book,"word/document.xml");
    assert(find(xml,"Theme") < 0 && find(xml,"w:theme") < 0 && find(xml,"w:hint=\"eastAsia\"") >= 0);
    assert(find(xml,"w:ascii=\"宋体 &amp; &quot;Demo&quot;\"") >= 0);
    assert(find(xml,"<w:szCs w:val=\"25\"/>") >= 0 && find(xml,"<w:highlight w:val=\"darkGray\"/>") >= 0);
    var node: u8[>..] = [];
    assert(ooxml::get_node_json(book,"/body/p[1]/r[1]",0,node));
    assert(find(node[..],"\"color\":\"1A2B3C\"") >= 0 && find(node[..],"\"size\":\"12.5pt\"") >= 0);
    assert(find(node[..],"\"language.eastAsia\":\"zh-CN\"") >= 0);
    assert(find(node[..],"\"textCase\":\"small-caps\"") >= 0 && find(node[..],"\"highlight\":\"dark-gray\"") >= 0);
    assert(find(node[..],"\"script\":\"superscript\"") >= 0 && find(node[..],"Mixed 中文") >= 0);
}

fn test_docx_font_values_reject_invalid_input_without_rounding() {
    var patch = docx_format::RunPatch { .. };
    assert(docx_format::set_size(patch,"1").len == 0 && patch.half_points == 2);
    assert(docx_format::set_size(patch,"400PT").len == 0 && patch.half_points == 800);
    assert(docx_format::set_size(patch,"12.25") == "use.office.font_size_unsupported");
    assert(docx_format::set_size(patch,"400.01pt") == "use.cli.invalid_usage");
    assert(docx_format::set_size(patch,"12.500") == "use.cli.invalid_usage" && patch.half_points == 800);
    assert(!docx_format::set_family(patch,"　Demo") && !docx_format::set_family(patch,"A\tB"));
    assert(!docx_format::set_language(patch,"en--GB") && !docx_format::set_language(patch,"zh_CN"));
    assert(!docx_format::set_color(patch,"#abc") && !docx_format::set_color(patch,"0x1234"));
    assert(!docx_format::set_script(patch,"super-script") && !docx_format::set_case(patch,"uppercase"));
    assert(!docx_format::set_highlight(patch,"orange"));
}

fn test_paragraph_alignment_preserves_properties_and_runs() {
    var book = opc::Book { .. };
    make_format_doc(book,"""
        <w:p w:rsidR="12345678"><w:pPr><w:keepNext/><w:rPr><w:b/></w:rPr></w:pPr><w:r><w:t>A</w:t></w:r><w:r><w:t>B</w:t></w:r></w:p>
        <w:p/><w:p><w:pPr/></w:p>
    """);
    assert(docx_format::update_paragraph(book,1,"justify",false,"") == "");
    let doc = opc::read(book,"word/document.xml");
    assert(find(doc,"<w:keepNext/><w:jc w:val=\"both\"/><w:rPr><w:b/></w:rPr>") >= 0);
    assert(find(doc,"<w:r><w:t>A</w:t></w:r><w:r><w:t>B</w:t></w:r>") >= 0);
    assert(docx_format::update_paragraph(book,1,"right",true,"A&B") == "");
    var node: u8[>..] = [];
    assert(ooxml_edit::set_value(book,"/body/p[1]","C",false,node));
    assert(find(node[..],"\"alignment\":\"right\"") >= 0);
    assert(docx_format::update_paragraph(book,2,"center",false,"") == "");
    assert(docx_format::update_paragraph(book,3,"left",false,"") == "");
    let after = opc::read(book,"word/document.xml");
    assert(find(after,"<w:p w:rsidR=\"12345678\"><w:pPr><w:keepNext/><w:jc w:val=\"right\"/>") >= 0);
    assert(find(after,"<w:p><w:pPr><w:jc w:val=\"center\"/></w:pPr></w:p>") >= 0);
    assert(find(after,"<w:p><w:pPr><w:jc w:val=\"left\"/></w:pPr></w:p>") >= 0);
}

fn test_paragraph_invalid_alignment_is_atomic() {
    var book = opc::Book { .. };
    make_format_doc(book,"<w:p><w:pPr><w:jc/><w:jc/></w:pPr></w:p>");
    let before = str(opc::read(book,"word/document.xml"));
    assert(docx_format::update_paragraph(book,1,"both",true,"discard") == "use.cli.invalid_usage");
    assert(docx_format::update_paragraph(book,2,"center",false,"") == "use.office.node_not_found");
    assert(docx_format::update_paragraph(book,1,"center",false,"") == "use.office.mutation_type_unsupported");
    assert(opc::read(book,"word/document.xml") == before[..]);
}
