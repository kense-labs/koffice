// Test-only Aster reader. Run with bun -e in the pinned Office checkout.
import { init } from "./node_modules/@embedpdf/pdfium/dist/index.js";

const api = await init({ wasmBinary: await Bun.file("dist/pdfium.wasm").arrayBuffer() });
const heap = api.pdfium;
const bytes = new Uint8Array(await Bun.file(Bun.argv[1]).arrayBuffer());

function inspectPage(doc, index) {
  const page = api.FPDF_LoadPage(doc, index);
  if (!page) throw Error("Page unavailable");
  const box = heap._malloc(16);
  try {
    if (!box || !api.FPDFPage_GetMediaBox(page, box, box + 4, box + 8, box + 12))
      throw Error("Missing media box");
    const [left, bottom, right, top] = new Float32Array(heap.HEAPU8.buffer, box, 4);
    const text = api.FPDFText_LoadPage(page);
    if (!text) throw Error("Missing page text");
    try {
      const count = api.FPDFText_CountChars(text);
      if (count < 1 || count > 256) throw Error("Unexpected fixture text length");
      const chars = Array.from({length: count}, (_, i) => api.FPDFText_GetUnicode(text, i));
      return {width: right-left, height: top-bottom, rotation: 90 * api.FPDFPage_GetRotation(page),
              text: String.fromCodePoint(...chars)};
    } finally {
      api.FPDFText_ClosePage(text);
    }
  } finally {
    heap._free(box);
    api.FPDF_ClosePage(page);
  }
}

api.FPDF_InitLibrary();
const input = heap._malloc(bytes.length);
try {
  if (!input) throw Error("Allocation failed");
  heap.HEAPU8.set(bytes, input);
  const doc = api.FPDF_LoadMemDocument(input, bytes.length, "");
  if (!doc) throw Error("Reference reopen failed");
  try {
    const count = api.FPDF_GetPageCount(doc);
    if (count !== 3) throw Error("Unexpected page count");
    const pages = Array.from({length: count}, (_, i) => inspectPage(doc, i));
    const writer = api.PDFiumExt_OpenFileWriter();
    if (!writer) throw Error("No file writer");
    try {
      if (!api.FPDF_SaveAsCopy(doc, writer, 0)) throw Error("Reference save failed");
      const size = api.PDFiumExt_GetFileWriterSize(writer);
      if (size <= 0 || size > 1048576) throw Error("Unexpected fixture size");
      const out = heap._malloc(size);
      try {
        if (!out || api.PDFiumExt_GetFileWriterData(writer, out, size) !== size)
          throw Error("Incomplete reference output");
        await Bun.write(Bun.argv[2], heap.HEAPU8.slice(out, out + size));
      } finally {
        heap._free(out);
      }
    } finally {
      api.PDFiumExt_CloseFileWriter(writer);
    }
    console.log(JSON.stringify(pages));
  } finally {
    api.FPDF_CloseDocument(doc);
  }
} finally {
  heap._free(input);
  api.FPDF_DestroyLibrary();
}
