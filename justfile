# KOffice product and verification tasks. Reference capture is always explicit.
set shell := ["bash", "-euo", "pipefail", "-c"]

default:
    @just --list

# Regenerate the public C API, K capabilities and SDK reference
sdk-generate:
    python3 scripts/sdk_contract.py --write

gate-contract:
    python3 scripts/sdk_contract.py

# Refresh the offline dependency lock after K package changes
lock:
    python3 scripts/toolchain.py lock

# Compile the desktop app, CLI, migration tool and collaboration server and record hashes
build:
    python3 scripts/toolchain.py build

# Build a relocatable SDK with K packages, C ABI, fonts, examples and restricted MCP
sdk-build:
    python3 scripts/sdk_build.py

# Run the AppKit host with local, reviewable editing suggestions
demo-sdk:
    clang -fobjc-arc -framework Cocoa -Itarget/sdk/koffice/include target/sdk/koffice/examples/macos.m -Ltarget/sdk/koffice/lib -lkoffice -Wl,-rpath,@loader_path/koffice/lib -o target/sdk/host-mac
    target/sdk/host-mac target/sdk/koffice/assets/fonts

# Run consumers outside the checkout. Requires both just build and just sdk-build.
gate-sdk:
    python3 -B scripts/test_sdk_assigned_review.py
    python3 scripts/gate_sdk.py
    python3 scripts/test_sdk_evidence.py

# Archive the SDK for integration work without claiming desktop acceptance
sdk-integration:
    python3 scripts/test_sdk_package.py
    python3 scripts/sdk_package.py --integration

# Package the locally verified developer preview without publishing it
sdk-package:
    python3 scripts/test_sdk_package.py
    python3 scripts/sdk_package.py

# Open two local KOffice windows with unique demo credentials and file copies
demo-collaboration:
    python3 scripts/demo_collaboration.py

# Join a TLS room from two local windows and fetch their independent copies
demo-collaboration-tls:
    python3 scripts/demo_collaboration.py --tls

# Regenerate bounded synthetic fixtures
fixtures:
    python3 scripts/generate_fixtures.py

enterprise-fixtures:
    python3 scripts/generate_enterprise_corpus.py

# Validate the frozen read-only Aster Office inventory
baseline-check:
    python3 scripts/baseline.py

gate-boundaries:
    python3 scripts/gate_boundaries.py

gate-pure-k:
    python3 scripts/gate_pure_k.py

gate-formal:
    python3 scripts/gate_formal.py

# Refresh policy.lock after intentional policy contract updates
formal-freeze:
    python3 scripts/gate_formal.py --freeze

gate-unit:
    python3 scripts/gate_unit.py

gate-ab-cli-mcp:
    python3 scripts/gate_ab_cli_mcp.py

