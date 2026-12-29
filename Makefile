.DEFAULT_GOAL := help
.PHONY: help install lint test test-installer test-python release

help: ## Show this help
	@awk -F ':.*## ' '/^[a-z-]+:.*## / { printf "  %-15s %s\n", $$1, $$2 }' $(MAKEFILE_LIST)

install: ## Install this checkout into the home folder: also a branch, or changes that are not committed
	@INSTALLER_REPO_RAW="file://$(CURDIR)" sh installer.sh

lint: ## Check the shell scripts with shellcheck and the Python syntax
	shellcheck installer.sh hooks/guard.sh scripts/release.sh tests/cases.sh tests/installer_test.sh
	python3 -c 'import ast, sys; [ast.parse(open(f).read(), f) for f in sys.argv[1:]]' hooks/guard.py hooks/update_check.py hooks/workers.py tests/test_guard.py tests/test_launcher.py tests/test_codex.py tests/test_claude.py tests/test_pi.py tests/test_update_check.py tests/test_workers.py tests/test_release.py tests/test_agy.py tests/run.py tests/test_run.py

test: ## Run all tests in parallel (JOBS=1: one by one, PYTEST=0: without pytest)
	@python3 tests/run.py installer python

test-installer: ## Run the installer tests
	@python3 tests/run.py installer

test-python: ## Run the Python tests (FILES=tests/test_guard.py: one file)
	@python3 tests/run.py python $(FILES)

# A VERSION from the environment does not count.
release: ## Make a release: 1.0 -> 1.1, or VERSION=2.0 to select the number
	@sh scripts/release.sh $(if $(filter command,$(origin VERSION)),'$(VERSION)')
