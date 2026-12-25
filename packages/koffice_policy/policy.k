// Pure transition & safety predicates for KOffice.
// Verified by k verify --cross-check and independently replayed by Z3.
namespace policy;

// Only clear the dirty flag if the save succeeded AND no newer edit occurred
// after the saved snapshot generation.
fn clear_dirty_after_save(saved_ok: bool, snapshot_gen: i64, current_gen: i64) -> bool
    requires ordered_gens: snapshot_gen >= 0 && current_gen >= snapshot_gen
    ensures fail_keeps_dirty: saved_ok || !result
    ensures newer_edit_keeps_dirty: !result || snapshot_gen == current_gen
    ensures exact_match_clears: !saved_ok || snapshot_gen != current_gen || result
{
    return saved_ok && snapshot_gen == current_gen;
}

// Optimistic concurrency guard for collaboration mutations.
// Idempotent replay always succeeds; otherwise write permission and base match are required.
fn allow_collab_mutation(mode_can_write: bool, base_matches: bool, idempotent_replay: bool) -> bool
    ensures replay_idempotent: !idempotent_replay || result
    ensures drift_fail_closed: idempotent_replay || !result || (mode_can_write && base_matches)
    ensures writable_match_allowed: !mode_can_write || !base_matches || result
{
    return idempotent_replay || (mode_can_write && base_matches);
}

// Bounded OPC archive member inflation guard (anti-ZIP-bomb).
fn opc_entry_fits(current_inflated: i64, entry_size: i64, max_inflated: i64) -> bool
    requires valid_budget: max_inflated > 0 && current_inflated >= 0
    ensures no_overflow: !result || (entry_size >= 0 && current_inflated + entry_size <= max_inflated)
    ensures exact_fit: current_inflated > max_inflated || entry_size < 0 || entry_size > max_inflated - current_inflated || result
{
    return current_inflated <= max_inflated && entry_size >= 0 && entry_size <= max_inflated - current_inflated;
}

// Bounded OPC part count guard (max 4096 parts).
fn opc_part_count_ok(parts: i64) -> bool
    ensures bounded: result == (parts >= 1 && parts <= 4096)
{
    return parts >= 1 && parts <= 4096;
}

// Layout worker epoch acceptance guard: drop stale or cross-document results.
fn layout_epoch_accept(same_doc: bool, result_epoch: i64, active_epoch: i64) -> bool
    requires non_negative: result_epoch >= 0 && active_epoch >= 0
    ensures doc_isolated: !result || same_doc
    ensures monotonic_epoch: !result || result_epoch == active_epoch
    ensures fresh_accepted: !same_doc || result_epoch != active_epoch || result
{
    return same_doc && result_epoch == active_epoch;
}

// Ribbon adaptive density tier matching packages/office/work-office-ribbon-overflow.ts:
// 0 = comfortable (<=0 or >=1120), 1 = compact-low (760..1119), 2 = compact-normal (1..759).
fn ribbon_density_tier(width_px: i64) -> i64
    ensures valid_range: result >= 0 && result <= 2
    ensures comfortable: (result == 0) == (width_px <= 0 || width_px >= 1120)
    ensures compact_low: (result == 1) == (width_px >= 760 && width_px < 1120)
    ensures compact_normal: (result == 2) == (width_px > 0 && width_px < 760)
{
    if width_px <= 0 || width_px >= 1120 { return 0; }
    if width_px >= 760 { return 1; }
    return 2;
}

// Live collaboration replica blocks opening a second mutable office session.
// Reusing the exact same session with matching read_only flag is idempotent.
fn session_open_allowed(live_replica: bool, same_session: bool, same_read_only: bool) -> bool
    ensures live_blocks_new: !live_replica || same_session || !result
    ensures reuse_requires_same_mode: !same_session || result == same_read_only
    ensures fresh_allowed: live_replica || same_session || result
{
    if same_session { return same_read_only; }
    return !live_replica;
}

// MCP session close guard: refuses closing a dirty session unless discard is explicit.
fn session_close_allowed(dirty: bool, discard: bool) -> bool
    ensures dirty_needs_discard: !dirty || discard || !result
    ensures clean_or_discard_ok: (dirty && !discard) || result
{
    return !dirty || discard;
}