gate-e2e:
    python3 -B scripts/test_desktop_arguments.py --app target/bin/koffice
    python3 -B scripts/test_desktop_state.py --app target/bin/koffice
    python3 -B scripts/test_desktop_tabs.py --app target/bin/koffice
    python3 -B scripts/test_desktop_output_aliases.py --app target/bin/koffice
    python3 -B scripts/test_text_files.py
    python3 -B scripts/test_word_desktop.py --app target/bin/koffice
    python3 -B scripts/test_word_desktop_spacing.py --app target/bin/koffice
    python3 -B scripts/test_desktop_xml.py --app target/bin/koffice
    python3 -B scripts/test_word_desktop_namespaces.py --app target/bin/koffice
    python3 -B scripts/test_word_desktop_paragraphs.py --app target/bin/koffice
    python3 -B scripts/test_word_desktop_styles.py --app target/bin/koffice
    python3 -B scripts/test_word_desktop_breaks.py --app target/bin/koffice
    python3 -B scripts/test_word_desktop_headings.py --app target/bin/koffice
    python3 -B scripts/test_word_heading_action.py --app target/bin/koffice
    python3 -B scripts/test_word_desktop_proofing.py --app target/bin/koffice
    python3 -B scripts/test_word_fonts.py --app target/bin/koffice
    python3 -B scripts/test_word_tabs.py --app target/bin/koffice
    python3 -B scripts/test_word_proofing_ranges.py --app target/bin/koffice
    python3 -B scripts/test_word_proofing_action.py --app target/bin/koffice
    python3 -B scripts/test_sheet_alignment.py --app target/bin/koffice
    python3 -B scripts/test_sheet_navigation.py --app target/bin/koffice
    python3 -B scripts/test_sheet_cell_input.py --app target/bin/koffice
    python3 -B scripts/test_sheet_emoji.py --app target/bin/koffice
    python3 -B scripts/test_sheet_derived.py --app target/bin/koffice
    python3 -B scripts/test_notes_desktop.py --app target/bin/koffice
    python3 -B scripts/test_slide_order.py --app target/bin/koffice
    python3 -B scripts/test_pdf_desktop.py --app target/bin/koffice
    python3 -B scripts/test_pdf_insert.py --app target/bin/koffice
    python3 -B scripts/test_pdf_extract.py --app target/bin/koffice
    python3 -B scripts/test_pdf_merge.py --app target/bin/koffice
    python3 -B scripts/test_pdf_pages.py --app target/bin/koffice
    python3 -B scripts/test_aster_markdown_interactions.py --app target/bin/koffice
    python3 -B scripts/test_markdown_table_navigation.py --app target/bin/koffice
    python3 scripts/gate_e2e.py

# Product phase regression suite for the latest desktop shell, persistence,
# WPS-oriented editor behavior, and format-specific Pro paths.
gate-phase:
    python3 -B scripts/test_context_menu_and_scrollbars.py --app target/bin/koffice
    python3 -B scripts/test_phase_c_interactive_ux.py --app target/bin/koffice
    python3 -B scripts/test_phase_d_persistence_roundtrip.py --app target/bin/koffice
    python3 -B scripts/test_phase_e_and_f.py --app target/bin/koffice
    python3 -B scripts/test_phase_g_shell_and_xlsx_pro.py --app target/bin/koffice
    python3 -B scripts/test_phase_h_docx_pro.py --app target/bin/koffice
    python3 -B scripts/test_phase_i_pptx_pro.py --app target/bin/koffice
    python3 -B scripts/test_phase_j_pdf_pro.py --app target/bin/koffice
    python3 scripts/generate_wps_deep_corpus.py
    python3 -B scripts/test_wps_render_parity.py --app target/bin/koffice --deep-corpus tests/fixtures/wps-deep --require-deep-corpus

# Download and verify the pinned test tool without changing the system PATH
bombadil-install:
    python3 scripts/gate_bombadil.py --install

# Real desktop, TLS collaboration, CLI and MCP walks with independent replay
gate-bombadil:
    python3 scripts/gate_bombadil.py
    python3 scripts/test_bombadil.py

# Diagnostic only, never accepted for the complete desktop release gate
bombadil-headless:
    python3 scripts/gate_bombadil.py --headless
    python3 scripts/test_bombadil.py --headless

# Test long-lived document sessions against an independent state model
gate-bombadil-sdk steps="10000":
    python3 scripts/gate_bombadil_sdk.py --steps {{quote(steps)}}

# Each cycle interleaves five open editors and checks undo/redo, review and reopen
gate-bombadil-formats cycles="400":
    python3 scripts/gate_bombadil_formats.py --cycles {{quote(cycles)}}
    python3 scripts/test_bombadil_formats.py

bombadil-replay trace:
    python3 scripts/gate_bombadil.py --reproduce {{quote(trace)}}

gate-collaboration:
    python3 -B -m unittest discover -s tests -p 'test_collab_*.py'
    python3 scripts/gate_collaboration.py

