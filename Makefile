.DEFAULT_GOAL := help

VERSION ?= $(shell tr -d '[:space:]' < VERSION)
INSTALL_DIR ?= /Applications
INSTALL_DIR_RESOLVED = $(patsubst ~%,$(HOME)%,$(INSTALL_DIR))

.PHONY: help build dev package install clean test test-fast test-changed test-quiet e2e e2e-fast check smoke fixtures fixtures-check hig-test hig-test-main hig-snapshots hig-snapshots-main screenshots

##@ Help

help: ## Show available targets
	@awk 'BEGIN {FS = ":.*?## "} /^[a-zA-Z0-9_-]+:.*?## / {printf "  \033[36m%-20s\033[0m %s\n", $$1, $$2} /^##@/ {printf "\n\033[1m%s\033[0m\n", substr($$0, 5)}' $(MAKEFILE_LIST)

##@ Build & Install

build: ## Build debug CLI and launcher binaries
	swift build

dev: ## Build and launch Fyluro-dev.app
	./scripts/run-dev-app.sh

package: ## Package release Fyluro.app, zip, and sha256 (override VERSION=x.y.z)
	./scripts/package-macos-app.sh --version $(VERSION)

install: package ## Build Release Fyluro.app and install to $(INSTALL_DIR)
	mkdir -p "$(INSTALL_DIR_RESOLVED)"
	rm -rf "$(INSTALL_DIR_RESOLVED)/Fyluro.app"
	ditto dist/Fyluro.app "$(INSTALL_DIR_RESOLVED)/Fyluro.app"

clean: ## Clean Swift build artifacts and dist/
	swift package clean
	rm -rf dist

##@ Testing

test: ## Run unit tests (swift test)
	swift test

test-fast: ## Run T1 pre-commit tests with quiet output
	./scripts/test-quiet.sh --tier t1

test-changed: ## Run T0 tests scoped to changed git files
	./scripts/test-quiet.sh --changed

test-quiet: ## Run T2 full test suite with quiet output
	./scripts/test-quiet.sh --tier t2

e2e: ## Run all E2E test scripts
	./scripts/run-e2e-tests.sh

e2e-fast: ## Run E2E scripts in quiet mode without hdiutil disk-image tests
	./scripts/run-e2e-tests.sh --quiet --skip-disk-images

check: test e2e ## Run unit tests and E2E tests

smoke: ## Smoke-test packaged dist/Fyluro.app with launcher check
	./scripts/release-app-smoke-test.sh --version $(VERSION) --with-launcher-check

fixtures: ## Build synthetic E2E source card fixtures
	python3 scripts/build-e2e-fixtures.py --synthetic

fixtures-check: ## Verify E2E source card fixtures against manifest
	python3 scripts/build-e2e-fixtures.py --check

##@ UI / HIG

hig-test: ## Run complete macOS HIG UI layout suite
	swift test --filter LauncherHIG

hig-test-main: ## Run main-window macOS HIG UI layout tests only
	swift test --filter LauncherHIGMainWindowTests

hig-snapshots: ## Render Dark Mode HIG PNG snapshots (complete suite)
	FYLURO_RENDER_HIG_SCREENSHOTS=1 swift test --filter "LauncherHIG.*SnapshotsIfRequested"

hig-snapshots-main: ## Render Dark Mode HIG PNG snapshots (main window only)
	FYLURO_RENDER_HIG_SCREENSHOTS=1 swift test --filter LauncherHIGMainWindowTests/testRenderMainWindowHIGSnapshotsIfRequested

screenshots: ## Capture real macOS window screenshots (OUT=, PRESET=all|site, APPEARANCE=dark|light|both, SHOTS=, SHADOW=0|1, OPTIMIZE=0|1, SKIP_BUILD=0|1)
	./scripts/capture-screenshots.sh \
		$(if $(OUT),--out "$(OUT)",) \
		$(if $(PRESET),--preset "$(PRESET)",) \
		$(if $(APPEARANCE),--appearance "$(APPEARANCE)",) \
		$(if $(SHOTS),--shots "$(SHOTS)",) \
		$(if $(filter 1,$(SHADOW)),--shadow,--no-shadow) \
		$(if $(filter 1,$(OPTIMIZE)),--optimize,) \
		$(if $(filter 1,$(SKIP_BUILD)),--skip-build,)
