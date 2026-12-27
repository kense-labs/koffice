# DOCX paragraph alignment

Host macOS arm64, K 0.9.2. The read-only reference is Aster Office at a24ecc6ea. See the [CLI guide](../../../cli.md#设置-docx-段落对齐) and [paired probe](../../../../scripts/test_aster_cli_native.py).

## Behavior

Before this change KOffice rejected `set --align justify`. An independent text-only edit on a paragraph with keepNext, right alignment and a revision attribute dropped the entire property block. The reference retained it. Both paths now use the same DOCX paragraph writer. Formatting alone retains the runs. Full paragraph replacement writes one text run. The schema exposes four inputs, with `justify` stored and reported as `both`. The query path uses the same paragraph serializer as get.

## Verification

- `just lock` regenerated package hashes. The generated lockfile contains trailing tab delimiters. Handwritten changes passed whitespace checks.
- `target/tools/klang/k test tests/docx_format_test.k --build --timeout 600 --require-tests --json` passed nine tests including two new paragraph cases.
- `just build sdk-build` produced four executables and the preview.6 SDK with 60 C functions. `just baseline-check gate-boundaries gate-aster-contract` covered 278 scenarios, 29 commands, 23 tools, 148 K source files and 33 contract tests. `just gate-pure-k` rejected incomplete build outputs during compilation and passed after the build for 157 sources and four binaries.
- `python3 -B scripts/aster_cli_contract.py --summary` found 119 of 400 command-option pairs with independent samples. 281 lack samples and 184 are missing from the global spelling table. There were no arity conflicts.
- A temporary probe compared the main executable to Aster on ten inputs. Five successful node objects and five rejection codes matched. The guide's three alignment commands ran on a new DOCX containing 草稿. The receipt matched the query result and get returned both as the alignment.
- `just enterprise-cli` passed nine discovery tests and 16 spreadsheet tests plus CLI and MCP probes. The native comparison exercised 109 calls per binary with 297 assertions covering edits, ZIP/XML inspection, query, reopen and rejected requests without writes.
- `just gate-unit` passed 303 compiled K tests. `just gate-e2e gate-collaboration gate-ab-cli-mcp` passed seven text file tests, 102 fixtures, 11 scripted desktop journeys, five collaboration formats and selected paired checks with 23 MCP tools and Yjs v1 interoperability.
- `just gate-sdk` exited 1 after the relocated preview2-host smoke test timed out at 60 seconds. A process sample showed the AppKit main thread waiting for events. This also occurred in the [local file run](../2026-12-26-local-files/OUTCOME.md). Native host acceptance still requires a functioning graphical session.
- After `just enterprise-markdown aster-journeys`, `python3 -B scripts/aster_functional.py` exited 1 with 356 missing checks across 357 requirements. `python3 -B scripts/gate_aster.py --report-only` reported ok=false with 1,079 missing receipts, including native and SDK gaps.

## Explicitly not claimed

The alignment scope is direct DOCX body paragraphs with standard Word prefixes. Whole-paragraph text replacement discards inline content including run styles. Style inheritance, alignment for other formats, native GUI acceptance, SDK compatibility, Windows and Linux execution, signed releases and full Aster replacement remain unverified.
