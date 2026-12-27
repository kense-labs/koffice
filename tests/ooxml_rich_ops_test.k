import std;
import koffice_opc;
import koffice_docx;
import koffice_xlsx;
import koffice_raster;

fn test_ooxml_rich_docx_table_hyperlink_comment_picture_format_move_copy_dump() {
    var blank: u8[>..] = [];
    assert(markup::create_blank_docx(blank));
    var book = opc::Book { .. };
    assert(opc::open(blank[..], book));

    // Add 2 paragraphs, table, hyperlink (safe + unsafe rejected), comment, picture, header/footer
    var np: u8[>..] = [];
    var nj: u8[>..] = [];
    assert(ooxml_edit::add_paragraph(book, "Alpha", np, nj));
    assert(ooxml_edit::add_paragraph(book, "Beta", np, nj));
    assert(ooxml_rich::add_docx_table(book, 2, 3));
    assert(!ooxml_rich::add_docx_table(book, 2, 64)); // >63 cols rejected!
    assert(ooxml_rich::add_docx_hyperlink(book, "https://koffice.dev", "KOffice"));
    assert(!ooxml_rich::add_docx_hyperlink(book, "javascript:alert(1)", "XSS"));
    assert(ooxml_rich::add_docx_comment(book, "Roy", "RL", "Please verify Q4 numbers"));
    assert(ooxml_rich::add_docx_part(book, "header", "Confidential Header"));
    assert(ooxml_rich::add_docx_part(book, "footer", "Page Footer"));

    // Embed real PNG picture with empty alt text first -> issues scanner catches missing-alt-text!
    var c = raster::Canvas { .. };
    assert(raster::init(c, 32, 32, raster::rgb(40, 100, 232)));
    var png: u8[>..] = [];
    assert(raster::encode_png(c, png));
    assert(ooxml_rich::add_docx_picture(book, png[..], "", 32, 32));

    // Apply rich low-contrast color FFFFF0 on paragraph 1 -> issues scanner catches low-contrast!
    assert(ooxml_rich::format_docx_paragraph(book, 1, true, true, true, false, "FFFFF0", "Noto Sans", 14, "center"));

    // WCAG contrast math verification: black on white == 2100 (21.00:1), light gray fails AA
    let r_bw, ok_bw = ooxml_issues::wcag_contrast_x100("000000", "FFFFFF");
    assert(ok_bw && r_bw == 2100);
    let r_low, ok_low = ooxml_issues::wcag_contrast_x100("CCCCCC", "FFFFFF");
    assert(ok_low && r_low < 450);

    // Run issue scanner: must detect BOTH missing-alt-text AND low-contrast!
    var iss_json: u8[>..] = [];
    let cnt = ooxml_issues::scan_issues_json(book, "", 50, iss_json);
    assert(cnt >= 2);
    assert(find(iss_json[..], "missing-alt-text") >= 0);
    assert(find(iss_json[..], "low-contrast") >= 0);

    // Move & copy paragraphs + dump batch JSON + annotated view
    assert(ooxml_rich::move_or_copy_docx_paragraph(book, 2, 0, false));
    assert(ooxml_rich::move_or_copy_docx_paragraph(book, 1, 1, true));
    var dump_j: u8[>..] = [];
    assert(ooxml_rich::dump_batch_json(book, dump_j));
    assert(find(dump_j[..], "\"mutations\":[") >= 0);
    var ann_j: u8[>..] = [];
    assert(ooxml_rich::view_annotated_json(book, ann_j));
    assert(find(ann_j[..], "\"issueCount\":") >= 0);

    // Save & reopen OPC archive losslessly
    var saved: u8[>..] = [];
    assert(opc::save_book(book, saved));
    var reopened = opc::Book { .. };
    assert(opc::open(saved[..], reopened));
    assert(opc::index(reopened, "word/comments.xml") >= 0);
    assert(opc::index(reopened, "word/media/image1.png") >= 0);
    assert(opc::index(reopened, "word/header1.xml") >= 0);
}

