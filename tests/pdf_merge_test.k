import std;
import os;
import koffice_opc;
import kgpui;
import koffice_ui;
import koffice_docx;
import koffice_formula;
import koffice_xlsx;
import koffice_pptx;
import koffice_markdown;
import koffice_pdf;
import koffice_surface;

fn test_pdf_merge_history_snapshot_and_bounds() {
    var raw: u8[>..] = [];
    assert(read_file("tests/fixtures/pdf/ent_flate_vec_01.pdf",raw));
    var folder: u8[>..] = [];
    assert(create_temp_dir("koffice-merge-",folder));
    defer remove_dir_all(folder[..]);
    let path = str(folder[..],"/source.pdf");
    let extra = str(folder[..],"/incoming.pdf");
    assert(write_file_atomic(path[..],raw[..]));
    var doc = writer::WriterDocument { .. };
    var ws = koffice_workspace::DesktopWorkspace { width: 1280, height: 900, .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var p = pdf::PdfDocument { .. };
    var cm = ui_context::ContextMenu { .. };
    assert(koffice_workspace::open_tab_from_disk(ws,path[..],doc,sheet,calc,deck,md,p,cm) == 0);
    var input = pdf::PdfDocument { .. };
    assert(pdf::open_bytes(raw[..],input) && pdf::rotate_page(input,0,270));
    let id = pdf::add_annotation(input,0,pdf::TOOL_FREETEXT,0.3,0.2,0.4,0.1,0x00BBFF,"Private");
    assert(id > 0 && pdf::export_organized_pdf(input,raw));
    assert(pdf::open_bytes(raw[..],input) && pdf::set_free_text(input,0,input.annotations[0].id,"公开"));
    assert(pdf::export_organized_pdf(input,raw) && find(raw[..],"0050007200690076006100740065") > 0);
    assert(write_file_atomic(extra[..],raw[..]));
    var output = str("original");
    assert(!pdf::merge_pages(p,2,raw[..],output) && output[..] == "original");
    assert(!pdf::merge_pages(p,0,"bad",output) && output[..] == "original");
    ws.pdf_snapshot_bytes = 134217728;
    assert(!koffice_workspace::commit_pdf_merge(ws,p,extra[..]));
    assert(ws.last_error[..] == "pdf_history_limit" && ws.edits.len == 0 && p.pages.len == 1);
    ws.pdf_snapshot_bytes = 0;
    assert(koffice_workspace::commit_pdf_merge(ws,p,extra[..]));
    assert(ws.edits.len == 1 && ws.pdf_snapshot_bytes == ws.payloads.len && p.pages.len == 2);
    assert(find(ws.payloads[..],"/Prev") < 0 && find(ws.payloads[..],"0050007200690076006100740065") < 0);
    assert(delete_file(extra[..]));
    assert(koffice_workspace::move_history(ws,doc,sheet,calc,deck,md,p,false));
    assert(p.pages.len == 1 && !ws.tabs[0].dirty && p.annotations.len == 0 && p.active_page == 0);
    assert(koffice_workspace::move_history(ws,doc,sheet,calc,deck,md,p,true));
    assert(p.pages.len == 2 && ws.tabs[0].dirty && p.pages[1].rotation_deg == 270 && p.active_page == 1);
    assert(p.annotations.len == 1 && p.annotations[0].text[..] == "公开" && p.annotations[0].page_index == 1);
}

fn test_pdf_merge_rejects_unsupported_input_without_publishing() {
    var raw: u8[>..] = [];
    assert(read_file("tests/fixtures/pdf/ent_flate_vec_01.pdf",raw));
    var target = pdf::PdfDocument { .. };
    assert(pdf::open_bytes(raw[..],target));
    for extra in ["/AcroForm << /Fields [] >>","/Perms << /DocMDP 4 0 R >>",
                  "/Names << /EmbeddedFiles << /Names [(secret) 4 0 R] >> >>",""] {
        var data = str("%PDF-1.7\n");
        var offsets: i64[>..] = [];
        offsets.push(0);
        offsets.push(data.len);
        format(data,"1 0 obj\n<< /Type /Catalog /Pages 2 0 R ",extra," >>\nendobj\n");
        offsets.push(data.len);
        data.append("2 0 obj\n<< /Type /Pages /Count 1 /Kids [3 0 R] >>\nendobj\n");
        offsets.push(data.len);
        let resources = if extra.len == 0 { "/Resources << /XObject << /Img 4 0 R >> >>" } else { "" };
        format(data,"3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 777 333] ",resources," >>\nendobj\n");
        offsets.push(data.len);
        data.append("4 0 obj\n<< /Type /Sig >>\nendobj\n");
        assert(pdf::write_index(data,offsets[..],"<< /Root 1 0 R /Size 5 >>"));
        var output = str("unchanged");
        var incoming = pdf::PdfDocument { .. };
        assert(pdf::open_bytes(data[..],incoming));
        assert(!pdf::merge_pages(target,1,data[..],output));
        assert(!pdf::merge_pages(incoming,1,raw[..],output));
        assert(output[..] == "unchanged" && !target.dirty && target.pages.len == 1);
    }
}
