# Direct DOCX placement commands

Tested on macOS arm64 with K 0.9.2 and read-only Aster Office 0.312.0 at a24ecc6ea. [Invocation guide](../../../cli.md#调整-docx-正文顺序) and [paired test](../../../../scripts/test_aster_cli_native.py).

## Reproduction and changes

The original move and copy commands silently substituted the first paragraph for an unknown source and clamped excessive indexes. On a document containing paragraphs A, B and C and an intervening table, the old text scanner included the table cell paragraph and produced mismatched XML tags. A subsequent read of mixed content grouped all paragraphs before tables.

Kcli now declares parent and relative placement options. The CLI parses the requested placement and emits the result path, node, position and persisted revision. The DOCX domain selects complete XML spans at the requested depth, leaving intervening content untouched. Body readback merges paragraph and table spans in document order. The XML editor keeps new rich content ahead of final section properties.

## Evidence

- `just lock` refreshed the CLI and DOCX digests. The two changed package records have the generator's trailing tabs. Handwritten changes passed whitespace checks.
- `target/tools/klang/k test tests/ooxml_rich_ops_test.k --build --timeout 600 --require-tests --json` passed four tests. Two new cases compare exact XML for nested paragraphs, comments, self-closing elements, run properties and failure without mutation.
- Local exploratory probes under `target/arrange` compared the final `target/bin/koffice` against the independent executable. The 52 placement and error cases in `probe.py`, 20 mixed paragraph cases in `mixed.py` and 20 table cases in `table.py` matched the selected outcomes. These temporary probes are separate from the paired test.
- `just baseline-check gate-boundaries gate-pure-k gate-aster-contract` verified 278 baseline scenarios, 29 native commands, 23 tools, 147 package sources, 156 product sources, four binaries and 33 contract tests.
- `just enterprise-cli` passed seven command discovery and invocation tests, 16 spreadsheet tests and the CLI and MCP probes. The native paired test ran 71 calls per executable and checked 205 assertions. The test validates each file hash and size against the corresponding bytes. It checks the complete returned node against that same executable's reopened document and compares selected fields across executables. It independently inspects ZIP/XML order and bold runs.
- The six documented shell commands ran in a temporary directory. Reading the resulting body yielded 结论, 附录, 结论 in order.
- `python3 -B scripts/aster_cli_contract.py --summary` reports 294 of 400 command-option pairs without independent samples and 199 absent from the shared spelling table. Both counts fell by six. The global table reported zero arity conflicts.
- `just build sdk-build` built four executables and preview.6 with 60 C functions. `just gate-unit` passed 297 compiled K tests. `just gate-e2e gate-collaboration gate-ab-cli-mcp` passed seven text tests, 102 fixtures, 11 scripted desktop journeys, five collaboration formats, 23 MCP tools in the selected ABBA comparison and the Yjs v1 interoperability check.
- After `just enterprise-markdown aster-journeys`, `python3 -B scripts/aster_functional.py` exited 1 with 356 missing checks out of 357. `python3 -B scripts/gate_aster.py --report-only` returned a diagnostic with ok=false and 1,079 missing receipts. Native evidence is missing or stale and the SDK verification report is absent.

## Explicitly not claimed

No full Aster replacement, native desktop acceptance, signed release, Windows or Linux run. The selected DOCX cases cover simple body paragraphs, tables and direct runs within a paragraph. JSON format fields differ for bold runs and table cells. Complex merged tables, duplicated drawing or bookmark identities, tracked changes and all other node kinds remain outside this comparison.
