// Canonical 5-Format Yjs v1 CRDT Operations (Document, Spreadsheet, Presentation, PDF, Markdown)
// & Clock-Safe Snapshot Compaction on top of pure-K YATA YDoc.
namespace ycrdt;
import std;
import koffice_policy;
import .yjs_v1;
import .crdt;

// --- 1. Document (DOCX) YXmlFragment / Comments CRDT ---

fn doc_xml_set_block(d: YDoc&, ns: const u8[:], block_id: const u8[:], tag_name: const u8[:], text: const u8[:]) -> bool {
    let use_ns = if ns.len > 0 { ns } else { DEFAULT_NS };
    let root_name = str(use_ns, ".document.content");
    if !policy::xml_fragment_parent_valid(root_name.len) || block_id.len == 0 { return false; }
    let payload = str("<", tag_name, ">", text, "</", tag_name, ">");
    ydoc_map_set(d, root_name[..], block_id, 119, payload[..], 0);
    return true;
}

fn doc_xml_get_block(d: const YDoc&, ns: const u8[:], block_id: const u8[:], out: u8[>..]&) -> bool {
    let use_ns = if ns.len > 0 { ns } else { DEFAULT_NS };
    let root_name = str(use_ns, ".document.content");
    return ydoc_read_map_str(d, root_name[..], block_id, out);
}

fn doc_add_comment(d: YDoc&, ns: const u8[:], comment_id: const u8[:], author: const u8[:], body: const u8[:]) -> bool {
    let use_ns = if ns.len > 0 { ns } else { DEFAULT_NS };
    let root_name = str(use_ns, ".document.comments");
    if !policy::xml_fragment_parent_valid(root_name.len) || comment_id.len == 0 { return false; }
    let payload = str(author, ": ", body);
    ydoc_map_set(d, root_name[..], comment_id, 119, payload[..], 0);
    return true;
}

// --- 2. Spreadsheet (XLSX) Cell & Sheet Map CRDT ---

fn sheet_cell_set(d: YDoc&, ns: const u8[:], sheet_name: const u8[:], cell_a1: const u8[:], value_str: const u8[:]) -> bool {
    let use_ns = if ns.len > 0 { ns } else { DEFAULT_NS };
    let root_name = str(use_ns, ".spreadsheet.cells");
    if !policy::xml_fragment_parent_valid(root_name.len) || sheet_name.len == 0 || cell_a1.len == 0 { return false; }
    let key = str(sheet_name, "!", cell_a1);
    ydoc_map_set(d, root_name[..], key[..], 119, value_str, 0);
    return true;
}

fn sheet_cell_get(d: const YDoc&, ns: const u8[:], sheet_name: const u8[:], cell_a1: const u8[:], out: u8[>..]&) -> bool {
    let use_ns = if ns.len > 0 { ns } else { DEFAULT_NS };
    let root_name = str(use_ns, ".spreadsheet.cells");
    let key = str(sheet_name, "!", cell_a1);
    return ydoc_read_map_str(d, root_name[..], key[..], out);
}

// --- 3. Presentation (PPTX) Slide Element CRDT ---

fn slide_element_set(d: YDoc&, ns: const u8[:], slide_id: const u8[:], elem_id: const u8[:], payload: const u8[:]) -> bool {
    let use_ns = if ns.len > 0 { ns } else { DEFAULT_NS };
    let root_name = str(use_ns, ".presentation.slides");
    if !policy::xml_fragment_parent_valid(root_name.len) || slide_id.len == 0 || elem_id.len == 0 { return false; }
    let key = str(slide_id, "/", elem_id);
    ydoc_map_set(d, root_name[..], key[..], 119, payload, 0);
    return true;
}

fn slide_element_get(d: const YDoc&, ns: const u8[:], slide_id: const u8[:], elem_id: const u8[:], out: u8[>..]&) -> bool {
    let use_ns = if ns.len > 0 { ns } else { DEFAULT_NS };
    let root_name = str(use_ns, ".presentation.slides");
    let key = str(slide_id, "/", elem_id);
    return ydoc_read_map_str(d, root_name[..], key[..], out);
}