// IME composition guard: keyboard shortcuts and external controlled overwrites
// must be suppressed while an IME composition session is active.
fn ime_shortcut_allowed(composing: bool, dialog_blocking: bool) -> bool
    ensures silent_during_ime: !composing || !result
    ensures silent_during_dialog: !dialog_blocking || !result
    ensures active_when_clear: composing || dialog_blocking || result
{
    return !composing && !dialog_blocking;
}

// Spreadsheet coordinate bounds guard (Excel/OOXML 1,048,576 rows x 16,384 cols).
fn spreadsheet_coord_ok(row: i64, col: i64) -> bool
    ensures bounds: result == (row >= 0 && row < 1048576 && col >= 0 && col < 16384)
{
    return row >= 0 && row < 1048576 && col >= 0 && col < 16384;
}

// Atomic batch input byte bound (<= 8 MiB) and non-empty operation list.
fn batch_request_ok(bytes: i64, op_count: i64) -> bool
    ensures valid: result == (bytes > 0 && bytes <= 8388608 && op_count >= 1 && op_count <= 4096)
{
    return bytes > 0 && bytes <= 8388608 && op_count >= 1 && op_count <= 4096;
}

// Atomic batch commit: only commits when all staged mutations succeeded.
fn atomic_batch_commit(total_ops: i64, succeeded_ops: i64) -> bool
    requires valid_counts: total_ops >= 0 && succeeded_ops >= 0 && succeeded_ops <= total_ops
    ensures all_or_nothing: result == (total_ops > 0 && succeeded_ops == total_ops)
{
    return total_ops > 0 && succeeded_ops == total_ops;
}

// MCP raw XML inspection bound (<= 1 MiB).
fn raw_xml_size_ok(bytes: i64) -> bool
    ensures bounded: result == (bytes >= 0 && bytes <= 1048576)
{
    return bytes >= 0 && bytes <= 1048576;
}

// Semantic get depth bound (0..64) and query limit bound (1..1000).
fn query_depth_ok(depth: i64) -> bool
    ensures bounded: result == (depth >= 0 && depth <= 64)
{
    return depth >= 0 && depth <= 64;
}

fn query_limit_ok(limit: i64) -> bool
    ensures bounded: result == (limit >= 1 && limit <= 1000)
{
    return limit >= 1 && limit <= 1000;
}

// Spreadsheet derived recalculation result must never flip a clean document dirty.
fn dirty_after_change(was_dirty: bool, is_user_edit: bool) -> bool
    ensures user_marks_dirty: !is_user_edit || result
    ensures derived_preserves_clean: is_user_edit || result == was_dirty
{
    return was_dirty || is_user_edit;
}

// Layout page geometry must leave positive horizontal and vertical body areas.
fn page_metrics_positive(width: i64, height: i64, margin_h: i64, margin_v: i64) -> bool
    requires non_neg: width >= 0 && height >= 0 && margin_h >= 0 && margin_v >= 0 && width <= 1000000 && height <= 1000000 && margin_h <= 1000000 && margin_v <= 1000000
    ensures valid: result == (width > margin_h && height > margin_v)
{
    return width > margin_h && height > margin_v;
}

// Spreadsheet formula AST recursion / dependency depth bound (1..64).
fn formula_depth_ok(depth: i64) -> bool
    ensures bounded: result == (depth >= 0 && depth <= 64)
{
    return depth >= 0 && depth <= 64;
}

// Markdown split-pane source ratio must stay within [30%, 70%].
fn markdown_split_ratio_ok(ratio_pct: i64) -> bool
    ensures bounded: result == (ratio_pct >= 30 && ratio_pct <= 70)
{
    return ratio_pct >= 30 && ratio_pct <= 70;
}

// Markdown split-pane geometry enforces 240px min source, 280px min preview, 8px splitter.
fn markdown_split_geometry_ok(total_w: i64, src_w: i64, preview_w: i64) -> bool
    requires non_neg: total_w >= 0 && src_w >= 0 && preview_w >= 0 && total_w <= 100000 && src_w <= 100000 && preview_w <= 100000
    ensures valid: result == (src_w >= 240 && preview_w >= 280 && src_w + preview_w + 8 <= total_w)
{
    return src_w >= 240 && preview_w >= 280 && src_w + preview_w + 8 <= total_w;
}

