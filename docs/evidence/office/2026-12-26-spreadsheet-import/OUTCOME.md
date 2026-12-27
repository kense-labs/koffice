# Importing CSV and TSV into populated XLSX worksheets

The comparison ran on macOS arm64 using K 0.9.2 and the read-only Aster Office 0.312.0 binary at a24ecc6ea. KOffice initially rejected import into an occupied sheet and reported a quoted newline as an invalid field. Aster kept adjoining cells and accepted multiline text. The shared K importer now applies just the supplied fields and preserves omitted trailing columns. See [supported inputs and limits](../../../aster-replacement.md#向已有工作表导入-csv-和-tsv).

## Independent checks

- `just baseline-check` verified 278 scenario identifiers, 29 commands and 23 tools.
- `KOFFICE_CLI=../../aster/target/debug/aster-office python3 -B tests/test_sort_header.py` passed all 14 tests. `just enterprise-cli` passed the same 14 on KOffice, then the CLI, native, typed-value and MCP probes. The suite now verifies the occupied-sheet result and the surviving values, filter and pane. It checks invalid input against snapshots of the directory including a pre-existing output file.
- The styled workbook exposed a failure to resolve an alternate relationship prefix. The regression covers a 1904 workbook, two custom row heights, an overwritten formula with a retained extension, an untouched formula and a self-closing row. Another test removes the style part and its package declarations, imports dates twice and checks the new style indexes, relationship and content type.
- `python3 -B target/import/cross.py` used a temporary local harness. Each program created a workbook for the other program to edit at a path containing spaces and Chinese characters. Both writers imported at A1, B2 and B1 in sequence. Initially KOffice could not import a date into the blank Aster workbook because it had no styles part. With the fix, all ten comparisons matched across three result objects, three worksheet cell lists and four metadata nodes. Eight reads used the opposite program. Six revisions matched the actual file lengths and SHA-256 digests.

## Build and verification

- `just lock build sdk-build` built four executables and SDK preview.6 with 60 C functions. `just gate-unit` passed 292 compiled K tests on the final lock, including the new relationship and shared formula rollback test.
- `just gate-boundaries gate-pure-k gate-aster-contract enterprise-cli gate-e2e gate-collaboration` passed. The gates checked 118 package files, 128 source files and four executables, 33 contract tests, seven desktop text tests, 102 fixtures, 11 scripted desktop journeys, live sync, the GPU probe and five collaboration formats. The scripted runner was `python3 scripts/gate_e2e.py` after the fresh build. No headed Studio session was used.
- `python3 -B scripts/aster_cli_contract.py --summary` reported 400 command-option pairs, 300 without independent samples and 167 absent from the argument table. No arity conflicts were reported.
- After refreshing diagnostics with `just enterprise-markdown aster-journeys`, `python3 -B scripts/aster_functional.py` exited 1 with one observed, two mapped, 310 partial and 44 unmapped requirements. `python3 -B scripts/gate_aster.py --report-only` counted 1,079 missing receipts. Native evidence and the SDK acceptance report remain missing or stale.
- Handwritten changes passed whitespace checks. The generated lock changed the OPC, DOCX and XLSX digests and the checksum. Git flags the generator's trailing tabs on the three package lines.

## Explicitly not claimed

No complete Aster replacement, native GUI acceptance, signed release, Windows or Linux execution. Formula-looking delimited fields remain literal text in KOffice. Aster converts valid expressions to formulas. ISO date-times, currency parsing, complex styles and filters, calculation chains, arbitrary worksheet metadata and full mutation history are outside the verified subset. The workbook requests recalculation on open. These checks do not prove fresh cached formula results.
