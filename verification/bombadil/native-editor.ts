import { now, next, type Formula, eventually } from "@antithesishq/bombadil";
import { actions, extract, integer } from "@antithesishq/bombadil/external";

type State = {step:number; limit:number; revision:number; baseline:boolean; visible:boolean;
              kind:string; digest:string; failure:string|null};
const state = extract((s: State) => s);

// Alternate bounded edits and history traversal. Every action is sent to
// a live Cocoa window. Edits must survive redo and undo must restore the seed.
export const toolbar = actions(() => {
  const phase = state.current.step % 4;
  const command = ["Edit", "Undo", "Redo", "Undo"][phase];
  return [{Click: {command, value:integer([0, 999]), dark:integer([0, 1])}}];
});
function verify(): Formula { return now(() => {
  const s = state.current;
  if (!(s.failure === null && s.visible && s.revision === s.step &&
         s.baseline === (s.step % 2 === 0) && s.digest.length === 64)) return false;
  return s.step === s.limit || next(() => verify());
});
}
export const consistent = verify();
export const completed = eventually(() => state.current.step === state.current.limit);