// Document section column count must be within [1, 6].
fn docx_columns_ok(cols: i64) -> bool
    ensures bounded: result == (cols >= 1 && cols <= 6)
{
    return cols >= 1 && cols <= 6;
}

// Document page margins must leave a positive printable area.
fn docx_margins_ok(page_w: i64, page_h: i64, ml: i64, mr: i64, mt: i64, mb: i64) -> bool
    requires bounded: page_w >= 0 && page_h >= 0 && ml >= 0 && mr >= 0 && mt >= 0 && mb >= 0 && page_w <= 100000 && page_h <= 100000 && ml <= 100000 && mr <= 100000 && mt <= 100000 && mb <= 100000
    ensures valid: result == (ml + mr < page_w && mt + mb < page_h)
{
    return ml + mr < page_w && mt + mb < page_h;
}

// Track Changes revision can only transition to Accepted/Rejected from Pending (0).
fn revision_decision_allowed(status: i64) -> bool
    ensures only_pending: result == (status == 0)
{
    return status == 0;
}

// Excel / OOXML worksheet name length must be within [1, 31] characters.
fn xlsx_sheet_name_len_ok(len: i64) -> bool
    ensures bounded: result == (len >= 1 && len <= 31)
{
    return len >= 1 && len <= 31;
}

// Spreadsheet workbook date system base year must be 1900 or 1904.
fn xlsx_date_system_ok(base_year: i64) -> bool
    ensures valid: result == (base_year == 1900 || base_year == 1904)
{
    return base_year == 1900 || base_year == 1904;
}

// Slide element normalized rotation angle must be within [0, 359] degrees.
fn slide_rotation_deg_ok(deg: i64) -> bool
    ensures bounded: result == (deg >= 0 && deg < 360)
{
    return deg >= 0 && deg < 360;
}

// Slide transition duration must be within [0, 10000] milliseconds.
fn slide_transition_ms_ok(ms: i64) -> bool
    ensures bounded: result == (ms >= 0 && ms <= 10000)
{
    return ms >= 0 && ms <= 10000;
}

// PDF page rotation must be a right-angle multiple {0, 90, 180, 270}.
fn pdf_rotation_ok(deg: i64) -> bool
    ensures right_angle: result == (deg == 0 || deg == 90 || deg == 180 || deg == 270)
{
    return deg == 0 || deg == 90 || deg == 180 || deg == 270;
}

// PDF page organizer refuses deleting the last remaining page.
fn pdf_delete_page_allowed(page_count: i64) -> bool
    ensures non_empty: result == (page_count > 1)
{
    return page_count > 1;
}

// PDF zoom percentage must stay within [25%, 400%].
fn pdf_zoom_ok(zoom_pct: i64) -> bool
    ensures bounded: result == (zoom_pct >= 25 && zoom_pct <= 400)
{
    return zoom_pct >= 25 && zoom_pct <= 400;
}

// Collaboration mode write permission: 0=view, 1=comment, 2=suggest, 3=edit.
fn collab_mode_allows_op(mode: i64, required_level: i64) -> bool
    requires valid_levels: mode >= 0 && mode <= 3 && required_level >= 0 && required_level <= 3
    ensures monotonic: result == (mode >= required_level)
{
    return mode >= required_level;
}

// Optimistic state-vector drift guard: fails closed when guard is set and state vector drifted.
fn collab_drift_guard_ok(has_guard: bool, sv_matches: bool) -> bool
    ensures fail_closed: result == (!has_guard || sv_matches)
{
    return !has_guard || sv_matches;
}

