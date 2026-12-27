import { eventually, next, now, type Formula } from "@antithesishq/bombadil";
import { actions, extract, integer } from "@antithesishq/bombadil/external";

type Doc = {revision: number; dirty: boolean; pending: boolean; approved: boolean; readonly: boolean; digest: string};
type State = {step: number; limit: number; docs: Doc[]; last: {doc: number; op: string} | null;
              rc: number; failure: string | null};
const state = extract((s: State) => s);

export const sessions = actions(() => state.current.docs.flatMap((s, doc) => {
  const ops = ["asyncBatch", "asyncCancel", "saveConflict", "append", "undo", "redo", "save", "reopen", "invalidBatch", "permission", "foreign", "stale", "propose"];
  if (s.pending) ops.push("reject", "approve", "apply");
  if (s.approved) ops.push("apply", "apply", "apply");
  return ops.map(op => ({Session: {doc, op, value: integer([0, 999])}}));
}));

function transitions(): Formula {
  return now(() => {
    const s = state.current;
    if (s.failure !== null || s.docs.length !== 2) return false;
    if (s.step === s.limit) return true;
    return next(() => now(() => {
      const t = state.current;
      if (!t.last || t.step !== s.step + 1) return false;
      const i = t.last.doc;
      const before = s.docs[i], after = t.docs[i];
      if (JSON.stringify(s.docs[1-i]) !== JSON.stringify(t.docs[1-i])) return false;
      if (t.rc < 0 && JSON.stringify(before) !== JSON.stringify(after)) return false;
      if (t.last.op === "apply" && t.rc > 0 && (!before.approved || before.readonly)) return false;
      if (["asyncBatch", "append", "undo", "redo", "apply"].includes(t.last.op) && t.rc > 0) {
        if (after.revision !== before.revision + 1 || after.pending || after.approved) return false;
      } else if (before.digest !== after.digest) return false;
      return transitions();
    }));
  });
}

export const isolatedTransitions = transitions();
export const completed = eventually(() => state.current.step === state.current.limit);
