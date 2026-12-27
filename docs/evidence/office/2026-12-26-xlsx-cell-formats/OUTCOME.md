# XLSX number formats and solid fills

Host macOS arm64, K 0.9.2. The reference was Aster Office at a24ecc6ea. See the [CLI guide](../../../cli.md#设置-xlsx-数字格式与填充色), [format records](../../../../packages/koffice_xlsx/cell_formats.k) and [paired probe](../../../../scripts/test_aster_cli_native.py).

## Behavior

The previous binary returned use.cli.invalid_usage for number-format and fill. The existing set command can now edit a cell's numeric display code and solid fill with or without a value, formula or alignment change. The workbook writer reuses matching records and chooses new custom IDs above existing and referenced number format IDs. It preserves other cells that share the original format. The direct reader reports the stored code and RGB color. Clearing a fill removes the color from readback.

The first comparison found one mismatch. Unicode spaces around a date alias were treated as literal characters. Alias matching now trims Unicode whitespace, while custom codes preserve their original spacing.

## Verification

- `just lock` regenerated local package hashes. Generated k.lock records have trailing tab delimiters. Handwritten changes passed whitespace checks.
- `target/tools/klang/k test tests/xlsx_alignment_test.k --build --timeout 600 --require-tests --json` passed five tests covering XML escaping, shared styles, ID allocation, bounds, formulas and alignment.
- `just baseline-check gate-boundaries gate-aster-contract` checked 278 baseline scenarios, 29 commands, 23 tools, 150 package sources and 33 contract tests. `just gate-pure-k` verified 159 sources and four binaries.
- A temporary Python probe exercised 70 inputs against the rebuilt main executable and the reference. The 53 successes matched operations, selected format fields and resolved XML records. The 17 failures matched error codes. All five documented commands ran in a new temporary directory. Both get nodes equalled the corresponding edit receipts and the stored value remained 0.125.
- `python3 -B scripts/aster_cli_contract.py --summary` found independent samples for 127 of 400 command-option pairs, 273 without samples, 175 absent from the global spelling table and zero arity conflicts. A shared flag spelling can occur under more than one command.
- `just build sdk-build` produced four binaries and the preview.6 SDK with 60 C functions. `just gate-unit` passed 308 compiled K tests. `just enterprise-cli` passed 11 discovery tests, 16 spreadsheet tests and CLI and MCP probes. The native paired suite made 136 calls per executable with 352 assertions including independent ZIP/XML inspection and unchanged files after rejected edits.
- `just gate-e2e gate-collaboration gate-ab-cli-mcp` passed seven text tests, 102 fixtures, 11 scripted desktop journeys, five collaboration formats, selected paired checks with all 23 MCP tools and Yjs v1 interoperability.
- `just enterprise-markdown aster-journeys` reported 50 projected assertions, zero mismatches and 163 untested in the journey diagnostic. `python3 -B scripts/aster_functional.py` exited 1 with 356 missing checks across 357 requirements. `python3 -B scripts/gate_aster.py --report-only` reported ok=false with 1,079 missing receipts.

## Explicitly not claimed

This covers direct single-cell records in ordinary workbooks with existing xl/styles.xml and cellXfs. Fill edits require a fills collection. Exact display rendering, inherited formats, theme and gradient fills, prefixed worksheet writes, full metadata parity, native GUI and SDK acceptance, Windows and Linux execution, signed releases and full Aster replacement remain unverified. The earlier AppKit host timeout was not retested.