fn test_ooxml_xlsx_sort_move_sheet_named_range_autofilter_merge_and_formula_issues() {
    var blank: u8[>..] = [];
    assert(markup::create_blank_xlsx(blank));
    var book = opc::Book { .. };
    assert(opc::open(blank[..], book));

    // Import unsorted CSV rows with header, then sort ascending by col 1 (Qty)
    let csv = "Name,Qty\nOrange,30\nApple,10\nBanana,20\n";
    let rows, ok_i = xlsx_ops::import_delimited(book, "/Sheet1", csv, false, 0, 0);
    assert(ok_i && rows == 4);
    assert(xlsx_ops::sort_sheet_rows(book, "/Sheet1", 1, true, true));
    let ws1 = opc::read(book, "xl/worksheets/sheet1.xml");
    let pos_apple = find(ws1, "Apple");
    let pos_banana = find(ws1, "Banana");
    let pos_orange = find(ws1, "Orange");
    assert(pos_apple > 0 && pos_banana > pos_apple && pos_orange > pos_banana);

    // Named range, AutoFilter, MergeCells, Copy & Move Sheet
    assert(xlsx_ops::add_named_range(book, "Totals", "Sheet1!$B$2:$B$4"));
    assert(xlsx_ops::add_auto_filter(book, "/Sheet1", "A1:B4"));
    assert(xlsx_ops::add_merge_cells(book, "/Sheet1", "A6:B6"));
    assert(xlsx_ops::copy_sheet(book, "/Sheet1", "Sheet2"));
    assert(xlsx_ops::move_sheet(book, "/Sheet2", 1));
    let wb_xml = opc::read(book, "xl/workbook.xml");
    assert(find(wb_xml, "name=\"Sheet2\"") < find(wb_xml, "name=\"Sheet1\""));

    // Formula pointing to missing sheet triggers missing-sheet-reference issue!
    assert(xlsx_ops::set_cell_formula(book, "/Sheet1", "C2", "GhostSheet!A1+1"));
    var iss: u8[>..] = [];
    let ic = ooxml_issues::scan_issues_json(book, "", 50, iss);
    assert(ic >= 1 && find(iss[..], "missing-sheet-reference") >= 0);
}

fn test_docx_arrangement_preserves_nested_and_unrelated_markup() {
    var blank: u8[>..] = [];
    assert(markup::create_blank_docx(blank));
    var book = opc::Book { .. };
    assert(opc::open(blank[..],book));
    let start = "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body>";
    let first = "<w:p><w:r><w:t>A</w:t></w:r></w:p>";
    let table = "<w:tbl><w:tr><w:tc><w:p><w:r><w:t>inside</w:t></w:r></w:p></w:tc></w:tr></w:tbl>";
    let gap = "<!--keep--><w:p/>";
    let end = "<w:sectPr/></w:body></w:document>";
    let part = "word/document.xml";
    assert(opc::set_part(book,part,str(start,first,table,gap,end)[..]));
    var path: u8[>..] = [];
    let after = ooxml_rich::BlockPosition { anchor: "/body/tbl[1]", after: true, .. };
    assert(ooxml_rich::arrange_block(book,"/body/p[1]","/body",after,false,path).len == 0);
    assert(path[..] == "/body/p[1]");
    assert(opc::read(book,part) == str(start,table,first,gap,end)[..]);
    assert(ooxml_rich::move_or_copy_docx_paragraph(book,2,0,true));
    assert(opc::read(book,part) == str(start,table,"<w:p/>",first,gap,end)[..]);
    assert(!ooxml_rich::move_or_copy_docx_paragraph(book,1,3,false));
    assert(opc::read(book,part) == str(start,table,"<w:p/>",first,gap,end)[..]);
}

fn test_docx_arrange_runs_preserves_properties_and_rejects_other_parent() {
    var blank: u8[>..] = [];
    assert(markup::create_blank_docx(blank));
    var book = opc::Book { .. };
    assert(opc::open(blank[..],book));
    let start = "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body><w:p><w:pPr/>";
    let bold = "<w:r><w:rPr><w:b/></w:rPr><w:t>A</w:t></w:r>";
    let plain = "<w:r><w:t>B</w:t></w:r>";
    let end = "</w:p><w:p/></w:body></w:document>";
    let part = "word/document.xml";
    assert(opc::set_part(book,part,str(start,bold,plain,end)[..]));
    var path: u8[>..] = [];
    let after = ooxml_rich::BlockPosition { anchor: "/body/p[1]/r[2]", after: true, .. };
    assert(ooxml_rich::arrange_block(book,"/body/p[1]/r[1]","",after,false,path).len == 0);
    assert(path[..] == "/body/p[1]/r[2]");
    let other = ooxml_rich::BlockPosition { anchor: "/body/p[2]/r[1]", .. };
    assert(ooxml_rich::arrange_block(book,"/body/p[1]/r[2]","",other,true,path) == "use.office.position_parent_mismatch");
    assert(opc::read(book,part) == str(start,plain,bold,end)[..]);
}
