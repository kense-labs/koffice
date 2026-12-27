# XLSX range sorting and saved sort state

Host macOS arm64, K 0.9.2. The comparison binary was Aster Office 0.312.0 at a24ecc6ea. The starting KOffice CLI rejected a two-key sort on /Sheet1/A1:B4 with use.cli.invalid_usage. Aster reordered A and B while retaining column C in place.

## Observations

- `just baseline-check` verified the reference inventory. `just lock build` regenerated the K package lock and built four executables. A final `just build` incorporated the CLI error-code fix.
- `just gate-boundaries gate-pure-k gate-aster-contract enterprise-cli` passed on the finished build. The gates checked 117 package files, 127 source files and four binaries, 33 contract tests and nine spreadsheet tests. The native and typed CLI probes reported 97 and 85 assertions. A preliminary pure K check run before the build finished correctly rejected the stale build.
- `KOFFICE_CLI=../../aster/target/debug/aster-office python3 -B tests/test_sort_header.py` passed eight of nine tests including all six sorting cases. The existing import test expects refusal on an occupied worksheet. Aster accepts that import. The KOffice suite retains the refusal check.
- `python3 -B target/sorting/cross.py` used a temporary local harness with three data rows and both settings of --case-sensitive. Each program read the other program's output. The four archives matched their individual reported byte lengths and SHA-256 digests. Both comparisons agreed on sheetData, sortState, the returned keys and the reopened semantic node. The permanent tests inspect worksheet XML independently, including sparse rows, styles, bounds, ties, untouched columns, state replacement and removal. Invalid requests check all files before and after the command.
- `python3 -B scripts/aster_cli_contract.py --summary` counted 400 command-option pairs, 300 without an independent sample and 167 absent from the argument table. All four sort options have samples. No option arity conflicts were reported.
- `just gate-unit` passed 291 compiled tests. `just sdk-build` rebuilt preview.6 with 60 C functions after the initial functional check rejected the old SDK.
- `just enterprise-markdown aster-journeys gate-collaboration gate-e2e` completed after the executable build. The diagnostic journeys matched 50 of 213 assertions with 163 untested. Five collaboration formats passed. The scripted end-to-end runner `python3 scripts/gate_e2e.py` passed 102 fixtures, 11 desktop journeys, live sync and the GPU probe. No headed Studio session was used.
- `python3 -B scripts/aster_functional.py` exited 1 with one observation, two mapped, 310 partial and 44 unmapped requirements. `python3 -B scripts/gate_aster.py --report-only` listed 1,079 missing receipts and missing native and SDK evidence. Diagnostic exit status does not grant approval.
- Handwritten files passed whitespace checks. The generated k.lock format retains trailing tabs reported by Git.

## Explicitly not claimed

No complete Aster replacement, release authorization, signed acceptance, Windows or Linux execution, or desktop sorting UI. Coverage is limited to the [documented worksheet subset](../../../aster-replacement.md). It excludes full Unicode case conversion, complex worksheet metadata relocation, nested sort key queries, mutation history and import over existing cells.
