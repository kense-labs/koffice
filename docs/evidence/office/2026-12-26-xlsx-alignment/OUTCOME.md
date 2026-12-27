# XLSX direct cell alignment

Host macOS arm64, K 0.9.2, Aster Office reference a24ecc6ea. See the [CLI guide](../../../cli.md#设置-xlsx-单元格对齐), [alignment writer](../../../../packages/koffice_xlsx/alignment.k) and [paired probe](../../../../scripts/test_aster_cli_native.py).

## Behavior

The old CLI rejected wrap-text and returned no alignment for the reference workbook. The existing set command now accepts horizontal and vertical alignment, wrapping, rotation, indentation, shrink-to-fit and reading order. An edit preserves unrelated xf children and assigns a cloned or reused style only to the addressed cell. Replacing a number or text retains the style. During testing a lowercase address caused the format edit to replace the newly written value with a blank. The value writer now canonicalizes the cell coordinate for storage and readback.

The paired probe initially found different style indices for combined horizontal and vertical edits. Aster also materializes an intermediate horizontal-only style. KOffice writes the final style directly. The probe checks each index against the cell's s attribute, resolves the corresponding xf and compares its alignment attributes with explicit expected values. It also checks the base style and the style count.

## Verification

- `just lock` regenerated package hashes. The generated k.lock records retain tab delimiters. Handwritten changes passed whitespace checks.
- `target/tools/klang/k test tests/xlsx_alignment_test.k --build --timeout 600 --require-tests --json` passed two tests covering a shared style, formula and cache preservation, protection, repeat edits, blank cells, value updates and input bounds.
- `just baseline-check gate-boundaries gate-aster-contract` checked the inventory of 278 scenarios, 29 native commands and 23 tools, 149 K source files and 33 contract tests. `just gate-pure-k` verified 158 sources and four binaries.
- `just enterprise-cli` passed ten discovery tests, 16 spreadsheet tests, CLI and MCP probes. The native paired probe ran 123 calls per program with 326 assertions, including XML checks, failed edits without writes and reopening saved cells.
- A temporary Python harness compared the main executable with Aster on 16 inputs. Ten successes matched operations, selected node fields and resolved XML alignment attributes. Six failures matched error codes. The three guide commands ran in a temporary directory and returned matching write and get nodes for 季度营收.
- `python3 -B scripts/aster_cli_contract.py --summary` found independent samples for 125 of 400 command-option pairs. 275 lack samples, 178 are absent from the global spelling table and zero have arity conflicts.
- `just build sdk-build` produced four executables and the preview.6 SDK with 60 C functions. `just gate-unit` passed 305 compiled K tests. `just gate-e2e gate-collaboration gate-ab-cli-mcp` passed seven text tests, 102 fixtures, 11 scripted desktop journeys, five collaboration formats, selected paired checks with 23 MCP tools and Yjs v1 interoperability.
- `just enterprise-markdown aster-journeys` detected changed inputs during the concurrent SDK build. Repeating the command after the build succeeded. The journey diagnostic reports 50 projected assertions, zero mismatches and 163 untested assertions. `python3 -B scripts/aster_functional.py` exited 1 with 356 missing checks out of 357 requirements. `python3 -B scripts/gate_aster.py --report-only` reported ok=false with 1,079 missing receipts, including native and SDK gaps.

## Explicitly not claimed

Coverage is limited to individual cells in ordinary worksheets with an existing xl/styles.xml and cellXfs. Full format metadata, identical style indices across applications, inherited styles, prefixed worksheet writes, merged region layout, GUI and SDK acceptance, Windows and Linux execution, signed releases and full Aster replacement remain unverified. The previous [AppKit host timeout](../2026-12-26-docx-alignment/OUTCOME.md) was not retested.
