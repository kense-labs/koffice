// Specifications for Bombadil 0.9.0's external driver. Data and ordering
// come from Bombadil so the binary trace captures every concrete choice.
import { eventually, next, now, type Formula } from "@antithesishq/bombadil";
import { actions, extract, integer } from "@antithesishq/bombadil/external";

type State = {
  counts: Record<string, number>;
  rounds: number;
  steps: number;
  last: { name: string; value: number } | null;
  observed: Record<string, number | boolean | string>;
  failure: string | null;
};

const state = extract((s: State) => s);
const finished = (s: State) => Object.values(s.counts).every(n => n === s.rounds);

// A shuffled pass over every reachable operation before revisiting one.
// Alternate halves of the input domain to exercise at least two variants.
export const office = actions(() => {
  const counts = state.current.counts;
  const pass = Math.min(...Object.values(counts));
  const low = (pass % 2) * 5;
  return Object.keys(counts).filter(name => counts[name] === pass).map(name => ({
    Office: { name, value: integer([low, low + 4]) },
  }));
});

// A finite trace has a final state. Include that state in every invariant,
// then return a definite verdict so a successful run needs no timer cutoff.
function throughout(test: (s: State) => boolean): Formula {
  return now(() => {
    const s = state.current;
    if (!test(s)) return false;
    return finished(s) ? true : next(() => throughout(test));
  });
}

export const fullCoverage = eventually(() => finished(state.current));
export const applied = throughout(s =>
  s.failure === null && Object.values(s.counts).reduce((a, b) => a + b, 0) === s.steps &&
  (s.steps === 0 ? s.last === null : s.last !== null && Object.keys(s.observed).length > 0));

const surfaces: Record<string, string> = {
  docx: "document", xlsx: "spreadsheet", pptx: "presentation", md: "markdown", pdf: "pdf",
};

export const savedAndReopened = throughout(({last, observed: o}) => {
  if (!last) return true;
  const [group, action] = last.name.split(".");
  const native = group === "native";
  if (!native && !surfaces[group]) return true;
  if (o.reopened !== true || o.saved_dirty !== false || o.reopen_dirty !== false ||
      o.save_count !== 1 || o.reopen_save_count !== 0 || o.redo_depth !== 0 ||
      Number(o.undo_depth) < 1 || o.reopen_undo_depth !== 0 || o.reopen_redo_depth !== 0 ||
      o.surface !== surfaces[native ? action : group]) return false;
  if (native) return Number(o.window) > 0 && o.undo_depth === (action === "pdf" ? 2 : 1);
  return o.saved === true && o.action === last.name && o.value === last.value &&
    o.undo === o.redo && o.redo === o.undo_depth && o.after_undo_depth === 0 &&
    o.after_undo_redo_depth === o.undo_depth;
});

export const tabsIsolated = throughout(({last, observed: o}) =>
  !last?.name.startsWith("tabs.") ||
    (o.format === last.name.slice(5) && o.files_reopened === 2 && o.disk_isolation === true && o.branches === 1));

export const replicasAgree = throughout(({last, observed: o}) => {
  if (!last?.name.startsWith("room.")) return true;
  const delta = Number(o.revision) - Number(o.previous);
  if (o.online !== true || o.saved !== true || o.reader_role !== "view" ||
      o.revision !== o.journal_revision || o.revision !== o.reader_revision ||
      o.comments !== o.reader_comments || o.replies !== o.reader_replies ||
      o.resolvedComments !== o.reader_resolved || o.docBlocks !== o.reader_blocks ||
      Number(o.resolvedComments) > Number(o.comments)) return false;
  switch (last.name) {
    case "room.deny": return delta === 0 && o.denied === ["view", "comment", "edit"][last.value % 3];
    case "room.revoke": return delta === 0 && o.accessRestored === true;
    case "room.restart": return delta === 0 && o.reconnected === true;
    case "room.retry": return delta === 1 && o.conflictRejected === true;
    case "room.restore": return (delta === 1 || delta === 2) &&
      Number(o.restoredFrom) >= 0 && Number(o.restoredFrom) < Number(o.revision);
    case "room.reply":
    case "room.resolve": return delta === 1 || delta === 2;
    default: return delta === 1;
  }
});

