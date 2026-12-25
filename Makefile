.DEFAULT_GOAL := help
.PHONY: help lint test test-installer test-python release

help: ## Show this help
	@awk -F ':.*## ' '/^[a-z-]+:.*## / { printf "  %-15s %s\n", $$1, $$2 }' $(MAKEFILE_LIST)

lint: ## Check the shell scripts with shellcheck and the Python syntax
	shellcheck installer.sh hooks/guard.sh scripts/release.sh tests/installer_test.sh
	python3 -c 'import ast, sys; [ast.parse(open(f).read(), f) for f in sys.argv[1:]]' hooks/guard.py hooks/update_check.py hooks/workers.py tests/test_guard.py tests/test_launcher.py tests/test_codex.py tests/test_claude.py tests/test_pi.py tests/test_update_check.py tests/test_workers.py tests/test_release.py tests/test_agy.py

test: ## Run all tests in parallel, in temporary folders
	@$(MAKE) -j2 test-installer test-python

test-installer: ## Run the installer tests (JOBS=1: one by one)
	sh tests/installer_test.sh

# One pytest for all files: it starts one worker for each core. Its output comes at the end, not between the installer cases.
FILES = $(wildcard tests/test_*.py)
test-python: ## Run the Python tests (FILES=tests/test_guard.py: one file)
	@if command -v uv >/dev/null; then \
		out=$$(uv run --no-project --python "$$(command -v python3)" --with pytest --with pytest-xdist pytest -q -n auto -p no:cacheprovider $(FILES) 2>&1); \
		status=$$?; printf '%s\n' "$$out"; exit $$status; \
	else \
		echo 'uv is missing: the tests run one by one.'; \
		status=0; for f in $(FILES); do echo "$$f"; python3 "$$f" || status=1; done; exit $$status; \
	fi

# A VERSION from the environment does not count.
release: ## Make a release: 1.0 -> 1.1, or VERSION=2.0 to select the number
	@sh scripts/release.sh $(if $(filter command,$(origin VERSION)),'$(VERSION)')
