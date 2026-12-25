# KOffice build & seven-gate verification recipes

set shell := ["bash", "-euo", "pipefail", "-c"]

default:
    @just --list

# Lock K workspace dependencies offline
lock:
    python3 scripts/toolchain.py lock

# Build koffice-cli and koffice native binaries
build:
    python3 scripts/toolchain.py build

# Regenerate bounded synthetic fixtures (5 formats x 12+ samples)
fixtures:
    python3 scripts/generate_fixtures.py

# Regenerate enterprise GA corpus fixtures
enterprise-fixtures:
    python3 scripts/generate_enterprise_corpus.py

# Gate 1: Architecture boundaries, dependency DAG, FFI allowlist, zero forbidden runtimes
gate-boundaries:
    python3 scripts/gate_boundaries.py

# Gate 2: Formal verification (k verify Z3 cross-check + independent Z3 replay + TLC TLA+)
gate-formal:
    python3 scripts/gate_formal.py

# Freeze policy.lock after intentional policy contract updates
formal-freeze:
    python3 scripts/gate_formal.py --freeze

# Gate 3: Frozen-source complete K unit test suite
gate-unit:
    python3 scripts/gate_unit.py

# Gate 4: Symmetric ABBA CLI & MCP comparison against read-only aster-office baseline
gate-ab-cli-mcp:
    python3 scripts/gate_ab_cli_mcp.py

# Gate 5: End-to-end fixture round-trip, corrupt rejection, and headless GUI probes
gate-e2e:
    python3 scripts/gate_e2e.py

# Gate 6: KGPUI offscreen visual-parity verification (1280x800, 900x700 & 640x900, Light & Dark)
gate-visual-parity:
    python3 scripts/gate_visual_parity.py

# Gate 7: Enterprise GA performance & scalability SLA benchmark gate
gate-perf:
    python3 scripts/gate_perf.py

# Package reproducible Ed25519-signed Enterprise GA release bundle
package-release:
    python3 scripts/package_release.py

# Run all 7 milestone gates in order
gates: gate-boundaries gate-formal gate-unit gate-ab-cli-mcp gate-e2e gate-visual-parity gate-perf