export const protocolEffects = throughout(({last, observed: o}) => {
  if (!last || !/^(cli|mcp)\./.test(last.name)) return true;
  const writes = ["cli.replace", "cli.collab", "mcp.edit", "mcp.sheet", "mcp.slides"].includes(last.name);
  if (![o.before_sha256, o.after_sha256].every(h => /^[a-f0-9]{64}$/.test(String(h))) ||
      o.should_change !== writes || (o.before_sha256 !== o.after_sha256) !== writes) return false;
  switch (last.name) {
    case "cli.validate": return o.rejected === "use.office.package_invalid";
    case "cli.replace": return o.matches === 1;
    case "cli.collab": return o.replayed === true && o.sequence === 2;
    case "mcp.edit": return o.paragraphs === 2 && o.rejected === "use.office.unsaved_changes";
    case "mcp.rollback": return o.sessions === 0 && o.rejected === "use.office.batch_failed";
    case "mcp.readonly": return o.readOnly === true && o.rejected === "use.office.session_immutable";
    case "mcp.merge": return o.rejected === "use.office.template_output_same_file";
    case "mcp.sheet": return o.value === String(last.value * 10);
    case "mcp.slides": return o.slides === 2 + last.value % 3;
    default: return false;
  }
});

const rejections: Record<string, string> = {
  "files.docx": "invalid_selection", "files.xlsx": "invalid_range",
  "files.pptx": "invalid_slide", "files.md": "export_over_open_file", "files.pdf": "invalid_edit",
};

export const fileSafety = throughout(({last, observed: o}) => {
  if (!last?.name.startsWith("files.")) return true;
  if (o.unchanged !== true) return false;
  if (last.name === "files.export") {
    return o.returncode === 0 && o.state_written === true && o.dirty === true && o.saves === 0 &&
      Number(o.size) > 0 && o.reported === o.size && o.surface === "pdf" && Number(o.pages) > 0;
  }
  return o.returncode === 1 && o.state_written === false && o.rejected === rejections[last.name];
});

// An embedded command or an approved proposal must survive the host's own
// persistence layer. Reopened copies are deliberately read-only.
export const sdkPersisted = throughout(({last, observed: o}) => {
  if (!last || !/^(sdk|ai)\./.test(last.name)) return true;
  const [group, kind] = last.name.split(".");
  return o.kind === kind && o.value === last.value && o.mode === (group === "sdk" ? "embed" : "ai") &&
    o.rendered === (group === "sdk") && o.readOnly === true && o.dirty === false && o.revision === 0 &&
    [o.before_sha256, o.after_sha256].every(v => /^[a-f0-9]{64}$/.test(String(v))) &&
    o.before_sha256 !== o.after_sha256 &&
    (kind === "pdf" ? o.rotation === (last.value % 3 + 1) * 90 : o.matches === 1);
});

export const assignedReview = throughout(({last, observed: o}) => {
  if (!last || !["ai.contract", "ai.report"].includes(last.name)) return true;
  const n = last.value, kind = last.name.slice(3);
  if (o.tenant !== "org-" + (n % 2) || o.document !== kind + "-" + n ||
      o.actor !== "assistant-" + n || o.reviewer !== "reviewer-" + n ||
      o.legacy !== -8 || o.wrongReviewer !== -8 || o.changedDigest !== -8 ||
      o.blocked !== -12 || o.replay !== -5 || o.approved !== true || o.applied !== 1 ||
      o.preview_sha256 !== o.after_sha256) return false;
  return kind === "contract" ? o.clause === "合同金额 " + (125 + n) + " 元，已核准 <甲&乙>。" :
    o.amount === 125 + n && o.formula === "A1*3" && o.total === (125 + n) * 3;
});