// Clip rectangle must stay inside target canvas bounds with non-negative dimensions.
fn clip_rect_valid(x: i64, y: i64, w: i64, h: i64, max_w: i64, max_h: i64) -> bool
    requires bounded: x >= -100000 && y >= -100000 && w >= -100000 && h >= -100000 && max_w >= 0 && max_h >= 0 && x <= 100000 && y <= 100000 && w <= 100000 && h <= 100000 && max_w <= 100000 && max_h <= 100000
    ensures valid: result == (x >= 0 && y >= 0 && w >= 0 && h >= 0 && x + w <= max_w && y + h <= max_h)
{
    return x >= 0 && y >= 0 && w >= 0 && h >= 0 && x + w <= max_w && y + h <= max_h;
}

// Scroll offset must remain clamped inside [0, max_scroll].
fn scroll_offset_bounded(offset: i64, max_scroll: i64) -> bool
    requires non_neg_max: max_scroll >= 0
    ensures bounded: result == (offset >= 0 && offset <= max_scroll)
{
    return offset >= 0 && offset <= max_scroll;
}

// Hit-test point inclusion inside half-open widget rectangle [rx, rx+rw) x [ry, ry+rh).
fn hit_test_point_in_rect(px: i64, py: i64, rx: i64, ry: i64, rw: i64, rh: i64) -> bool
    requires bounded: px >= -100000 && py >= -100000 && rx >= -100000 && ry >= -100000 && rw >= 0 && rh >= 0 && px <= 100000 && py <= 100000 && rx <= 100000 && ry <= 100000 && rw <= 100000 && rh <= 100000
    ensures inside: result == (px >= rx && px < rx + rw && py >= ry && py < ry + rh)
{
    return px >= rx && px < rx + rw && py >= ry && py < ry + rh;
}

// UI & document font pixel size must stay within [6, 144] px.
fn font_size_px_ok(px: i64) -> bool
    ensures bounded: result == (px >= 6 && px <= 144)
{
    return px >= 6 && px <= 144;
}

// Global surface zoom percentage must stay within [25%, 400%].
fn zoom_pct_bounded(zoom: i64) -> bool
    ensures bounded: result == (zoom >= 25 && zoom <= 400)
{
    return zoom >= 25 && zoom <= 400;
}

// Splitter drag coordinate stays clamped inside [min_pos, max_pos].
fn splitter_drag_clamped(pos: i64, min_pos: i64, max_pos: i64) -> bool
    requires ordered: min_pos <= max_pos
    ensures clamped: result == (pos >= min_pos && pos <= max_pos)
{
    return pos >= min_pos && pos <= max_pos;
}

// WCAG 2.1 AA contrast threshold: >= 4.50:1 (450) normal text, >= 3.00:1 (300) large text.
fn wcag_contrast_passes(ratio_x100: i64, large_text: bool) -> bool
    ensures threshold: result == ((large_text && ratio_x100 >= 300) || (!large_text && ratio_x100 >= 450))
{
    if large_text { return ratio_x100 >= 300; }
    return ratio_x100 >= 450;
}

// OOXML EMU coordinate safety bound (prevents 32-bit overflow in shape transforms).
fn emu_coord_bounded(emu: i64) -> bool
    ensures bounded: result == (emu >= -100000000 && emu <= 100000000)
{
    return emu >= -100000000 && emu <= 100000000;
}

// WordprocessingML table dimensions bound (1..1000 rows, 1..63 columns per OOXML spec).
fn table_dims_ok(rows: i64, cols: i64) -> bool
    ensures bounded: result == (rows >= 1 && rows <= 1000 && cols >= 1 && cols <= 63)
{
    return rows >= 1 && rows <= 1000 && cols >= 1 && cols <= 63;
}

// Spreadsheet sort key column index must be valid [0, 16383].
fn sort_key_valid(col: i64) -> bool
    ensures bounded: result == (col >= 0 && col < 16384)
{
    return col >= 0 && col < 16384;
}

// OOXML issue scanner limit must stay within [1, 200].
fn issue_limit_bounded(limit: i64) -> bool
    ensures bounded: result == (limit >= 1 && limit <= 200)
{
    return limit >= 1 && limit <= 200;
}

