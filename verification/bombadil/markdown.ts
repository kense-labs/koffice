// Bombadil owns the permutation. Each action drives a new headless desktop
// process with the real toolbar, keyboard and modal input handlers.
import { eventually, next, now, type Formula } from "@antithesishq/bombadil";
import { actions, extract } from "@antithesishq/bombadil/external";

type Observation = {
  host: {callbackCount: number; mode: number; saved: string[]; history: string[];
         accepted: boolean; dirtyBefore: boolean; dirtyAfter: boolean; saving: boolean;
         undoDepth: number; redoDepth: number} | null;
  exit: number; trigger: string; file: string; actions: unknown[];
  state: {mdMode: number; mdPromptOpen: boolean; dirty: boolean; contentGen: number;
          saveCount: number; mdBytes: number};
};
type State = {
  remaining: string[]; step: number; last: string | null; failure: string | null;
  expected: {mode: number; generation: number; text: string | null; saved: string | null;
             trigger: string} | null;
  observed: Observation | null;
};
const state = extract((s: State) => s);
export const choose = actions(() => state.current.remaining.map(id => ({Markdown: {id}})));

function matches(): Formula {
  return now(() => {
    const s = state.current;
    if (s.failure !== null || s.remaining.length !== 234 - s.step) return false;
    if (s.step > 0) {
      const o = s.observed, e = s.expected;
      if (!o || !e || !s.last || o.exit !== 0 || !o.actions.length || o.trigger !== e.trigger) return false;
      const d = o.state;
      if (d.mdPromptOpen || d.dirty || d.mdMode !== e.mode || d.contentGen !== e.generation ||
          d.saveCount !== (e.trigger === "dismissed" ? 0 : 1)) return false;
      if (e.text !== null && o.file !== e.text) return false;
      if (e.saved !== null) {
        const h = o.host;
        if (!h || o.file !== e.saved || h.mode !== e.mode || h.callbackCount !== 1 ||
            h.saved.length !== 1 || h.saved[0] !== e.saved || h.history.length !== 3 ||
            h.history[1] !== e.saved || h.history[2] !== e.saved || h.accepted !== true ||
            h.dirtyBefore !== true || h.dirtyAfter !== false || h.saving !== false ||
            h.undoDepth !== 1 || h.redoDepth !== 0) return false;
      } else if (o.host !== null) return false;
      if (e.trigger === "table_serialized" && !o.file.includes("| --- | --- | --- |")) return false;
      if (e.trigger === "rule_serialized" && o.file.trim() !== "---") return false;
    }
    if (s.remaining.length === 0) return true;
    return next(() => now(() => {
      const t = state.current;
      if (t.step !== s.step + 1 || !t.last || !s.remaining.includes(t.last) ||
          t.remaining.includes(t.last)) return false;
      return matches();
    }));
  });
}

export const markdownSemantics = matches();
export const complete = eventually(() => state.current.remaining.length === 0);
