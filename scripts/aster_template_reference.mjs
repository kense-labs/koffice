// Optional read-only reference export using Bun and the pinned Aster checkout.
// Only the resulting Office files are distributed with KOffice.
import path from 'node:path';
import {pathToFileURL} from 'node:url';

const [root, output] = process.argv.slice(2);
const load = rel => import(pathToFileURL(path.join(root, rel)).href);
const {JSDOM} = await load('apps/studio/node_modules/jsdom/lib/api.js');
const win = new JSDOM('', {url: 'http://localhost/', pretendToBeVisual: true}).window;
for (const key of Object.getOwnPropertyNames(win)) {
  if (!(key in globalThis) || ['Node', 'Element', 'Event', 'DOMParser', 'XMLSerializer', 'HTMLElement'].includes(key)) {
    Object.defineProperty(globalThis, key, {value: win[key], configurable: true, writable: true});
  }
}
const work = name => load('packages/office/src/internal/features/work/' + name + '.ts');
const {createWorkArtifact, WORK_TEMPLATES} = await work('work-templates');
const {createWorkArtifactBlob} = await work('work-file-io');
const {createPptxBlob} = await work('work-pptx-export');
const {default: Pptx} = await load('packages/office/node_modules/pptxgenjs');
for (const {id} of WORK_TEMPLATES) {
  if (id.startsWith('blank-')) continue;
  const artifact = createWorkArtifact(id);
  const ext = {document: 'docx', spreadsheet: 'xlsx', presentation: 'pptx'}[artifact.kind];
  const blob = artifact.kind === 'presentation'
    ? await createPptxBlob(artifact, Pptx)
    : await createWorkArtifactBlob(artifact);
  await Bun.write(path.join(output, id + '.' + ext), blob);
}

const XLSX = await load('packages/office/node_modules/xlsx');
for (const bookType of ['xls', 'ods']) {
  const file = path.join(output, 'list.' + bookType);
  const original = XLSX.utils.book_new();
  XLSX.utils.book_append_sheet(original, XLSX.utils.aoa_to_sheet([
    ['名称', '城市', '数量'], ['样本', '上海', 25], ['另一个', '南京', 6],
  ]), '清单');
  await Bun.write(file, XLSX.write(original, {type: 'buffer', bookType}));
}
win.close();