// Dynamic array spill target rectangle must stay inside Excel 1048576 x 16384 bounds.
fn spill_range_fits_grid(r0: i64, c0: i64, rows: i64, cols: i64) -> bool
    requires non_neg: r0 >= 0 && c0 >= 0 && rows >= 0 && cols >= 0 && r0 <= 1048576 && c0 <= 16384 && rows <= 1048576 && cols <= 16384
    ensures fits: result == (rows >= 1 && cols >= 1 && r0 + rows <= 1048576 && c0 + cols <= 16384)
{
    return rows >= 1 && cols >= 1 && r0 + rows <= 1048576 && c0 + cols <= 16384;
}

// SUBTOTAL function number must be 1..11 (include hidden) or 101..111 (ignore hidden).
fn subtotal_code_valid(code: i64) -> bool
    ensures valid: result == ((code >= 1 && code <= 11) || (code >= 101 && code <= 111))
{
    return (code >= 1 && code <= 11) || (code >= 101 && code <= 111);
}

// Formula DAG dependency edge budget (prevents quadratic blowup).
fn dag_edge_budget_ok(edges: i64) -> bool
    ensures bounded: result == (edges >= 0 && edges <= 500000)
{
    return edges >= 0 && edges <= 500000;
}

// Built-in formula argument arity check [min_a, max_a].
fn formula_arg_arity_ok(argc: i64, min_a: i64, max_a: i64) -> bool
    requires valid_spec: min_a >= 0 && max_a >= min_a
    ensures valid: result == (argc >= min_a && argc <= max_a)
{
    return argc >= min_a && argc <= max_a;
}

// Yjs v1 logical clock must be non-negative and monotonically non-decreasing.
fn yjs_clock_monotonic(prev_clock: i64, next_clock: i64) -> bool
    ensures monotonic: result == (prev_clock >= 0 && next_clock >= prev_clock)
{
    return prev_clock >= 0 && next_clock >= prev_clock;
}

// Yjs v1 DeleteSet span requires non-negative start clock and positive length.
fn yjs_deleteset_span_valid(clock: i64, len: i64) -> bool
    ensures valid: result == (clock >= 0 && len >= 1)
{
    return clock >= 0 && len >= 1;
}

// Yjs UTF-16 text splice bounds check [pos, pos + del] within [0, doc_u16].
fn yjs_utf16_splice_bounds(doc_u16: i64, pos_u16: i64, del_u16: i64) -> bool
    requires bounded: doc_u16 >= 0 && pos_u16 >= -10000000 && del_u16 >= -10000000 && doc_u16 <= 10000000 && pos_u16 <= 10000000 && del_u16 <= 10000000
    ensures valid: result == (pos_u16 >= 0 && del_u16 >= 0 && pos_u16 + del_u16 <= doc_u16)
{
    return pos_u16 >= 0 && del_u16 >= 0 && pos_u16 + del_u16 <= doc_u16;
}

// Canonical aster.office.collaboration protocol version must be 1.
fn yjs_protocol_version_ok(ver: i64) -> bool
    ensures v1: result == (ver == 1)
{
    return ver == 1;
}

// Undo/redo stack depth must stay within [0, max_depth] with positive cap <= 10000.
fn undo_depth_bounded(depth: i64, max_depth: i64) -> bool
    requires positive_cap: max_depth >= 1 && max_depth <= 10000
    ensures bounded: result == (depth >= 0 && depth <= max_depth)
{
    return depth >= 0 && depth <= max_depth;
}

// UI overlay layer ordering: 0=none, 1=context_menu, 2=task_pane, 3=modal_dialog.
fn dialog_layer_ok(layer: i64) -> bool
    ensures valid: result == (layer >= 0 && layer <= 3)
{
    return layer >= 0 && layer <= 3;
}

// Keyboard shortcut dispatch guard: IME blocks all shortcuts; modal dialog blocks all except Escape.
fn shortcut_dispatch_allowed(ime_composing: bool, dialog_open: bool, is_escape: bool) -> bool
    ensures ime_blocks: (!ime_composing || !result)
    ensures modal_allows_only_escape: ((!dialog_open || is_escape) || !result)
    ensures exact_rule: result == (!ime_composing && (!dialog_open || is_escape))
{
    if ime_composing { return false; }
    if dialog_open && !is_escape { return false; }
    return true;
}

