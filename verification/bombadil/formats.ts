import { eventually, next, now, type Formula } from "@antithesishq/bombadil";
import { actions, extract, integer } from "@antithesishq/bombadil/external";

type Doc = {kind: string; stage: number; cycle: number; revision: number;
            dirty: boolean; pending: boolean; digest: string};
type State = {step: number; cycles: number; docs: Doc[];
              last: {doc: number; op: string; value: number} | null; failure: string | null};
const state = extract((s: State) => s);
const phases = ["prepare", "commit", "undo", "redo", "reopen"];
const revisions = [0, 0, 1, 2, 3];

export const edit = actions(() => state.current.docs.flatMap((d, doc) =>
    d.cycle >= state.current.cycles ? [] : [
        {Format: {doc, op: phases[d.stage], value: integer([0, 9])}}
    ]));

function transitions(): Formula {
    return now(() => {
        const a = state.current;
        if (a.failure !== null || a.docs.length !== 5) return false;
        if (a.docs.every(d => d.cycle === a.cycles)) return true;
        return next(() => now(() => {
            const b = state.current;
            if (!b.last || b.step !== a.step + 1 || b.failure !== null) return false;
            const i = b.last.doc, p = a.docs[i], q = b.docs[i];
            if (!a.docs.every((d,j) => i === j || JSON.stringify(d) === JSON.stringify(b.docs[j]))) return false;
            if (b.last.op !== phases[p.stage] || q.stage !== (p.stage+1)%5 ||
                p.kind !== q.kind || q.cycle !== p.cycle + (q.stage === 0 ? 1 : 0) ||
                q.revision !== revisions[q.stage] || q.pending !== (q.stage === 1) ||
                q.dirty !== (q.stage === 2 || q.stage === 4)) return false;
            if (q.stage === 1 && q.digest !== p.digest) return false;
            if (q.stage >= 2 && q.digest === p.digest) return false;
            return transitions();
        }));
    });
}

export const isolatedFormats = transitions();
export const complete = eventually(() => state.current.step === state.current.cycles * 25);
