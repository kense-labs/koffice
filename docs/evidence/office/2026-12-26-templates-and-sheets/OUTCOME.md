# Desktop templates and legacy spreadsheets

The macOS arm64 desktop build uses K 0.9.2. The read-only reference is Aster a24ecc6ea, Office 0.312.0. Before this change the desktop rejected project-brief creation and returned `unsupported_format` when opening XLS and ODS. The previous file report lacked 14 templates and two extensions.

## Local observations

- `just baseline-check` verified 278 scenario IDs, 29 CLI commands and 23 MCP tools. This is an inventory check.
- `just lock build` built the four executables. `just sdk-build` built preview.6 with 60 C functions. The SDK format contract is unchanged.
- `just gate-boundaries gate-pure-k gate-e2e` passed. The checks covered 116 package files, 126 source files and four executable imports, seven desktop text and spreadsheet tests, 102 fixtures, 11 scripted UI journeys, live sync and the Metal probe.
- `just gate-unit` passed 291 compiled tests against the final dependency lock. `just enterprise-markdown aster-journeys` reported 234 Markdown diagnostics and 50 matching assertions out of 213 in the remaining 44 scenarios. Neither suite claims complete native coverage.
- `just gate-collaboration` passed for the five existing formats. `python3 -B scripts/test_ga.py` passed 30 tests.
- `python3 -B scripts/test_aster_templates.py` independently exported all 14 nonblank templates via Aster with Studio's jsdom. The earlier happy-dom trial emitted empty documents and was discarded. Every ZIP member matched after excluding creation and modification timestamps and per-export Word paragraph and text IDs. SheetJS created two single-sheet samples. It read back the original sheet name and all nine cells after KOffice changed B2 to 苏州 and C3 to 42.5 in both formats.
- `PYTHONPATH=scripts python3 -B target/catalog/relocate.py` exercised the desktop packaging helpers on a temporary archive. The unpacked binary ran from an unrelated directory. All 13 extensions and 18 templates passed and the installation stayed unchanged. This local harness used the preview inputs, archive and smoke functions without producing a release.
- `just gate-aster-files` exited 1 with zero local gaps and six missing receipts. The report at `target/verification/aster/files.json` contains 13 successful single-file samples and 18 successful template creation, editing, save and reopen samples. Existing destinations, mismatched extensions and unknown template IDs were rejected.
- `just gate-aster-functional` passed 33 contract tests and then exited 1. One of 357 requirements had a full observation. Two were mapped, 310 partial and 44 unmapped. The formal report and private onsite interchange trace were unavailable. `python3 -B scripts/gate_aster.py` blocked with 1,079 missing receipts.
- Handwritten changes passed whitespace checks. The K-generated lock changed the surface digest and overall checksum. Git flags the lock format's trailing tabs.

## Explicitly not claimed

No full replacement, signed release, complete native journeys, SDK host approval, Windows or Linux execution, or customer corpus validation. The local samples are independent of enterprise evidence. See [template coverage](../../../aster-replacement.md#桌面模板) and [spreadsheet restrictions](../../../aster-replacement.md#本地旧版表格与-ods). Preserved XML does not establish interactive animation playback, field refresh, formula evaluation or visual parity.
