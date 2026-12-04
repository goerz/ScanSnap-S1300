# SPDX-FileCopyrightText: 2026 Michael Goerz
# SPDX-License-Identifier: MIT
#
# scansnap: build, install, and test with SwiftPM and the Command Line Tools.
# `make help` lists the targets. Personal settings live in local.mk (see
# local.mk.example). Works with GNU make 3.81 (macOS) and later.

-include local.mk

PREFIX ?= $(HOME)/.local
CONFIG_DIR ?= $(HOME)/.config/scansnap
# The firmware file for `make firmware`, 1300_0C26.nal. Empty means: look in
# CONFIG_DIR/firmware, then in ScanSnap Manager.
FIRMWARE ?=
FIRMWARE_SEARCH = $(CONFIG_DIR)/firmware/1300_0C26.nal \
	/Applications/ScanSnap/Sub/SSMagAdjust.app/Contents/Resources/Firmware/1300_0C26.nal \
	/Applications/ScanSnap/ScanSnap\ Manager.app/Contents/Resources/Firmware/1300_0C26.nal
EMBEDDED_FIRMWARE = Sources/ScanSnapFirmware/firmware.nal
FIRMWARE_SHA256 := d693c9150fb00442d3f33f103ffb028410cd3cc53cf3d6df0817fb9d596b17f3
# A folder of kept session folders for the tests on recorded scans (personal
# documents, never in git; see local.mk.example).
FIXTURES ?=

SHELL := /bin/bash
.DEFAULT_GOAL := all

# Tools; tests and local.mk can override them.
SWIFT ?= swift
INSTALL ?= install
SHA256 ?= shasum -a 256
SWIFTFLAGS ?=
# SwiftPM caches Package.swift by its text; without this it would not see the
# embedded firmware arrive or leave.
MANIFEST_CACHE ?= --manifest-cache none
# The charset-normalizer extra spares reuse the libmagic that macOS lacks.
UV ?= uv
REUSE ?= uvx --from 'reuse[charset-normalizer]' reuse
# The Command Line Tools keep Swift Testing's macro plugin outside the
# compiler's default search path, so `swift test` needs it named.
DEVELOPER_DIR ?= $(shell xcode-select -p)
TESTING_PLUGINS ?= $(DEVELOPER_DIR)/usr/lib/swift/host/plugins/testing
TESTFLAGS ?= $(if $(wildcard $(TESTING_PLUGINS)),-Xswiftc -plugin-path -Xswiftc $(TESTING_PLUGINS))

# The commit of the build, put into a section of the executable (see
# Sources/ScanSnapCLI/BuildInfo.swift): the short hash, with -dirty when a
# tracked file differs from it, and nothing outside a checkout. The file is
# named after the commit, so the link command changes with it and SwiftPM
# links again.
COMMIT := $(shell [ "$$(git rev-parse --show-toplevel 2>/dev/null)" = "$$(pwd -P)" ] && \
	{ printf '%s' "$$(git rev-parse --short=7 HEAD)"; git diff --quiet HEAD -- 2>/dev/null || printf -- '-dirty'; })
COMMIT_FILE = .build/commit/$(if $(COMMIT),$(COMMIT),none)
LINK_COMMIT = -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __scansnap_vers -Xlinker $(CURDIR)/$(COMMIT_FILE)

RELEASE_BIN = $(shell $(SWIFT) build -c release --show-bin-path)/scansnap
DEBUG_BIN = $(shell $(SWIFT) build --show-bin-path)/scansnap

.PHONY: all build debug commit-file completions install uninstall firmware no-firmware test hardware-test lint reuse check stats clean distclean help

##@ Build

all build: commit-file ## Release build of scansnap
	$(SWIFT) build -c release --product scansnap $(MANIFEST_CACHE) $(LINK_COMMIT) $(SWIFTFLAGS)
	@echo "Built $(RELEASE_BIN) from $(if $(COMMIT),$(COMMIT),no commit)"

debug: commit-file ## Debug build of scansnap
	$(SWIFT) build --product scansnap $(MANIFEST_CACHE) $(LINK_COMMIT) $(SWIFTFLAGS)
	@echo "Built $(DEBUG_BIN) from $(if $(COMMIT),$(COMMIT),no commit)"

commit-file:
	@mkdir -p .build/commit
	@printf '%s' "$(COMMIT)" > "$(COMMIT_FILE)"

# Shell completions; `make completions` writes them here and installs nothing.
COMPLETIONS_DIR = .build/completions

