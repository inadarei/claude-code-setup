.DEFAULT_GOAL := help
.PHONY: help lint test release

help: ## Show this help
	@awk -F ':.*## ' '/^[a-z-]+:.*## / { printf "  %-8s %s\n", $$1, $$2 }' $(MAKEFILE_LIST)

lint: ## Check the shell scripts with shellcheck and the Python syntax
	shellcheck installer.sh hooks/guard.sh scripts/release.sh tests/installer_test.sh
	python3 -c 'import ast, sys; [ast.parse(open(f).read(), f) for f in sys.argv[1:]]' hooks/guard.py hooks/update_check.py hooks/workers.py tests/test_guard.py tests/test_launcher.py tests/test_codex.py tests/test_claude.py tests/test_pi.py tests/test_update_check.py tests/test_workers.py tests/test_release.py tests/test_agy.py

test: ## Run all tests in temporary folders
	sh tests/installer_test.sh
	python3 tests/test_guard.py
	python3 tests/test_launcher.py
	python3 tests/test_codex.py
	python3 tests/test_claude.py
	python3 tests/test_pi.py
	python3 tests/test_update_check.py
	python3 tests/test_workers.py
	python3 tests/test_release.py
	python3 tests/test_agy.py

# A VERSION from the environment does not count.
release: ## Make a release: 1.0 -> 1.1, or VERSION=2.0 to select the number
	@sh scripts/release.sh $(if $(filter command,$(origin VERSION)),'$(VERSION)')
