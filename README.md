# KOffice

[中文说明](README.zh-CN.md) · [MIT License](LICENSE)

KOffice is a native-first office platform built entirely with **K and KGPUI**. Its core value is simple: keep office documents editable, interoperable, automatable, and verifiable in one direct architecture.

KOffice is designed for teams that need more than a document viewer. A document can move from a native desktop editor to a script, an embedded SDK, a collaboration room, or a controlled model suggestion flow while preserving file content, review history, and explicit approval boundaries.

## What KOffice provides

- **Office formats** — DOCX, XLSX, PPTX, PDF, Markdown, UTF-8 TXT, CSV, TSV, selected HTML/HTM, XLS, and ODS paths.
- **Native desktop editing** — macOS arm64 application with AppKit and GPU-backed KGPUI integration, including document tabs, review, comments, notes, formulas, PDF annotations, and collaboration flows.
- **Direct automation** — one K executable exposes the desktop, CLI, restricted MCP service, migration tools, and structured command schema. There is no extra wrapper CLI layer.
- **Embeddable SDK** — K packages, a stable C ABI, headers, an AppKit host example, and a restricted MCP process for host-controlled editing suggestions.
- **Collaboration** — local and explicitly enabled TLS rooms with roles, synchronized edits, review, history, authorization changes, recovery, and offline export paths under active validation.
- **Evidence-driven quality** — K unit tests, native desktop journeys, format and SDK replay, collaboration checks, Bombadil traces, Z3/TLA+ verification, and performance gates are kept as reviewable artifacts.

## Architecture

KOffice uses pure K for product logic and KGPUI for the native presentation layer. The code follows direct DDD boundaries across document models, services, presentation, SDK, and verification. Dependencies are declared through K packages and locked in `k.lock`. Product execution does not depend on Aster.

The project keeps compatibility and verification explicit. Aster is a read-only reference for comparison, while KOffice owns its document model, runtime, desktop application, services, and SDK.

## Current status

KOffice is a **macOS arm64 developer preview and integration candidate**. The functional release gates and the documented desktop, SDK, collaboration, format, and formal verification suites are available for local reproduction.

Enterprise GA remains gated by external signed evidence and review authority. The current readiness report also records 31 reference-host-only Aster assertions that still need mapped evidence. See [GA readiness](docs/ga-readiness.md) and [Aster replacement status](docs/aster-replacement.md) for the exact boundary.

## Product screenshots

These are real KOffice desktop captures from the visual-parity verification suite. Each image is retained with the scenario and source that produced it.

| Product capture | Verification scenario | Source |
| --- | --- | --- |
| ![KOffice document editor](docs/screenshots/koffice-word.png) | DOCX stable first screen at 1280×800, English light theme | `target/verification/visual-parity/document-1280x800-en-US-light-2x.actual.png`, produced by `just gate-visual-parity` |
| ![KOffice spreadsheet editor](docs/screenshots/koffice-spreadsheet.png) | XLSX stable first screen at 1280×800, Chinese light theme | `target/verification/visual-parity/spreadsheet-1280x800-zh-CN-light-2x.actual.png`, produced by `just gate-visual-parity` |
| ![KOffice presentation editor](docs/screenshots/koffice-presentation.png) | PPTX stable first screen at 900×800, English light theme | `target/verification/visual-parity/presentation-900x800-en-US-light-1x.actual.png`, produced by `just gate-visual-parity` |
| ![KOffice PDF editor](docs/screenshots/koffice-pdf.png) | PDF page view at 900×800, English light theme | `target/verification/visual-parity/pdf-900x800-en-US-light-1x.actual.png`, produced by `just gate-visual-parity` |
| ![KOffice Markdown editor](docs/screenshots/koffice-markdown.png) | Markdown stable first screen at 900×800, Chinese light theme | `target/verification/visual-parity/markdown-900x800-zh-CN-light-1x.actual.png`, produced by `just gate-visual-parity` |