completions: build ## Shell completions for zsh, bash, and fish in .build/completions (not installed)
	$(INSTALL) -d "$(COMPLETIONS_DIR)"
	"$(RELEASE_BIN)" --generate-completion-script zsh > "$(COMPLETIONS_DIR)/_scansnap"
	"$(RELEASE_BIN)" --generate-completion-script bash > "$(COMPLETIONS_DIR)/scansnap.bash"
	"$(RELEASE_BIN)" --generate-completion-script fish > "$(COMPLETIONS_DIR)/scansnap.fish"
	@echo "Wrote $(COMPLETIONS_DIR)/_scansnap, scansnap.bash, and scansnap.fish"

##@ Use

install: build ## Install scansnap into PREFIX/bin
	$(INSTALL) -d "$(PREFIX)/bin"
	$(INSTALL) -m 755 "$(RELEASE_BIN)" "$(PREFIX)/bin/scansnap"
	@echo "Installed $(PREFIX)/bin/scansnap"

uninstall: ## Remove PREFIX/bin/scansnap; keep the configuration and firmware
	rm -f "$(PREFIX)/bin/scansnap"

firmware: ## Find 1300_0C26.nal (FIRMWARE, or the usual places), check its SHA-256, and use it in builds and at runtime
	@file="$(FIRMWARE)"; \
	if [ -z "$$file" ]; then for f in $(FIRMWARE_SEARCH); do [ -f "$$f" ] && { file="$$f"; break; }; done; fi; \
	[ -n "$$file" ] || { echo "no 1300_0C26.nal found; set FIRMWARE to its path (in local.mk or on the command line)" >&2; exit 1; }; \
	sum=$$($(SHA256) "$$file" | cut -d' ' -f1) || exit 1; \
	if [ "$$sum" != "$(FIRMWARE_SHA256)" ]; then echo "$$file: SHA-256 $$sum, expected $(FIRMWARE_SHA256)" >&2; exit 1; fi; \
	echo "Using $$file"; \
	$(INSTALL) -m 644 "$$file" "$(EMBEDDED_FIRMWARE)" && \
	$(INSTALL) -d "$(CONFIG_DIR)/firmware" && \
	{ [ "$$file" -ef "$(CONFIG_DIR)/firmware/1300_0C26.nal" ] || $(INSTALL) -m 644 "$$file" "$(CONFIG_DIR)/firmware/1300_0C26.nal"; }
	@echo "Builds now embed the firmware: never publish such a binary. 'make no-firmware' undoes this."

no-firmware: ## Build without the firmware embedded (it is still loaded from CONFIG_DIR at runtime)
	rm -f "$(EMBEDDED_FIRMWARE)"

##@ Test

# Release: the imaging tests process whole pages, about 100 times faster
# than in a debug build. No test relies on assert.
test: ## Unit tests (no scanner needed)
	SCANSNAP_FIXTURES="$(FIXTURES)" $(SWIFT) test -c release $(MANIFEST_CACHE) $(TESTFLAGS) $(SWIFTFLAGS)

hardware-test: ## Tests that drive the scanner; needs it connected, the chute open, and you at it
	SCANSNAP_HARDWARE=1 SCANSNAP_FIXTURES="$(FIXTURES)" $(SWIFT) test -c release $(MANIFEST_CACHE) $(TESTFLAGS) $(SWIFTFLAGS) --no-parallel --filter Hardware

##@ Check

# The compiler colors its diagnostics (and links them) even into a pipe, so
# the escapes go before the warnings are matched.
lint: ## Build from scratch and fail on any compiler warning in Sources/ or Tests/
	@$(SWIFT) package clean
	@out=$$($(SWIFT) build --build-tests $(MANIFEST_CACHE) $(TESTFLAGS) $(SWIFTFLAGS) 2>&1); status=$$?; \
	warnings=$$(perl -pe 's/\e\[[0-9;]*m//g; s/\e\]8;;.*?\e\\//g' <<<"$$out" | grep -E "^$(CURDIR)/(Sources|Tests)/.*: warning:" | sort -u); \
	if [ $$status -ne 0 ]; then echo "$$out" >&2; exit $$status; fi; \
	if [ -n "$$warnings" ]; then echo "$$warnings" >&2; exit 1; fi; \
	echo "No warnings"

reuse: ## Check copyright and license information against the REUSE specification
	$(REUSE) lint

check: lint reuse test ## lint and reuse, then test

##@ Project

stats: ## Lines of code, declarations, tests, docs, and history
	@$(UV) run --quiet Tools/stats.py

clean: ## Remove build products; keep fetched dependencies
	$(SWIFT) package clean

distclean: ## Remove .build/ entirely
	rm -rf .build

help: ## The grouped listing of targets
	@awk 'BEGIN { FS = ":.*## " } \
		/^##@/ { printf "\n%s\n", substr($$0, 5) } \
		/^[a-zA-Z0-9_-]+( [a-zA-Z0-9_-]+)*:.*## / { printf "  %-16s %s\n", $$1, $$2 }' $(firstword $(MAKEFILE_LIST))