// Supported UI locale identifiers: 0=zh-CN, 1=en-US.
fn i18n_locale_valid(locale: i64) -> bool
    ensures valid: result == (locale == 0 || locale == 1)
{
    return locale == 0 || locale == 1;
}

// Active multi-tab index must be in [0, tab_count - 1] whenever tab_count > 0.
fn tab_index_valid(active_idx: i64, tab_count: i64) -> bool
    ensures valid: result == (tab_count >= 1 && tab_count <= 32 && active_idx >= 0 && active_idx < tab_count)
{
    return tab_count >= 1 && tab_count <= 32 && active_idx >= 0 && active_idx < tab_count;
}

// Closing a dirty desktop tab requires explicit user discard confirmation.
fn tab_close_allowed(is_dirty: bool, confirmed_discard: bool) -> bool
    ensures no_silent_loss: (!is_dirty || confirmed_discard || !result)
    ensures clean_or_confirmed: result == (!is_dirty || confirmed_discard)
{
    return !is_dirty || confirmed_discard;
}

// Saving a tab snapshot clears dirty only if active tab matches and generation has not advanced.
fn save_snapshot_fresh(snapshot_gen: i64, current_gen: i64, same_tab: bool) -> bool
    ensures tab_match: (!result || same_tab)
    ensures gen_match: (!result || snapshot_gen == current_gen)
    ensures exact: result == (same_tab && snapshot_gen == current_gen && snapshot_gen >= 0)
{
    return same_tab && snapshot_gen == current_gen && snapshot_gen >= 0;
}

// Normalized PDF evidence overlay bounding box in milli-units [0..1000] must lie inside page.
fn pdf_evidence_bbox_valid(x_milli: i64, y_milli: i64, w_milli: i64, h_milli: i64) -> bool
    requires bounded: x_milli >= -10000 && y_milli >= -10000 && w_milli >= -10000 && h_milli >= -10000 && x_milli <= 10000 && y_milli <= 10000 && w_milli <= 10000 && h_milli <= 10000
    ensures inside_page: result == (x_milli >= 0 && y_milli >= 0 && w_milli >= 1 && h_milli >= 1 && x_milli + w_milli <= 1000 && y_milli + h_milli <= 1000)
{
    return x_milli >= 0 && y_milli >= 0 && w_milli >= 1 && h_milli >= 1 && x_milli + w_milli <= 1000 && y_milli + h_milli <= 1000;
}

// Burning a PDF redaction requires an approved proposal (status==1) and editor permission.
fn pdf_redaction_requires_review(proposal_status: i64, actor_is_editor: bool) -> bool
    ensures approved_and_editor: result == (proposal_status == 1 && actor_is_editor)
{
    return proposal_status == 1 && actor_is_editor;
}

// TrueType/OpenType font units-per-em and glyph advance width must stay within SFNT spec bounds.
fn glyph_metrics_valid(upem: i64, advance: i64) -> bool
    ensures valid: result == (upem >= 16 && upem <= 16384 && advance >= 0 && advance <= 65535)
{
    return upem >= 16 && upem <= 16384 && advance >= 0 && advance <= 65535;
}

// XML element nesting depth guard against stack exhaustion (0..128).
fn xml_depth_bounded(depth: i64) -> bool
    ensures bounded: result == (depth >= 0 && depth <= 128)
{
    return depth >= 0 && depth <= 128;
}

// Template mail-merge placeholder variable count must be bounded (0..4096).
fn template_var_count_ok(count: i64) -> bool
    ensures bounded: result == (count >= 0 && count <= 4096)
{
    return count >= 0 && count <= 4096;
}

// Yjs v1 client ID must be a positive JS/Yrs safe 53-bit integer.
fn yjs_client_id_valid(client_id: i64) -> bool
    ensures safe_u53: result == (client_id >= 1 && client_id <= 9007199254740991)
{
    return client_id >= 1 && client_id <= 9007199254740991;
}

// RGB color channel integer must stay within byte range [0, 255].
fn color_channel_byte_ok(v: i64) -> bool
    ensures byte_range: result == (v >= 0 && v <= 255)
{
    return v >= 0 && v <= 255;
}




