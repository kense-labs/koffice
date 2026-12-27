import std;
import koffice_docx;
import koffice_opc;

fn test_capture_references_survive_utf8_wrapping() {
    var result = office_text::Changes { .. };
    let expr = "(?<label>季度).([1-4])";
    var pattern,error = office_text::prepare(result,expr,"$2:${label}:$0:$$",true);
    assert(error == "");
    var text = str("Q 季度甲2 季度🙂3");
    assert(office_text::scan(pattern,result,"word/document.xml",text[..]) == "");
    assert(result.found == 2 && result.edits.len == 2 && result.edits[1].last == text.len);
    assert(result.bytes[..] == "2:季度:季度甲2:$3:季度:季度🙂3:$");
}

fn test_word_run_scope_and_unchanged_occurrences() {
    var data: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(data) && opc::open(data[..],book));
    let prefix = "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body>";
    let para = "<w:p><w:r><w:t>Q1</w:t></w:r><w:r><w:t>Q1 Q2</w:t></w:r></w:p>";
    let suffix = "</w:body></w:document>";
    let key = "word/document.xml";
    let src = str(prefix,para,para,suffix);
    assert(opc::set_part(book,key,src[..]));
    var changes = office_text::Changes { occurrence:2, .. };
    var m,err = office_text::prepare(changes,"Q(\\d)","第$1",true);
    assert(err == "");
    var parts: u8[>..] = [];
    let path = "/body/p[2]/r[2]";
    assert(ooxml_edit::transform_word(book,path,m,changes,parts,true) == "");
    assert(changes.found == 2 && parts[..] == "\"/word/document.xml\"");
    let result = str(prefix,para,"<w:p><w:r><w:t>Q1</w:t></w:r><w:r><w:t>Q1 第2</w:t></w:r></w:p>",suffix);
    assert(opc::read(book,key) == result[..]);
    var missing = office_text::Changes { occurrence:2, .. };
    var literal,issue = office_text::prepare(missing,"Q1","BAD",false);
    assert(issue == "" && ooxml_edit::transform_word(book,path,literal,missing,parts,true) == "use.office.text_occurrence_missing");
    assert(missing.found == 1 && opc::read(book,key) == result[..]);
}

fn test_occurrence_uses_unicode_words_decimals_and_spaces() {
    var text = str("中文 １a\xc2\xa0A 1");
    for expr,i in ["\\w+", "\\d+", "\\s+", "\\W+", "\\D+", "\\S+", "[^\\s]+", "[\\w-]+", "[^A-Z]+", "\\xA0"] {
        var changes = office_text::Changes { occurrence:1, .. };
        var pattern,error = office_text::prepare(changes,expr,"<$0>",true);
        assert(error == "");
        assert(office_text::scan(pattern,changes,"word/document.xml",text[..]) == "");
        let first = ["<中文>","<１>","< >","< >","<中文 >","<中文>","<中文>","<中文>","<中文 １a\xc2\xa0>","<\xc2\xa0>"];
        assert(changes.bytes[..] == first[i]);
        let counts = [4,2,3,3,2,4,4,4,2,1];
        assert(changes.found == counts[i]);
    }
}

fn test_nested_utf8_class_captures() {
    var text = str("编号：第２期，延期至第5期");
    var changes = office_text::Changes { .. };
    var pattern,error = office_text::prepare(changes,"第(?<n>\\d+)期","Q${n}",true);
    assert(error == "");
    assert(office_text::scan(pattern,changes,"word/document.xml",text[..]) == "");
    assert(changes.found == 2 && changes.bytes[..] == "Q２Q5");
}

fn test_dot_scopes_and_complement_match_whole_characters() {
    var text = str("a\n界");
    for expr,i in [".", "(?s).", "(?s:.).", "[\\s\\S]", "(?s).(?-s:.)"] {
        var changes = office_text::Changes { .. };
        var pattern,error = office_text::prepare(changes,expr,"$0",true);
        assert(error == "");
        assert(office_text::scan(pattern,changes,"word/document.xml",text[..]) == "");
        let expected = ["a界","a\n界","\n界","a\n界","\n界"];
        assert(changes.bytes[..] == expected[i]);
    }
}

fn test_simple_fold_preserves_capture_bytes_and_respects_flags() {
    var text = str("ÉTÉ σΣς kKsſ ßẞ ss ÉTé");
    var changes = office_text::Changes { .. };
    let expr = "(?i)(?<skip>été|σ+|ks?|s|ß)(?-i:é)?";
    var pattern,error = office_text::prepare(changes,expr,"<${skip}>",true);
    assert(error == "");
    assert(office_text::scan(pattern,changes,"word/document.xml",text[..]) == "");
    assert(changes.bytes[..] == "<ÉTÉ><σΣς><k><Ks><ſ><ß><ẞ><s><s><ÉTé>");
}

fn test_simple_fold_ascii_class_bridges_both_alphabets() {
    var text = str("KKSſé1");
    for expr,i in ["(?i)[a-z]+","(?i)[^a-z]+","(?i)[s\\d]+","(?i)[^k\\d]+","(?i)[\\x4b]+","(?i)\\x53+","(?i:k+)(?-i:S+)"] {
        var changes = office_text::Changes { .. };
        var pattern,error = office_text::prepare(changes,expr,"$0",true);
        assert(error == "");
        assert(office_text::scan(pattern,changes,"word/document.xml",text[..]) == "");
        let expected = ["KKSſ","é1","Sſ1","Sſé","KK","Sſ","KKS"];
        assert(changes.bytes[..] == expected[i]);
    }
}

fn test_regex_class_utf8_widths_surrogates_complements_and_scalar_escapes() {
    var text = str("A.éÉΣσς你😀〇９");
    let expressions = [
        "(?i)[éΣ]+", "(?i)[α-ω]+", "[\\x00-\\x{10ffff}]+", "[\\x00-\\xFF]+", "[^\\x00-\\uFFFF]+",
        "[\\u4e00-\\u9fff]+", "[\\U0001F600-\\U0001F64F]+", "(?i)\\u{03a3}+", "\\x{2e}", "\\U{1F600}",
        "[^é-你]+", "[\\d你]", "(?i)\\xC9", "(?i)[^σ]+", "[\\x7F-\\x{1F600}]", "[^\\x00-\\x{10ffff}]",
    ];
    let expected = [
        "éÉΣσς", "Σσς", "A.éÉΣσς你😀〇９", "A.éÉ", "😀", "你", "😀", "Σσς", ".", "😀",
        "A.É😀９", "你９", "éÉ", "A.éÉ你😀〇９", "éÉΣσς你😀〇９", "",
    ];
    for expr,i in expressions {
        var changes = office_text::Changes { .. };
        var pattern,error = office_text::prepare(changes,expr,"$0",true);
        assert(error == "");
        assert(office_text::scan(pattern,changes,"word/document.xml",text[..]) == "");
        assert(changes.bytes[..] == expected[i]);
    }
}

fn test_regex_rejects_invalid_scalar_and_unsupported_assertion_or_property() {
    for expr in ["\\uD800", "\\x{110000}", "\\u{}", "\\u12x4", "[é-A]", "[\\uDC00]", "[a-\\pL]",
                 "\\bcat\\b", "\\Bcat", "\\p{L}+", "\\P{L}", "[\\pL]", "[é\\b]"] {
        var changes = office_text::Changes { .. };
        var pattern,error = office_text::prepare(changes,expr,"BAD",true);
        assert(error == office_text::REGEX_INVALID);
    }
}
