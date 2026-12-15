.DEFAULT_GOAL := help
.PHONY: help lint test

help: ## Show this help
	@awk -F ':.*## ' '/^[a-z-]+:.*## / { printf "  %-8s %s\n", $$1, $$2 }' $(MAKEFILE_LIST)

lint: ## Check the shell scripts with shellcheck
	shellcheck installer.sh tests/installer_test.sh

test: ## Run the installer tests in temporary folders
	sh tests/installer_test.sh
