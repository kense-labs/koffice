// Test-only host for the unmodified Aster Office distribution in an isolated build.
import React, { useState } from 'react';
import { createRoot } from 'react-dom/client';
import { importOfficeFile } from './dist/core.js';
import {
  DocumentEditor, MarkdownEditor, PresentationEditor, SpreadsheetEditor, PdfViewer,
  defaultDocumentLayoutFonts, defaultDocumentLayoutFontUrl,
  defaultDocumentLatinLayoutFontUrl, defaultDocumentArabicLayoutFontUrl,
  defaultDocumentHebrewLayoutFontUrl,
} from './dist/react.js';
import './dist/styles.css';

const kernelWasmUrl = new URL('./dist/office-kernel.wasm', import.meta.url).href;
const wasmUrl = new URL('./dist/pdfium.wasm', import.meta.url).href;
const fonts = new Map([
  [defaultDocumentLayoutFontUrl, new URL('./dist/noto-sans-hans-regular.otf', import.meta.url).href],
  [defaultDocumentLatinLayoutFontUrl, new URL('./dist/noto-sans-regular.ttf', import.meta.url).href],
  [defaultDocumentArabicLayoutFontUrl, new URL('./dist/noto-naskh-arabic-regular.ttf', import.meta.url).href],
  [defaultDocumentHebrewLayoutFontUrl, new URL('./dist/noto-sans-hebrew-regular.ttf', import.meta.url).href],
]);
const layoutFonts = defaultDocumentLayoutFonts.map(font => {
  const url = fonts.get(font.url);
  if (!url) throw Error('Unknown font ' + font.url);
  return { ...font, url };
});
const editors = {
  document: DocumentEditor, spreadsheet: SpreadsheetEditor,
  presentation: PresentationEditor, markdown: MarkdownEditor,
};
function Editor({kind, initial, common}) {
  const [content, onChange] = useState(initial);
  const Component = editors[kind];
  const props = kind === 'document' ? { layoutFonts } : {};
  return <Component {...common} {...props} content={content} onChange={onChange}
    kernelWasmUrl={kernelWasmUrl} />;
}

window.openOffice = async ({surface, locale, theme, file, bytes}) => {
  document.documentElement.lang = locale;
  document.body.style.margin = '0';
  const host = document.getElementById('root');
  host.style.cssText = 'width:100vw;height:100vh';
  const root = createRoot(host);
  const common = { locale, theme, onError: e => { window.editorError = String(e.error); } };
  const source = new File([Uint8Array.from(atob(bytes), ch => ch.charCodeAt(0))], file,
    {type: surface === 'pdf' ? 'application/pdf' : '', lastModified: 0});
  if (surface === 'pdf') {
    root.render(<PdfViewer {...common} fileName={file} sourceKey={file}
      loadSource={async () => source} wasmUrl={wasmUrl} themePreference={theme}
      onSave={async () => true} />);
  } else {
    const artifact = await importOfficeFile(source);
    if (artifact.kind !== surface) throw Error('Unexpected import type ' + artifact.kind);
    root.render(<Editor kind={surface} initial={artifact.content} common={common} />);
  }
};
