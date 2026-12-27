# Direct KOffice commands

On macOS arm64 with K 0.9.2, the previous executable returned desktop dimensions for `koffice schema --json`. The main executable now dispatches commands directly. Help and completion use the invoked program name. The independent `koffice-cli` executable remains available for existing scripts and compatibility installs.

- `just lock build` built four executables. `just gate-boundaries gate-pure-k enterprise-cli gate-e2e` passed, including six discovery tests, 16 spreadsheet tests, seven text tests, 102 fixtures and 11 scripted desktop journeys.
- `just gate-aster-contract` passed 33 tests. The discovery tests compare both entry points, check all three completion shells, exercise desktop home and version flags, and require the removed intermediate command to return an invalid usage error.
- `python3 -B target/formula-import/doc_check.py` ran the nine commands in the [guide](../../../cli.md) in a temporary directory and verified C1 before and after recalculation. The local harness is outside the shipped tests. The handwritten changes passed whitespace checks.

## Explicitly not claimed

No Windows or Linux run, interactive desktop acceptance, signed packaging or full Aster Office parity.
