# Shortcuts for the scripts in scripts/. Goals run in order, e.g.: make dev reset-permissions run
# Building and testing need macOS. `make workflows` runs on Linux.
# The app name and bundle ID come from scripts/config.sh.
SHELL := /bin/bash
.DEFAULT_GOAL := help
.PHONY: help dev build dmg test workflows reset-permissions run hooks tag

help: ## list the commands
	@awk -F ':.*## ' '/^[a-z-]+:.*## /{ printf "  make %-18s %s\n", $$1, $$2 }' $(MAKEFILE_LIST)

dev: ## development build in dist/: logs state names and sound levels, never what was said
	scripts/bundle.sh --dev

build: ## production build in dist/: no logging code (bundle.sh checks the binary)
	scripts/bundle.sh

dmg: ## disk image of the app in dist/, with the window of a release (signed as that app: ad hoc by default)
	@source scripts/config.sh; scripts/make-dmg.sh "dist/$$APP_NAME.app" "dist/$$RELEASE_DMG"

test: ## unit tests, with the security rules of the sources (SourcePolicyTests)
	swift test --arch arm64

workflows: ## audit the GitHub workflows with zizmor (on Linux)
	scripts/zizmor.sh

# Every ad hoc build has a new signature, which orphans the old Microphone and Accessibility grants
# (System Settings still shows them as on). This quits the app and clears both, so it can ask again.
reset-permissions: ## quit the app and clear its Microphone and Accessibility grants
	@set -euo pipefail; \
	[[ "$$(uname)" == Darwin ]] || { echo "error: run this on the Mac where you use the app" >&2; exit 1; }; \
	source scripts/config.sh; \
	[[ "$$BUNDLE_ID" =~ ^[A-Za-z0-9.-]+$$ ]] || { echo "error: unexpected BUNDLE_ID '$$BUNDLE_ID'" >&2; exit 1; }; \
	pkill -x "$$APP_NAME" || true; \
	tccutil reset Microphone "$$BUNDLE_ID"; \
	tccutil reset Accessibility "$$BUNDLE_ID"; \
	echo "Next: make run (or open dist/$$APP_NAME.app from Finder), then Allow… and Open Settings… in the setup window."

run: ## open the app in dist/ the way Finder does (not from the terminal, which would borrow its permissions)
	@source scripts/config.sh; open "dist/$$APP_NAME.app"

hooks: ## use the hooks in .githooks/ in this clone (pre-push refuses a tag that is not the app version)
	git config core.hooksPath .githooks

tag: ## tag origin/main with the version in its Info.plist and push that tag, which starts a release
	scripts/push-tag.sh
