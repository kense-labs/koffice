import std;
import koffice_docx;
import koffice_layout;
import koffice_opc;
import koffice_raster;
import koffice_surface;
import kgpui;

fn load_paragraphs(body: const u8[:], doc: writer::WriterDocument&) {
    var bytes: u8[>..] = [];
    var book = opc::Book { .. };
    assert(markup::create_blank_docx(bytes) && opc::open(bytes[..],book));
    let xml = str("<w:document xmlns:w=\"",markup::WORD_NS,"\"><w:body>",body,"</w:body></w:document>");
    assert(opc::set_part(book,"word/document.xml",xml[..]));
    assert(koffice_workspace::read_writer(book,doc));
}

fn test_document_imported_line_height_and_paragraph_gap() {
    var doc = writer::WriterDocument { .. };
    load_paragraphs("""
        <w:p><w:r><w:t>甲</w:t><w:br/><w:t>Hello</w:t></w:r></w:p>
        <w:p><w:r><w:t>中间</w:t></w:r></w:p>
        <w:p><w:r><w:t>End</w:t></w:r></w:p>
        """,doc);
    assert(doc.blocks.len == 3);
    var c = raster::Canvas { dpr:2, .. };
    var result = layout::LayoutResult { .. };
    var lines: koffice_surface::DocumentLine[>..] = [];
    var spec = koffice_surface::DocumentSurfaceSpec { zoom_pct:100, caret_paragraph:2, .. };
    assert(koffice_surface::document_text_layout(c,spec,doc,lines,result));
    assert(lines.len == 4 && result.placements.len == 4);
    assert(result.placements[1].y == 21 && result.placements[2].y == 50 && result.placements[3].y == 79);
    assert(result.pages[0].used_height == 108);
    let pal = kgpui_theme::palette(spec.theme_mode,kgpui_theme::SURFACE_DOCUMENT);
    for zoom in [90,100,150] {
        spec.zoom_pct = zoom;
        assert(koffice_surface::render_document_surface(c,spec,doc));
        let g = koffice_surface::document_geometry(spec,doc,1);
        let x = g.left;
        let y = koffice_surface::document_page_y(g,0)+(doc.section.margin_top+50)*zoom/100;
        let gap,_ = koffice_surface::document_hit_canvas(c,spec,doc,x,y-2);
        let p,a = koffice_surface::document_hit_canvas(c,spec,doc,x,y+1);
        assert(gap == 0 && p == 2 && a == 0);
        assert(raster::count_non_bg_pixels(c,x*2,y*2,2,2*(21*zoom/100),pal.blue) == 0);
        assert(raster::count_non_bg_pixels(c,x*2,(y-2)*2,2,2,pal.page_sheet) == 0);
    }
    doc.section.height_px = doc.section.margin_top+doc.section.margin_bottom+50;
    spec.zoom_pct = 100;
    assert(koffice_surface::document_text_layout(c,spec,doc,lines,result));
    assert(result.placements[1].page_index == 0 && result.placements[2].page_index == 1);
}

fn test_word_direct_spacing_rules_and_namespace_scope() {
    var doc = writer::WriterDocument { .. };
    load_paragraphs("""
        <w:p><w:pPr><w:spacing w:before="120" w:lineRule="exact" w:line="450" w:after="0"/></w:pPr><w:r><w:t>Hello</w:t></w:r></w:p>
        <w:p xmlns:d="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
            <d:pPr><d:spacing d:line="480" d:after="180"/></d:pPr></w:p>
        <w:p><w:pPr><w:spacing w:line="600" w:lineRule="atLeast"/></w:pPr></w:p>
        <w:p><w:pPr><w:spacing xmlns:w="urn:external" w:line="800" w:after="800"/></w:pPr></w:p>
        <w:p><w:pPr><w:pPrChange><w:pPr><w:spacing w:after="900"/></w:pPr></w:pPrChange></w:pPr></w:p>
        <w:p><w:pPr><w:pStyle w:val="Heading2"/></w:pPr><w:r><w:t>Title</w:t></w:r></w:p>
        """,doc);
    assert(doc.blocks.len == 6);
    assert(doc.blocks[0].height_px == 30 && doc.blocks[0].space_before_px == 8 && doc.blocks[0].space_after_px == 0);
    assert(doc.blocks[1].height_px == 32 && doc.blocks[1].space_after_px == 12);
    assert(doc.blocks[2].height_px == 40 && doc.blocks[2].space_after_px == 8);
    assert(doc.blocks[3].height_px == 21 && doc.blocks[3].space_after_px == 8);
    assert(doc.blocks[4].space_after_px == 8);
    assert(doc.blocks[5].kind == writer::BLK_HEADING && doc.blocks[5].height_px == 32);
    let n = writer::add_paragraph(doc,"Explicit height",24);
    assert(doc.blocks[n].height_px == 24 && doc.blocks[n].space_after_px == 0);
}
