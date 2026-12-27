# KOffice command discovery and XLSX formula writes

The host was macOS arm64 with K 0.9.2. The independent executable was Aster Office 0.312.0 at a24ecc6ea. All edits were made in the KOffice checkout.

## Findings and changes

- The original delimited importer stored `=A1+B1` as text. Direct formula assignment wrote a zero before evaluation. Both paths now validate in `koffice_formula` and write through `koffice_xlsx`. The read model exposes the expression and cache state.
- The first ABBA run failed when Aster read B3. Replaying the preceding writes showed two rows with index 1 after setting A1 and B1 individually. The formula writer rejected the duplicate. The shared OOXML editor now inserts rows and cells by address. The regression also covers insertion before a later row, insertion before a later column and replacement.
- The new [command catalog](../../../../packages/koffice_cli/catalog.k) exposes 61 executable paths and three groups. Both entry points use the [same parser and router](../../../../packages/koffice_cli/router.k). The domain packages stay below the application adapter in the dependency checks.
- The initial pure K check flagged two non-source files in the dependency tree. [License and provenance](../../../../assets/kcli/ORIGIN.md) now live under assets. Both release recipes include the MIT notice. A local call to `desktop_package.inputs()` found all 27 declared inputs and matched the notice bytes to the source.

## Comparison coverage

- `KOFFICE_CLI=../../aster/target/debug/aster-office python3 -B tests/test_sort_header.py` passed 16 tests on Aster. The two added tests check formula XML, uncached reads, recalculation, replacement, escaping, byte and character offsets, and unchanged files after invalid input.
- The local exploratory harness `python3 -B target/formula-import/probe.py target/bin/koffice-cli` compared 44 delimited fields with the same harness run against Aster. All 26 accepted fields matched the sampled cell child tags and text. The 18 rejections matched error codes and offsets. Six English explanations differed. The temporary harness is outside the shipped tests.
- `python3 -B scripts/aster_cli_contract.py --summary` reported 54 reference commands, 400 command-option pairs, 300 without independent samples and zero arity conflicts. The shared spelling table now lacks 205 pairs, up from 167 when the old parser counted unused flags. This global comparison cannot establish command-specific coverage.

## Build and verification

- `just lock` and `just build` verified the offline graph and built four executables. `just baseline-check gate-boundaries gate-pure-k gate-aster-contract` verified the pinned 278 scenarios, 29 native commands and 23 tools, 147 package sources, 156 product sources, four binaries and 33 contract tests.
- The nine commands in the first [CLI example](../../../cli.md) ran in a clean temporary directory with the built desktop executable in CLI mode. C1 moved from an uncached expression to a cached value of 5. All nine JSON responses reported success.
- Handwritten paths passed whitespace checks. Compared with the pre-change lock, Git reports seven lines with generator-produced trailing tabs. The lock includes the new kcli and koffice_cli packages and refreshed formula, DOCX and XLSX digests.
- `just sdk-build` built SDK 0.1.0-preview.6 with 60 C functions. `just gate-unit` passed 295 compiled K tests on the final lock. `just enterprise-cli` passed five discovery and entry-point tests, 16 spreadsheet tests and the native CLI, value and MCP probes. The sampled enterprise CLI comparison reported zero differences.
- `just gate-e2e gate-collaboration gate-ab-cli-mcp gate-compat` passed seven text tests, 102 fixtures, 11 scripted desktop journeys, five collaboration formats, the selected ABBA comparison with 23 MCP tools and KOffice/Rust Yrs interoperability, and five offline provider tests.
- `just enterprise-markdown aster-journeys` refreshed the diagnostics. Among 213 journey assertions, 50 were projected with zero mismatches and 163 remain untested. `python3 -B scripts/aster_functional.py` exited 1 with one observed, two mapped, 310 partial and 44 unmapped requirements. `python3 -B scripts/gate_aster.py --report-only` completed with `ok=false`, 1,079 missing receipts, missing or stale native evidence and a missing SDK verification report.

## Explicitly not claimed

Full Aster Office replacement, complete command and option parity, full Excel expression evaluation, headed native acceptance, Windows or Linux execution, signed packaging and enterprise readiness remain unverified. The pinned kcli source snapshot was built offline from the tagged modules. No upstream release archive digest was verified. Schema metadata describes the invocation and primary effects. It does not capture every combination of arguments, document types or required permissions.
