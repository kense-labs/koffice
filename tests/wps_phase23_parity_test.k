import std;
import koffice_xlsx;
import koffice_pptx;
import koffice_docx;
import koffice_opc;

fn test_xlsx_custom_theme1_palette_override() {
    var pal = xlsx_io::default_xlsx_theme_palette();
    let theme_xml = """
        <a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"><a:themeElements><a:clrScheme name="Brand"><a:accent1><a:srgbClr val="0F766E"/></a:accent1></a:clrScheme></a:themeElements></a:theme>
    """;
    xlsx_io::read_xlsx_theme_palette(theme_xml, pal);
    assert(pal[4] == 0x0F766E);
    var styles_out: xlsx::GridCellStyle[>..] = [];
    let styles_xml = """
        <styleSheet>
            <fonts count="1"><font><sz val="11"/></font></fonts>
            <fills count="1"><fill><patternFill patternType="solid"><fgColor theme="4"/></patternFill></fill></fills>
            <borders count="1"><border/></borders>
            <cellXfs count="1"><xf fontId="0" fillId="0" borderId="0" applyFill="1"/></cellXfs>
        </styleSheet>
    """;
    xlsx_io::read_cell_styles(styles_xml, styles_out, pal);
    assert(styles_out.len == 1 && styles_out[0].fill_set && styles_out[0].fill_rgb == 0x0F766E);
}

fn test_pptx_baseline_superscript_and_subscript_import() {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_pptx(bytes) && opc::open(bytes[..], book));
    assert(slide_save::apply(book, true, 0, ""));
    let page = str(opc::XML, "<p:sld xmlns:p=\"", markup::PPT_NS, "\" xmlns:a=\"", markup::DRAW_NS,
        "\"><p:cSld><p:spTree><p:sp><p:spPr><a:xfrm><a:off x=\"95250\" y=\"95250\"/><a:ext cx=\"3810000\" cy=\"952500\"/></a:xfrm></p:spPr><p:txBody><a:bodyPr/><a:p><a:r><a:rPr baseline=\"30000\"/><a:t>2</a:t></a:r><a:r><a:rPr baseline=\"-25000\"/><a:t>0</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>");
    assert(opc::set_part(book, "ppt/slides/slide1.xml", page[..]));
    var deck = pptx::PresentationDeck { .. };
    assert(slide_import::load(book, deck));
    assert(deck.text_runs.len == 2);
    assert(deck.text_runs[0].baseline == 1);
    assert(deck.text_runs[1].baseline == -1);
}

fn test_docx_theme_tint_and_shade_modulation() {
    var doc = writer::WriterDocument { .. };
    let tbl_xml = """
        <w:tbl><w:tr>
            <w:tc><w:tcPr><w:shd w:val="clear" w:fill="auto" w:themeFill="accent1" w:themeTint="33"/></w:tcPr><w:p><w:r><w:t>Tint</w:t></w:r></w:p></w:tc>
        </w:tr></w:tbl>
    """;
    assert(writer::import_word_table(doc, tbl_xml) >= 0);
    assert(doc.table_cells.len == 1 && doc.table_cells[0].fill_set);
    let r = (doc.table_cells[0].fill_rgb >> 16) & 0xFF;
    let g = (doc.table_cells[0].fill_rgb >> 8) & 0xFF;
    let b = doc.table_cells[0].fill_rgb & 0xFF;
    // Pure accent1 is (0x44=68, 0x72=114, 0xC4=196); tint 0x33 (20% color, 80% white) makes all channels > 200
    assert(r > 200 && g > 210 && b > 230);
}
