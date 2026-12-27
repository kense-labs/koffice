import { eventually, next, now, type Formula } from "@antithesishq/bombadil";
import { actions, extract, integer } from "@antithesishq/bombadil/external";

type State = {step: number; limit: number; options: string[][]; revision: number; entries: number;
    journal: string | null; remote: string | null; local: string | null; rc: number;
    last: {kind: string; op: string; value: number} | null; failure: string | null};
const state = extract((s: State) => s);

export const drafts = actions(() => state.current.options.map(([kind, op]) =>
    ({Draft: {kind, op, value: integer([0, 999])}})));

function transitions(): Formula {
    return now(() => {
        const s = state.current;
        if (s.failure !== null || s.entries !== s.revision) return false;
        if (s.step === s.limit) return true;
        return next(() => now(() => {
            const t = state.current;
            if (!t.last || t.step !== s.step + 1) return false;
            const op = t.last.op;
            if (op === "prepare") {
                if (t.revision !== 0) return false;
            } else if (["peer", "merge", "later"].includes(op)) {
                if (t.revision !== s.revision + 1 || t.rc !== t.revision ||
                    t.remote === s.remote || t.journal === s.journal) return false;
            } else if (s.revision !== t.revision || s.remote !== t.remote || s.journal !== t.journal) return false;
            if (op === "conflict" && (!t.local || t.rc !== -5 || t.local === t.remote)) return false;
            if (op === "revoke" && t.rc !== -4 || op === "tamper" && t.rc !== -8) return false;
            if (op === "retry" && t.rc !== t.revision) return false;
            return transitions();
        }));
    });
}

export const draftIntegrity = transitions();
export const completed = eventually(() => state.current.step === state.current.limit);