### Real operation GIFs

The GIFs are assembled from real KOffice `--script` operations and successive native surface captures on copies of the listed fixtures. They are short replayable demonstrations, not animated mockups.

| GIF | Operation shown | Validation source |
| --- | --- | --- |
| ![KOffice Word editing replay](docs/screenshots/koffice-word-edit.gif) | Append text, then add a DOCX comment | `scripts/test_word_desktop.py`, `scripts/test_word_desktop_namespaces.py`, fixture `verification/fixtures/docx/doc_01.docx` |
| ![KOffice spreadsheet editing replay](docs/screenshots/koffice-spreadsheet-edit.gif) | Set a number, then write a `SUM` formula | `scripts/test_sheet_derived.py`, `scripts/gate_native_e2e.py`, fixture `verification/fixtures/xlsx/sheet_01.xlsx` |
| ![KOffice Markdown editing replay](docs/screenshots/koffice-markdown-edit.gif) | Insert Markdown text and replay a second edit | `scripts/test_aster_markdown_interactions.py`, fixture `verification/fixtures/md/note_01.md` |
| ![KOffice presentation editing replay](docs/screenshots/koffice-presentation-edit.gif) | Add two slides to a presentation | `scripts/gate_native_e2e.py`, fixture `verification/fixtures/pptx/deck_01.pptx` |

PDF markup remains documented with real static captures and the dedicated [PDF verification guide](docs/pdf.md). The current public CLI schema does not expose the native drag-markup action, so no PDF GIF is presented as if it were a scripted replay.

## Quick start

Requirements are macOS arm64, K 0.9.2, Python 3.9 or newer, `just`, and the native macOS build tools. Set `KOFFICE_K_COMPILER` when the K compiler is outside `PATH`.

```sh
export KOFFICE_K_COMPILER=/path/to/k
just build

# Open a document in the native application
target/bin/koffice --open verification/fixtures/docx/doc_01.docx --gui

# Validate a presentation and emit JSON
target/bin/koffice validate verification/fixtures/pptx/deck_01.pptx --json

# Inspect the structured command schema
target/bin/koffice schema --json
```

Build the embeddable SDK and run its host example with:

```sh
just sdk-build
just demo-sdk
```

The SDK guide is in [sdk/README.md](sdk/README.md). The command and MCP contract is documented in [docs/cli.md](docs/cli.md).

## Verification

Run the checks that match the change you are reviewing. `just gates` runs the core build and release checks. `just gate-native-e2e` exercises real macOS windows and input events. `just gate-collaboration`, `just gate-sdk`, `just gate-formal`, `just gate-perf`, and `just gate-bombadil` cover the corresponding integration and evidence layers.

For enterprise readiness reports, run:

```sh
python3 scripts/test_ga.py
python3 scripts/gate_ga.py --report-only
```

Reports are written below `target/verification/`. The complete command matrix is in [docs/ga-readiness.md](docs/ga-readiness.md).

The current recorded evidence includes 199 passing K unit files with 747 tests, 119 Z3 obligations, 1,743,329 distinct TLA+ states across 42 models, and native desktop, SDK, collaboration, and format replay gates. These figures describe the checked snapshot. They do not grant enterprise GA approval.

## Documentation

- [Aster replacement status](docs/aster-replacement.md)
- [GA readiness and evidence](docs/ga-readiness.md)
- [SDK integration guide](sdk/README.md)
- [Collaboration guide](docs/collaboration.md)
- [Bombadil end-to-end testing](docs/bombadil.md)
- [Desktop preview](docs/desktop-preview.md)
- [Deployment preview](deploy/preview.md)

## Contributing

Keep product logic in pure K, preserve the DDD boundaries, declare dependencies in `k.kcl`, and add reproducible evidence for behavior changes. Follow [AGENTS.md](../AGENTS.md) and run the affected gates before submitting a change.

## License

KOffice is released under the [MIT License](LICENSE).
