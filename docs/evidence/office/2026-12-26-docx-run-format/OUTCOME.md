# DOCX run formatting through koffice

The comparison used macOS arm64, K 0.9.2 and the read-only Aster Office 0.312.0 executable at a24ecc6ea. See the [direct CLI examples](../../../cli.md#编辑-docx-文本片段) and [paired tests](../../../../scripts/test_aster_cli_native.py).

## Behavior

The initial executable rejected `set --bold true` as an unknown option. Direct run reads lacked the explicit bold attribute preserved by move and copy. The shared K command catalog now declares five formatting options and reports the three underline choices. The adapter validates these values before passing a run patch to the DOCX package.

The writer updates only the selected run. It distinguishes absent and disabled properties and preserves the other run attributes when changing styles. Replacement text is limited to plain text runs. Direct reads, paragraph and body reads at the requested depth, and edit receipts share the same run representation.

## Verification

- `just lock` regenerated the CLI and DOCX dependency digests. Git flags trailing tabs on those two generated records. Whitespace checks passed on the handwritten changes.
- `target/tools/klang/k test tests/docx_format_test.k --build --timeout 600 --require-tests --json` passed five tests. The new tests cover escaped multilingual content, run and underline attributes, preservation of other runs, explicit false values, property history and rejection of structural text replacement without mutation.
- A temporary exploratory harness under `target/run-format/probe.py` compared 30 calls on the built `target/bin/koffice` with Aster. All nine accepted cases matched operations and the selected style fields. All 21 rejected cases matched error codes.
- `just baseline-check gate-boundaries gate-pure-k gate-aster-contract` verified 278 baseline scenarios, 29 native commands, 23 tools, 147 package files, 156 source files, four executables and 33 contract tests.
- `just enterprise-cli` passed eight discovery and invocation tests, 16 spreadsheet tests and the CLI and MCP probes. The paired CLI suite executed 85 calls per program and checked 243 assertions. It inspected XML properties including bCs and iCs, compared direct formatting after move and copy, and checked that rejected operations left files unchanged.
- The six shell commands in the new guide section ran in a temporary directory. The last read returned 定稿, bold true, italic false and double underline, matching the set receipt.
- `python3 -B scripts/aster_cli_contract.py --summary` reported 289 of 400 reference pairs without independent samples, 193 missing from the shared spelling table, and zero arity conflicts. The spelling table includes a flag used by another command. Only five newly sampled pairs are claimed, all on set.
- `just build sdk-build` built four executables and preview.6 with 60 C functions. `just gate-unit` passed 299 compiled K tests. `just gate-e2e gate-collaboration gate-ab-cli-mcp` passed seven text tests, 102 fixtures, 11 scripted journeys, five collaboration formats and the selected ABBA checks including 23 MCP tools and Yjs v1 interoperability.
- After `just enterprise-markdown aster-journeys`, `python3 -B scripts/aster_functional.py` exited 1 with 356 of 357 checks missing. `python3 -B scripts/gate_aster.py --report-only` recorded ok=false and 1,079 missing receipts. Native desktop evidence is missing or stale and the SDK verification report is absent.

## Explicitly not claimed

Full Aster replacement, complete style resolution, editing arbitrary OOXML runs, hosted SDK acceptance, native GUI acceptance, signed releases and Windows or Linux execution remain unverified. The five options apply to direct body paragraph runs with standard WordprocessingML prefixes. Reading existing font, size, color, language or highlight attributes does not provide setters for them. The comparison covers selected responses and XML fields.
