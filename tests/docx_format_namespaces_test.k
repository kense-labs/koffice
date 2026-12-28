import std;
import koffice_docx;
import koffice_opc;
import koffice_xml;

fn style_book(book: opc::Book&, content: const u8[:]) {
    var bytes: u8[>..] = [];
    assert(markup::create_blank_docx(bytes) && opc::open(bytes[..],book));
    let doc = str("<d:document xmlns:d=\"",markup::WORD_NS,"\" xmlns=\"",markup::WORD_NS,"\" xmlns:w=\"urn:extension\">",
                  "<d:body>",content,"</d:body></d:document>");
    assert(opc::set_part(book,"word/document.xml",doc[..]));
}

fn test_alias_style_preserves_qualified_color_and_ignores_foreign_value() {
    var book = opc::Book { .. };
    style_book(book,"""
        <d:p><d:hyperlink d:anchor="a">
          <d:r><d:rPr><d:u d:color="135790" w:val="vendor" d:val="none"/></d:rPr><d:t>字&amp;A</d:t></d:r>
        </d:hyperlink></d:p>
        <p><r><rPr><b/><w:i/></rPr><t>Bold</t></r></p>
    """);
    var spans: docx_format::Span[>..] = [];
    assert(docx_format::read(book,spans) && spans.len == 1 && spans[0].flags == 1 && spans[0].paragraph == 2);
    assert(docx_format::apply(book,1,3,1,3,true));
    assert(docx_format::apply(book,2,0,4,1,false));
    assert(docx_format::apply(book,2,0,4,2,true));
    let xml = opc::read(book,"word/document.xml");
    assert(find(xml,"<d:u d:color=\"135790\" w:val=\"vendor\" d:val=\"single\"/>") >= 0);
    assert(find(xml,"<d:t>&amp;</d:t>") >= 0 && find(xml,"<w:i/>") >= 0);
    assert(docx_format::read(book,spans) && spans.len == 2);
    assert(spans[0].first == 3 && spans[0].count == 1 && spans[0].flags == 4);
    assert(spans[1].first == 0 && spans[1].count == 4 && spans[1].flags == 2);
}

fn test_alias_style_rejects_ambiguous_structures_atomically() {
    var book = opc::Book { .. };
    style_book(book,"""
        <p><r><t>a</t><drawing/></r></p>
        <d:p><w:r><w:t>b</w:t></w:r></d:p>
        <p><r><rPr><b d:val="0"/><d:b d:val="0"/></rPr><t>c</t></r></p>
        <d:p><d:ins><d:r><d:t>d</d:t></d:r></d:ins></d:p>
        <p><r><t>e</t><w:t>f</w:t></r></p>
    """);
    let before = str(book.buffer[..]);
    for i in 5 { assert(!docx_format::apply(book,i+1,0,1,1,true)); }
    assert(book.buffer[..] == before[..]);
}

fn test_font_selection_resolves_alias_and_default_namespaces_and_preserves_extensions() {
    var book = opc::Book { .. };
    style_book(book,"""
        <d:p><d:hyperlink d:anchor="a">
          <d:r><d:rPr><d:rFonts d:asciiTheme="minorHAnsi" d:hint="eastAsia" w:ascii="vendor"/><d:b/></d:rPr><d:t>A字</d:t></d:r>
        </d:hyperlink><r><rPr><rFonts d:csTheme="majorBidi" w:cs="foreign"/></rPr><t>BC</t></r></d:p>
    """);
    var state = docx_format::LanguageSelection { .. };
    let name = "Noto Sans S Chinese";
    let before = str(opc::read(book,"word/document.xml"));
    assert(docx_format::edit_selection(book,1,2,2,0,false,"",state,false,name) < 0);
    assert(docx_format::edit_selection(book,1,1,4,0,false,"",state,false," bad") < 0);
    assert(before[..] == opc::read(book,"word/document.xml"));
    assert(docx_format::edit_selection(book,1,1,4,0,false,"",state,false,name) == 1);
    let after = str(opc::read(book,"word/document.xml"));
    assert(find(after[..],"d:ascii=\"Noto Sans S Chinese\"") >= 0);
    assert(find(after[..],"d:hint=\"eastAsia\"") >= 0 && find(after[..],"w:ascii=\"vendor\"") >= 0);
    assert(find(after[..],"w:cs=\"foreign\"") >= 0 && find(after[..],"<d:hyperlink") >= 0);
    var spans: docx_format::Span[>..] = [];
    assert(docx_format::read(book,spans) && spans.len == 3);
    assert(spans[0].family.len == 0 && spans[0].count == 1 && spans[0].flags == 1);
    assert(spans[1].family[..] == name && spans[1].first == 1 && spans[1].count == 3 && spans[1].flags == 1);
    assert(spans[2].family[..] == name && spans[2].first == 4 && spans[2].count == 1 && spans[2].flags == 0);
    assert(docx_format::edit_selection(book,1,1,4,0,false,"",state,false,name) == 0);
    assert(after[..] == opc::read(book,"word/document.xml"));
}