gate-native-e2e:
    python3 scripts/gate_native_e2e.py

# Compile and exercise the portable Linux/Windows KGPUI ABI independently of
# a logged-in desktop session.
gate-native-backends:
    python3 scripts/test_kgpui_portable.py
    python3 scripts/test_kgpui_linux_runtime.py --required
    python3 scripts/test_kgpui_windows_runtime.py --required

# Cross-compile and run the Win32 ABI under Wine. This is emulated evidence,
# so it remains separate from a native Windows host gate.
gate-native-windows-emulated:
    python3 scripts/test_kgpui_windows_runtime.py --required

# Restore the archived frames for this exact OS and architecture, if available
visual-restore:
    python3 scripts/visual_archive.py

# Collect the 280 real Aster frames in an isolated test directory
visual-capture:
    python3 scripts/gate_visual_parity.py --capture-reference

# Diagnose the five default editors against the approved full matrix
visual-smoke:
    python3 scripts/gate_visual_parity.py --smoke

gate-visual-parity:
    python3 scripts/test_visual_parity.py
    python3 scripts/gate_visual_parity.py

gate-perf:
    python3 scripts/gate_perf.py
    python3 scripts/test_perf_evidence.py

# Functional release checks. Pixel comparisons are optional diagnostics. The
# complete Aster functional gate is included so a release cannot be packaged
# while the 278-scenario native evidence set is incomplete.
gates: gate-contract build sdk-build baseline-check gate-boundaries gate-pure-k gate-formal gate-unit gate-sdk gate-ab-cli-mcp gate-e2e gate-phase gate-native-backends gate-native-e2e gate-collaboration gate-bombadil gate-bombadil-sdk gate-bombadil-formats gate-bombadil-markdown gate-aster-migration gate-aster-pilot gate-room-drafts gate-bombadil-drafts gate-aster-functional gate-compat gate-perf

# Produce a signed release only after verification
package-release: gates
    python3 scripts/package_release.py

# Inventory signed enterprise evidence without granting release approval
ga-readiness:
    python3 scripts/gate_ga.py --report-only

# Keep enterprise acceptance independent of the developer preview channel
gate-ga:
    python3 -B scripts/test_enterprise_support.py
    python3 -B scripts/test_onsite_corpus.py
    python3 scripts/test_ga.py
    python3 scripts/gate_ga.py


# Requires the local postgres:16-alpine test image
gate-enterprise-postgres:
    python3 -B scripts/test_enterprise_postgres.py

# Exercise a real SDK consumer with the K client and temporary PostgreSQL instance
gate-postgres-adapter:
    python3 -B scripts/test_postgres_adapter.py

# Real loopback MinIO and PostgreSQL services using local container images
gate-s3-adapter:
    python3 -B scripts/test_s3_adapter.py --with-postgres

