.PHONY: check-generated regenerate install-hooks start-release check-release

# No simulator, network or file updates are needed for the pre-push checks.
check-generated:
	python3 scripts/test_scope_vectors.py
	python3 scripts/check_submission.py
	python3 scripts/gen_isa_csr.py --check
	python3 scripts/gen_lean_artifacts.py --check
	python3 scripts/gen_evidence_manifest.py --check
	python3 scripts/protocol_depth.py --check
	python3 scripts/build_viewer_data.py --check

# Never regenerate frozen RTL, measured scope data or physical signoff results.
regenerate:
	python3 scripts/gen_isa_csr.py --check
	python3 scripts/gen_lean_artifacts.py
	node sim/scope/render-switch.mjs
	python3 scripts/gen_evidence_manifest.py
	python3 scripts/protocol_depth.py
	python3 scripts/build_viewer_data.py
	$(MAKE) check-generated

install-hooks:
	@set -e; \
	if git config --get core.hooksPath >/dev/null; then \
		echo "Custom hooks path configured. Chain .githooks/pre-push from your existing hook." >&2; exit 1; \
	fi; \
	hook=$$(git rev-parse --git-path hooks/pre-push); \
	src="$(CURDIR)/.githooks/pre-push"; \
	if [ "$$(readlink "$$hook" || true)" = "$$src" ]; then exit 0; fi; \
	if [ -e "$$hook" ] || [ -L "$$hook" ]; then echo "Refusing to overwrite $$hook" >&2; exit 1; fi; \
	mkdir -p "$$(dirname "$$hook")"; ln -s "$$src" "$$hook"; echo "Installed $$hook"

start-release: check-generated
	python3 scripts/check_release.py --dispatch

check-release:
	python3 scripts/check_release.py
