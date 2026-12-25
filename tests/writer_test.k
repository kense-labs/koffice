import std;
import koffice_docx;
import koffice_layout;
import koffice_raster;
import kgpui;
import koffice_surface;

fn test_writer_section_layout_pagination_and_toc() {
    var doc = writer::WriterDocument { .. };
    writer::doc_init(doc, "架构设计说明书", "Roy");
    doc.section = writer::section_from_preset(writer::PAGE_LETTER, writer::ORIENT_LANDSCAPE);
    assert(doc.section.width_px == 1056 && doc.section.height_px == 816);
    assert(writer::section_set_columns(doc.section, 2));
    assert(!writer::section_set_columns(doc.section, 7));
    assert(writer::section_set_margins(doc.section, 72, 72, 72, 72));
    assert(!writer::section_set_margins(doc.section, 500, 500, 72, 72));

    writer::add_heading(doc, 1, "第一章 总体架构");
    writer::add_paragraph(doc, "正文内容第一段", 240);
    writer::add_table_block(doc, "核心模块表", 260, 32);
    writer::add_page_break(doc);
    writer::add_heading(doc, 2, "第二章 验证门禁");
    writer::add_paragraph(doc, "正文内容第二段", 180);

    var lr = layout::LayoutResult { .. };
    assert(writer::paginate_doc(doc, lr));
    assert(lr.pages.len >= 2);

    var toc: writer::TocEntry[>..] = [];
    writer::build_toc(doc, toc);
    assert(toc.len == 2);
    assert(toc[0].level == 1 && toc[0].page_num == 1);
    assert(toc[1].level == 2 && toc[1].page_num >= 2);
}

fn test_writer_references_fields_mailmerge_and_review() {
    var doc = writer::WriterDocument { .. };
    writer::doc_init(doc, "年度报告", "Alice");

    // Bibliography formatting across APA / MLA / Chicago / IEEE
    var bib = writer::BibEntry { .. };
    bib.cite_key.append("lamport1994");
    bib.author.append("Lamport, L.");
    bib.title.append("The Temporal Logic of Actions");
    bib.year.append("1994");
    bib.venue.append("ACM TOPLAS");
    var c_apa: u8[>..] = [];
    var c_mla: u8[>..] = [];
    var c_chi: u8[>..] = [];
    var c_ieee: u8[>..] = [];
    writer::format_citation(bib, writer::BIB_APA, 1, c_apa);
    writer::format_citation(bib, writer::BIB_MLA, 1, c_mla);
    writer::format_citation(bib, writer::BIB_CHICAGO, 1, c_chi);
    writer::format_citation(bib, writer::BIB_IEEE, 1, c_ieee);
    assert(find(c_apa[..], "(1994)") >= 0);
    assert(find(c_mla[..], "ACM TOPLAS, 1994") >= 0);
    assert(find(c_chi[..], "1994.") >= 0);
    assert(starts_with(c_ieee[..], "[1] "));

    // Fields: refresh / lock / unlock / unlink
    let f_pages = writer::add_field(doc, "NUMPAGES");
    let f_title = writer::add_field(doc, "TITLE");
    assert(writer::refresh_fields(doc, 3) == 2);
    assert(doc.fields[0].result[..] == "3");
    assert(doc.fields[1].result[..] == "年度报告");
    assert(writer::set_field_locked(doc, f_pages, true));
    assert(writer::refresh_fields(doc, 9) == 1); // locked field stays 3
    assert(doc.fields[0].result[..] == "3");
    assert(writer::set_field_locked(doc, f_pages, false));
    assert(writer::refresh_fields(doc, 9) == 2);
    assert(doc.fields[0].result[..] == "9");
    assert(writer::unlink_field(doc, f_title));
    assert(doc.fields[1].unlinked);

    // Mail merge filter predicates
    assert(writer::mail_merge_matches("Engineering", "eq", "Engineering"));
    assert(writer::mail_merge_matches("Engineering", "contains", "gin"));
    assert(!writer::mail_merge_matches("Engineering", "neq", "Engineering"));

    // Footnote & Endnote
    assert(writer::add_note(doc, false, 0, "脚注说明") == 1);
    assert(writer::add_note(doc, true, 0, "尾注说明") == 2);

    // Track Changes: single-decision guard + immutable audit trail
    let r1 = writer::add_revision(doc, writer::REV_INSERT, "Bob", "2026-12-25T08:00Z", "新增条款");
    let r2 = writer::add_revision(doc, writer::REV_DELETE, "Bob", "2026-12-25T08:05Z", "删除旧句");
    assert(writer::decide_revision(doc, r1, true, "Alice"));
    assert(!writer::decide_revision(doc, r1, false, "Alice")); // cannot flip!
    assert(writer::decide_revision(doc, r2, false, "Alice"));
    assert(doc.audit_trail.len == 2);
    assert(doc.audit_trail[0].decision == writer::REV_ACCEPTED);
    assert(doc.audit_trail[1].decision == writer::REV_REJECTED);

    // Comments + replies + resolve
    let cid = writer::add_comment(doc, "Alice", "/body/p[1]", "请确认数据口径");
    assert(writer::reply_comment(doc, cid, "Bob", "已核对一致"));
    assert(writer::set_comment_resolved(doc, cid, true));
    assert(doc.comments[0].resolved && doc.replies.len == 1);
}

fn test_writer_searchable_pdf_export_and_document_surface() {
    var doc = writer::WriterDocument { .. };
    writer::doc_init(doc, "KOffice Export", "Roy");
    writer::add_heading(doc, 1, "Quarterly Summary");
    writer::add_paragraph(doc, "Revenue reached 1200 in Q4.", 32);

    var pdf: u8[>..] = [];
    assert(writer::export_searchable_pdf(doc, pdf));
    assert(starts_with(pdf[..], "%PDF-1.4\n"));
    assert(find(pdf[..], "(Quarterly Summary) Tj") >= 0);
    assert(find(pdf[..], "(Revenue reached 1200 in Q4.) Tj") >= 0);
    assert(find(pdf[..], "xref\n") > 0);
    assert(ends_with(pdf[..], "%%EOF\n"));

    var canvas = raster::Canvas { .. };
    let spec = koffice_surface::DocumentSurfaceSpec {
        width: 1280, height: 800, theme_mode: kgpui_theme::THEME_DARK,
        show_ruler: true, show_review_pane: true, contextual_tab: 4, ..
    };
    assert(koffice_surface::render_document_surface(canvas, spec, doc));
    var png: u8[>..] = [];
    assert(raster::encode_png(canvas, png));
    assert(png.len > 100);
}