enterprise-cli:
    python3 -B tests/test_cli_discovery.py
    python3 -B scripts/test_desktop_discovery.py --app target/bin/koffice --cli target/bin/koffice-cli
    python3 -B scripts/test_bash_completion.py --app target/bin/koffice --cli target/bin/koffice-cli
    python3 -B tests/test_cli_argument_parity.py
    KOFFICE_CLI=target/bin/koffice python3 -B tests/test_cli_argument_parity.py
    python3 -B tests/test_text_scope.py
    python3 -B tests/test_cli_watch.py
    python3 -B tests/test_cli_preview_png.py
    python3 -B tests/test_cli_input_limits.py
    python3 -B tests/test_cli_find_sources.py
    python3 -B tests/test_mcp_contract.py
    python3 -B tests/test_mcp_optional.py
    python3 -B tests/test_sort_header.py
    python3 -B scripts/enterprise_cli.py
    python3 -B scripts/test_aster_cli_native.py
    python3 -B scripts/test_aster_discovery.py
    python3 -B scripts/test_aster_skill_assets.py
    python3 -B scripts/test_aster_package_inputs.py
    python3 -B scripts/test_aster_mcp_sessions.py
    python3 -B scripts/test_aster_semantic_views.py
    python3 -B scripts/test_aster_preview_contract.py
    python3 -B scripts/test_aster_find_replace.py
    python3 -B scripts/generate_replay_templates.py --check
    python3 -B scripts/test_aster_get.py
    python3 -B scripts/test_aster_word_query.py
    python3 -B scripts/test_aster_word_run_namespaces.py
    python3 -B scripts/test_xml_output.py --app target/bin/koffice
    python3 -B scripts/test_aster_word_parts.py
    python3 -B scripts/test_aster_sheet_query.py
    python3 -B scripts/test_aster_slide_queries.py
    python3 -B scripts/test_aster_mutations.py
    python3 -B scripts/test_aster_text_formats.py
    python3 -B scripts/test_aster_word_arrange.py
    python3 -B scripts/test_aster_paragraph_reset.py
    python3 -B scripts/test_aster_structure.py
    python3 -B scripts/test_aster_sheet_copy.py
    python3 -B scripts/test_aster_sheet_rename.py
    python3 -B scripts/test_aster_xlsx_arrange.py
    python3 -B scripts/test_aster_tables.py
    python3 -B scripts/test_aster_filter_sort.py
    python3 -B scripts/test_aster_slide_arrange.py
    python3 -B scripts/test_aster_slide_tables.py
    python3 -B scripts/test_aster_cell_styles.py
    python3 -B scripts/test_aster_validation.py
    python3 -B scripts/test_aster_conditional.py
    python3 -B scripts/test_aster_formulas.py
    python3 -B scripts/test_aster_delimited.py
    python3 -B scripts/test_aster_destinations.py
    python3 -B scripts/test_aster_replay.py
    python3 -B scripts/test_aster_portable_replay.py
    python3 -B scripts/test_aster_rule_replay.py
    python3 -B scripts/test_aster_array_replay.py
    python3 -B scripts/test_aster_pdf.py
    python3 -B scripts/test_aster_annotations.py
    python3 -B scripts/test_aster_shapes.py
    python3 -B scripts/test_aster_replica.py
    python3 -B scripts/test_aster_clients.py
    python3 -B scripts/test_aster_collab_edits.py
    python3 -B scripts/test_aster_collab_sheet.py
    python3 -B scripts/test_aster_collab_pdf.py
    python3 -B scripts/test_aster_collab_presentation.py
    python3 -B scripts/test_aster_collab_document.py
    python3 -B scripts/test_aster_collab_settings.py
    python3 -B scripts/test_aster_collab_structure.py
    python3 -B scripts/test_aster_collab_contract.py
    python3 -B scripts/test_aster_collab_state.py
    python3 -B scripts/test_aster_collab_sync.py
    python3 -B scripts/test_aster_collab_options.py
    python3 -B scripts/test_aster_collab_checkpoint.py
    python3 -B scripts/test_aster_collab_watch.py
    python3 -B scripts/test_aster_collab_concurrent.py
    if [[ "{{os_family()}}" == "unix" ]]; then python3 -B scripts/test_aster_session.py; fi
    if [[ "{{os_family()}}" == "unix" ]]; then python3 -B scripts/test_aster_session_origin.py; fi
    python3 -B tests/test_aster_cli_values.py
    python3 -B scripts/enterprise_mcp.py

# Compare the reference matrix with the engine and scripted desktop. Diagnostic only.
enterprise-markdown:
    python3 -B scripts/test_enterprise_markdown.py
    python3 -B scripts/enterprise_markdown.py --report-only

gate-server:
    python3 scripts/test_sdk_server.py

# Relocate an unsigned developer preview after the full desktop verification.
desktop-package:
    python3 -B scripts/test_sdk_package.py
    python3 -B scripts/desktop_package.py

