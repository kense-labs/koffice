import std;
import koffice_raster;
import koffice_docx;
import koffice_markdown;
import koffice_surface;

fn test_markdown_inline_link_rendering() {
    var doc_plain = markdown::MdDocument { .. };
    var doc_link = markdown::MdDocument { .. };
    let plain_src = "Visit KOffice";
    let link_src = "Visit [KOffice](https://koffice.dev)";
    assert(markdown::parse(plain_src, doc_plain));
    assert(markdown::parse(link_src, doc_link));
    var c_plain = raster::Canvas { dpr: 1, .. };
    var c_link = raster::Canvas { dpr: 1, .. };
    let spec = koffice_surface::MarkdownSurfaceSpec { width: 480, height: 200, edit_mode: markdown::MODE_VISUAL, .. };
    assert(koffice_surface::render_markdown_source(c_plain, spec, doc_plain, plain_src, true));
    assert(koffice_surface::render_markdown_source(c_link, spec, doc_link, link_src, true));
    let n_plain = raster::count_non_bg_pixels(c_plain, 20, 60, 420, 100, raster::hex(0xFFFFFF));
    let n_link = raster::count_non_bg_pixels(c_link, 20, 60, 420, 100, raster::hex(0xFFFFFF));
    // Link strips URL syntax and adds 1px blue underline -> strictly more ink than plain text, far less than raw URL
    assert(n_link > n_plain);
}

fn test_scatter_chart_value_labels() {
    let vals: f64[4] = [14.0, 28.0, 22.0, 36.0];
    var c_off = raster::Canvas { dpr: 1, .. };
    var c_on = raster::Canvas { dpr: 1, .. };
    assert(raster::init(c_off, 280, 160, raster::hex(0xFFFFFF)));
    assert(raster::init(c_on, 280, 160, raster::hex(0xFFFFFF)));
    var sp_off = raster::ChartSpec { kind: raster::CHART_SCATTER, x: 4, y: 4, width: 272, height: 152, y_max: 50.0, bg: raster::hex(0xFFFFFF), show_values: false, .. };
    var sp_on = raster::ChartSpec { kind: raster::CHART_SCATTER, x: 4, y: 4, width: 272, height: 152, y_max: 50.0, bg: raster::hex(0xFFFFFF), show_values: true, .. };
    raster::chart_add_series(sp_off, raster::hex(0x2563EB), vals[..]);
    raster::chart_add_series(sp_on, raster::hex(0x2563EB), vals[..]);
    assert(raster::render_chart(c_off, sp_off));
    assert(raster::render_chart(c_on, sp_on));
    assert(raster::count_non_bg_pixels(c_on, 24, 14, 240, 130, raster::hex(0xFFFFFF)) >
           raster::count_non_bg_pixels(c_off, 24, 14, 240, 130, raster::hex(0xFFFFFF)));
}

fn test_docx_paragraph_top_border_import() {
    var doc = writer::WriterDocument { .. };
    doc.blocks.push(writer::DocBlock { kind: writer::BLK_PARA, .. });
    let para_xml = """
        <w:p><w:pPr><w:pBdr><w:top w:val="single" w:color="2E74B5"/></w:pBdr></w:pPr><w:r><w:t>Section</w:t></w:r></w:p>
    """;
    var styles: writer::StyleVisual[>..] = [];
    var rules: writer::NumberingRule[>..] = [];
    var counters: writer::ListCounter[>..] = [];
    writer::apply_paragraph_visuals(doc, 0, para_xml, styles[..], rules[..], counters);
    assert(doc.blocks[0].border_top_set);
    assert(doc.blocks[0].border_top_rgb == 0x2E74B5);
}