// --- 4. PDF Annotations / Forms / Redactions CRDT ---

fn pdf_collab_set_annotation(d: YDoc&, ns: const u8[:], anno_id: const u8[:], payload: const u8[:]) -> bool {
    let use_ns = if ns.len > 0 { ns } else { DEFAULT_NS };
    let root_name = str(use_ns, ".pdf.annotations");
    if !policy::xml_fragment_parent_valid(root_name.len) || anno_id.len == 0 { return false; }
    ydoc_map_set(d, root_name[..], anno_id, 119, payload, 0);
    return true;
}

fn pdf_collab_set_form_field(d: YDoc&, ns: const u8[:], field_name: const u8[:], val: const u8[:]) -> bool {
    let use_ns = if ns.len > 0 { ns } else { DEFAULT_NS };
    let root_name = str(use_ns, ".pdf.forms");
    if !policy::xml_fragment_parent_valid(root_name.len) || field_name.len == 0 { return false; }
    ydoc_map_set(d, root_name[..], field_name, 119, val, 0);
    return true;
}

fn pdf_collab_add_redaction(d: YDoc&, ns: const u8[:], red_id: const u8[:], payload: const u8[:]) -> bool {
    let use_ns = if ns.len > 0 { ns } else { DEFAULT_NS };
    let root_name = str(use_ns, ".pdf.redactions");
    if !policy::xml_fragment_parent_valid(root_name.len) || red_id.len == 0 { return false; }
    ydoc_map_set(d, root_name[..], red_id, 119, payload, 0);
    return true;
}

fn pdf_collab_get(d: const YDoc&, ns: const u8[:], sub_root: const u8[:], key: const u8[:], out: u8[>..]&) -> bool {
    let use_ns = if ns.len > 0 { ns } else { DEFAULT_NS };
    let root_name = str(use_ns, ".pdf.", sub_root);
    return ydoc_read_map_str(d, root_name[..], key, out);
}

// --- 5. Markdown YText CRDT ---

fn md_collab_splice(d: YDoc&, ns: const u8[:], pos_u16: i64, del_u16: i64, ins: const u8[:]) -> bool {
    let use_ns = if ns.len > 0 { ns } else { DEFAULT_NS };
    let root_name = str(use_ns, ".markdown.source");
    if !policy::xml_fragment_parent_valid(root_name.len) || pos_u16 < 0 || del_u16 < 0 { return false; }
    ydoc_text_splice(d, root_name[..], pos_u16, del_u16, ins);
    return true;
}

fn md_collab_read(d: const YDoc&, ns: const u8[:], out: u8[>..]&) {
    let use_ns = if ns.len > 0 { ns } else { DEFAULT_NS };
    let root_name = str(use_ns, ".markdown.source");
    ydoc_read_text(d, root_name[..], out);
}

// --- Snapshot Compaction (GC tombstoned map overwrites while preserving monotonic SV clocks) ---

fn ydoc_compact_snapshot(d: YDoc&) -> i64, bool {
    var before_sv = yjs::StateVector { .. };
    ydoc_state_vector(d, before_sv);

    // Compact dead superseded YMap entries (keeping each client's highest clock anchor intact!)
    var kept: YItem[>..] = [];
    var removed: i64 = 0;
    for i in d.items.len {
        let it = d.items[i];
        let max_clk = yjs::sv_get(before_sv, it.client);
        let is_clock_anchor = (it.clock + it.len_u16) >= max_clk;
        if it.deleted && it.has_sub && !is_clock_anchor {
            removed++;
            continue;
        }
        kept.push(it);
    }

    var after_sv = yjs::StateVector { .. };
    for it in kept { yjs::sv_set(after_sv, it.client, it.clock + it.len_u16); }
    for e in before_sv.entries {
        let after_c = yjs::sv_get(after_sv, e.client_id);
        if !policy::compaction_clock_safe(e.clock, after_c) {
            return 0, false;
        }
    }

    d.items.clear();
    for it in kept { d.items.push(it); }
    return removed, true;
}