# Local offline evaluation of the single-writer server and separate storage adapters
server-package:
    python3 -B scripts/test_sdk_package.py
    python3 -B scripts/server_package.py

# Stage four separately built and signed inputs for enterprise acceptance
enterprise-package inputs:
    python3 scripts/enterprise_candidate.py --inputs {{quote(inputs)}}

enterprise-check:
    python3 scripts/enterprise_promote.py --check-only

# Only promote the exact accepted bytes into a local release directory
enterprise-release: gate-ga
    python3 scripts/enterprise_promote.py

# Aster replacement. Sample checks and reviewed enterprise receipts are distinct.
gate-bombadil-markdown:
    python3 -B scripts/gate_bombadil_markdown.py
    python3 -B scripts/test_bombadil_markdown.py

gate-compat:
    KOFFICE_CLI=target/bin/koffice-cli python3 -B tests/test_compat_install.py
    python3 -B scripts/enterprise_mcp.py

# Generate Aster files outside both checkouts, migrate, approve, restart and reopen.
gate-aster-pilot:
    python3 -B scripts/test_aster_pilot.py

gate-bombadil-drafts:
    python3 -B scripts/gate_bombadil_drafts.py

gate-room-drafts:
    python3 -B scripts/gate_room_drafts.py

aster-journeys:
    python3 -B scripts/test_aster_markdown_journeys.py
    python3 -B scripts/test_aster_journeys.py
    python3 -B scripts/aster_journeys.py --report-only

gate-aster-migration:
    python3 -B scripts/test_aster_migration.py

gate-aster-contract:
    python3 -B scripts/test_aster_catalog.py
    python3 -B scripts/test_aster_supplement.py
    python3 -B scripts/test_aster_journeys.py
    python3 -B scripts/test_aster_functional.py
    python3 -B scripts/test_aster_native_trace_runner.py
    python3 -B tests/test_aster_cli_contract.py
    python3 -B scripts/test_aster.py

# Replay scoped contracts with a frozen Aster checkout and an up-to-date SDK.
aster-local-contracts:
    python3 -B scripts/aster_local_contracts.py mcp
    python3 -B scripts/aster_local_contracts.py cli
    python3 -B scripts/aster_local_contracts.py extensions
    python3 -B scripts/aster_local_contracts.py boundary
    python3 -B scripts/aster_local_contracts.py sdk
    python3 -B scripts/aster_local_contracts.py runtime
    python3 -B scripts/aster_local_contracts.py performance

aster-local-appkit: gate-native-e2e
    python3 -B scripts/aster_appkit_contracts.py
    python3 -B scripts/test_aster_native_docx_journey.py --emit-evidence
    python3 -B scripts/test_aster_ga_wps_desktop.py
    python3 -B scripts/test_aster_ga_markdown_matrix.py
    python3 -B scripts/test_aster_ga_markdown_dialog_matrix.py

# Require original observations on the current host, independent of enterprise signing.
gate-aster-functional: gate-aster-contract
    python3 -B scripts/aster_functional.py

# Inventory local checks and evidence gaps. Does not approve a release.
aster-readiness: gate-aster-contract
    python3 -B scripts/aster_native_trace_runner.py --output target/verification/aster/native-trace-plan.json
    python3 -B scripts/gate_aster.py --report-only

gate-aster-editors:
    python3 -B scripts/gate_aster.py --group editors

gate-aster-files:
    python3 -B scripts/gate_aster.py --group files

gate-aster-cli:
    python3 -B scripts/gate_aster.py --group cli

gate-aster-mcp:
    python3 -B scripts/gate_aster.py --group mcp

gate-aster-collab:
    python3 -B scripts/gate_aster.py --group collab

gate-aster-sdk:
    python3 -B scripts/gate_aster.py --group sdk

gate-aster-enterprise:
    python3 -B scripts/gate_aster.py --group enterprise

gate-aster: gate-aster-contract
    python3 -B scripts/gate_aster.py
