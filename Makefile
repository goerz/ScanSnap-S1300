# SPDX-FileCopyrightText: 2026 Michael Goerz
# SPDX-License-Identifier: MIT
#
# scansnap: build, install, and test with SwiftPM and the Command Line Tools.
# `make help` lists the targets. Personal settings live in local.mk (see
# local.mk.example). Works with GNU make 3.81 (macOS) and later.

-include local.mk

PREFIX ?= $(HOME)/.local
CONFIG_DIR ?= $(HOME)/.config/scansnap
# The firmware file for `make firmware`, 1300_0C26.nal.
FIRMWARE ?=
FIRMWARE_MD5 := 0132e3264bab0d64eb81b39b564fde6e
# Raw session folders for the imaging tests (personal documents, never in the
# repository): a colon-separated list of directories.
FIXTURES ?=

SHELL := /bin/bash
.DEFAULT_GOAL := all

# Tools; tests and local.mk can override them.
SWIFT ?= swift
INSTALL ?= install
MD5 ?= md5 -q
SWIFTFLAGS ?=
# The charset-normalizer extra spares reuse the libmagic that macOS lacks.
REUSE ?= uvx --from 'reuse[charset-normalizer]' reuse
# The Command Line Tools keep Swift Testing's macro plugin outside the
# compiler's default search path, so `swift test` needs it named.
DEVELOPER_DIR ?= $(shell xcode-select -p)
TESTING_PLUGINS ?= $(DEVELOPER_DIR)/usr/lib/swift/host/plugins/testing
TESTFLAGS ?= $(if $(wildcard $(TESTING_PLUGINS)),-Xswiftc -plugin-path -Xswiftc $(TESTING_PLUGINS))

RELEASE_BIN = $(shell $(SWIFT) build -c release --show-bin-path)/scansnap
DEBUG_BIN = $(shell $(SWIFT) build --show-bin-path)/scansnap

.PHONY: all build debug install uninstall firmware test hardware-test lint reuse check clean distclean help

##@ Build

all build: ## Release build of scansnap
	$(SWIFT) build -c release --product scansnap $(SWIFTFLAGS)
	@echo "Built $(RELEASE_BIN)"

debug: ## Debug build of scansnap
	$(SWIFT) build --product scansnap $(SWIFTFLAGS)
	@echo "Built $(DEBUG_BIN)"

##@ Use

install: build ## Install scansnap into PREFIX/bin
	$(INSTALL) -d "$(PREFIX)/bin"
	$(INSTALL) -m 755 "$(RELEASE_BIN)" "$(PREFIX)/bin/scansnap"
	@echo "Installed $(PREFIX)/bin/scansnap"

uninstall: ## Remove PREFIX/bin/scansnap; keep the configuration and firmware
	rm -f "$(PREFIX)/bin/scansnap"

firmware: ## Copy FIRMWARE (1300_0C26.nal) into CONFIG_DIR/firmware after checking its md5
	@[ -n "$(FIRMWARE)" ] || { echo "set FIRMWARE to the path of 1300_0C26.nal (in local.mk or on the command line)" >&2; exit 1; }
	@sum=$$($(MD5) "$(FIRMWARE)") || exit 1; \
	if [ "$$sum" != "$(FIRMWARE_MD5)" ]; then echo "$(FIRMWARE): md5 $$sum, expected $(FIRMWARE_MD5)" >&2; exit 1; fi
	$(INSTALL) -d "$(CONFIG_DIR)/firmware"
	$(INSTALL) -m 644 "$(FIRMWARE)" "$(CONFIG_DIR)/firmware/1300_0C26.nal"

##@ Test

test: ## Unit tests (no scanner needed)
	SCANSNAP_FIXTURES="$(FIXTURES)" $(SWIFT) test $(TESTFLAGS) $(SWIFTFLAGS)

hardware-test: ## Tests that drive the scanner; needs it connected, the chute open, and you at it
	SCANSNAP_HARDWARE=1 SCANSNAP_FIXTURES="$(FIXTURES)" $(SWIFT) test -c release $(TESTFLAGS) $(SWIFTFLAGS) --no-parallel --filter Hardware

##@ Check

lint: ## Build from scratch and fail on any compiler warning in Sources/ or Tests/
	@$(SWIFT) package clean
	@out=$$($(SWIFT) build --build-tests $(TESTFLAGS) $(SWIFTFLAGS) 2>&1); status=$$?; \
	warnings=$$(grep -E "^$(CURDIR)/(Sources|Tests)/.*: warning:" <<<"$$out" | sort -u); \
	if [ $$status -ne 0 ]; then echo "$$out" >&2; exit $$status; fi; \
	if [ -n "$$warnings" ]; then echo "$$warnings" >&2; exit 1; fi; \
	echo "No warnings"

reuse: ## Check copyright and license information against the REUSE specification
	$(REUSE) lint

check: lint reuse test ## lint and reuse, then test

##@ Project

clean: ## Remove build products; keep fetched dependencies
	$(SWIFT) package clean

distclean: ## Remove .build/ entirely
	rm -rf .build

help: ## The grouped listing of targets
	@awk 'BEGIN { FS = ":.*## " } \
		/^##@/ { printf "\n%s\n", substr($$0, 5) } \
		/^[a-zA-Z0-9_-]+( [a-zA-Z0-9_-]+)*:.*## / { printf "  %-16s %s\n", $$1, $$2 }' $(firstword $(MAKEFILE_LIST))
