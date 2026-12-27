# KOffice local files and blank templates

On macOS arm64 with K 0.9.2, the original desktop executable rejected TXT, CSV, TSV, HTML and HTM with `unsupported_format`. The reference checkout was read-only. `just baseline-check` verified Aster a24ecc6ea and inventoried 278 scenarios, 29 commands and 23 tools.

The new paths edit UTF-8 local files in the document and spreadsheet surfaces. See [format limits and template IDs](../../../aster-replacement.md#本地文本文件). Desktop template creation uses `--create-template ID PATH`. The initial file and the edited copy are checked independently.

## Verification

- `just lock build` followed by `just build` after adding desktop templates built four executables. `just sdk-build` built preview.6 with 60 C functions. An intermediate SDK build detected changing inputs and an intermediate E2E run rejected the stale build. Both were rerun with the final sources.
- `just gate-boundaries` passed for 114 files. `just gate-unit` passed 291 tests with the final dependency lock. `just gate-e2e` passed on 102 fixtures and 11 desktop journeys with live sync and native GPU checks. `python3 -B scripts/test_text_files.py` passed four tests including eight rejected inputs. The text tests ran separately on the final build and are now in the E2E recipe.
- `just gate-collaboration` passed for the five existing formats.
- `just gate-aster-files` blocked. In `target/verification/aster/files.json`, 11 of 13 extension samples and 4 of 18 template samples passed. XLS, ODS and 14 templates remain unverified. Six file receipts are missing.
- `just enterprise-markdown` reported 234 diagnostic cases. `just aster-journeys` matched 50 assertions with 163 untested. Neither report counts any complete scenarios.
- `just gate-aster-functional` passed 33 contract tests then blocked with 1 observed, 2 mapped, 310 partial and 44 unmapped requirements. `just gate-formal` stopped because ControlledDraftLease.tla and ControlledDraftLease.cfg are present outside the locked inventory. All previously locked model digests match. The model lock was left unchanged.
- `just gate-native-e2e` failed to acquire a visible key window. `just gate-sdk` timed out at the relocated AppKit preview2 host after 60 seconds. A logged-in graphical session is required to retest.
- `just gate-aster` blocked with 1,079 missing receipts. No reviewed enterprise build authority was available. CLI coverage still lacks 168 command and option pairs in the K argument table and 301 independent expectations.
- The handwritten diff passed whitespace checks. The generated k.lock retains trailing tabs reported by Git. Relative to the starting working copy only the surface package digest and the lock checksum changed.

## Explicitly not claimed

No full replacement, signed release, customer migration, Windows or Linux run. Local text support does not extend the SDK, batch migration or collaboration formats. The HTML subset rejects nested markup. The delimited editor stores literal values. Template tests verify initial file content, subsequent edits and reopen. Native placeholder interaction and rendering parity are unverified.
