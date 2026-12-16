.DEFAULT_GOAL := help
.PHONY: help lint test

help: ## Show this help
	@awk -F ':.*## ' '/^[a-z-]+:.*## / { printf "  %-8s %s\n", $$1, $$2 }' $(MAKEFILE_LIST)

lint: ## Check the shell scripts with shellcheck and the Python syntax
	shellcheck installer.sh tests/installer_test.sh
	python3 -c 'import ast, sys; [ast.parse(open(f).read(), f) for f in sys.argv[1:]]' hooks/guard.py hooks/update_check.py tests/test_guard.py tests/test_update_check.py

test: ## Run the installer tests and the hook tests in temporary folders
	sh tests/installer_test.sh
	python3 tests/test_guard.py
	python3 tests/test_update_check.py
