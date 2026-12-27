# DOCX font and character style edits

Host macOS arm64, K 0.9.2, read-only Aster Office 0.312.0 at a24ecc6ea. See the [guide](../../../cli.md#编辑-docx-文本片段), [style values](../../../../packages/koffice_docx/run_style.k) and [paired test](../../../../scripts/test_aster_cli_native.py).

## Observations

The previous KOffice binary rejected font, size, color and highlight options. The reference writes four script-specific font attributes and stores Word sizes as integer half-points. It rejects a size of 12.25pt without rounding. Setting explicit colors and fonts removes conflicting theme references.

The seven new set options support direct DOCX runs. The K command adapter passes values through the DOCX domain's property setters. Schema and help expose the choices for highlight, vertical script and capitalization. The writer retains unrelated attributes, escapes XML values and preserves source text when changing capitalization. The reader maps Word highlight spelling to the CLI spelling.

## Verification

- `just lock` refreshed two local package hashes. Git reports two generated records with trailing tabs. Handwritten changes passed whitespace checks.
- `target/tools/klang/k test tests/docx_format_test.k --build --timeout 600 --require-tests --json` passed seven tests. New cases cover conflicting themes, language variants, special characters, size bounds and unsupported fractional sizes.
- The exploratory harness `target/fonts/full.py` compared the final `target/bin/koffice` with the reference on 51 inputs. The 23 accepted cases matched the selected format objects. The 28 rejected cases matched error codes. The harness was temporary.
- `just baseline-check gate-boundaries gate-pure-k gate-aster-contract` checked 278 reference scenarios, 29 native commands, 23 tools, 148 K package files, 157 product files, four binaries and 33 contract tests.
- The six documented commands ran in a clean temporary directory. The last read matched the edit receipt including 宋体, 12.5pt, 205080, yellow, baseline and zh-CN.
- `python3 -B scripts/aster_cli_contract.py --summary` reported 282 of 400 command-option pairs lacking independent samples, 185 absent from the global spelling table and zero arity conflicts. Seven new pairs have paired samples. The spelling count also includes an option shared with another command.
- `just build sdk-build` built four executables and the preview.6 SDK with 60 C functions. `just gate-unit` passed 301 compiled K tests. `just enterprise-cli` passed nine discovery and invocation tests, 16 spreadsheet tests and the native CLI, value and MCP probes. The native CLI suite executed 97 calls per program and checked 271 assertions including independent ZIP/XML inspection and unchanged files after rejected calls.
- `just gate-e2e gate-collaboration gate-ab-cli-mcp` passed seven text tests, 102 fixtures, 11 scripted journeys, five collaboration formats, selected ABBA checks with all 23 MCP tools and Yjs v1 interoperability.
- After `just enterprise-markdown aster-journeys`, `python3 -B scripts/aster_functional.py` exited 1 with one observed requirement, two mapped, 310 partial and 44 unmapped. `python3 -B scripts/gate_aster.py --report-only` reported `ok=false` and 1,079 missing receipts. Local blockers include native evidence, CLI gaps, the SDK verification report and preview release checks.

## Explicitly not claimed

Coverage is limited to direct body paragraph runs with standard WordprocessingML prefixes. Language validation checks tag shape without consulting a registry. Full style inheritance, other Office formats, font installation or embedding, GUI acceptance, signed releases, native Windows and Linux runs and full Aster Office replacement remain unverified.
