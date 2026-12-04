# ScanSnap-S1300

A Swift command-line tool, `scansnap`, that drives the Fujitsu ScanSnap S1300 over USB and processes the pages on the Mac. The user documentation is in `Docs/`; read `Docs/processing.md` before changing the imaging code.

## Build and test

- `make` builds the release binary; `make install` puts it in `~/.local/bin`.
- `make check` runs `lint` (a clean build that fails on any compiler warning in `Sources/` or `Tests/`), `reuse` (the REUSE license check), and `make test`. It must pass, judged by its exit status, before a commit goes on `master`.
- Run single tests through the Makefile, `make test SWIFTFLAGS="--filter Dewarp"` (not `TESTFLAGS`, which holds the plugin path), or with `swift test -c release --manifest-cache none -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing --filter Dewarp`. Without the plugin path, Swift Testing is not found under the Command Line Tools.
- GitHub CI (`.github/workflows/ci.yml`) runs `make lint`, the REUSE check, a syntax check of the Python scripts, and `make test` without any gated test, on the `xcode-27` image with Xcode 27.2. It does not replace `make check` before a commit.
- Gated tests run only when their variable is set to a non-empty value:
  - `SCANSNAP_FIXTURES`: a folder of kept session folders (set `FIXTURES` in `local.mk`). The tests on recorded scans print numbers only, never page content.
  - `SCANSNAP_MATH_MODEL=1`: accuracy of `ocr.refine = "math"` against the on-device language model (minutes).
  - `SCANSNAP_RESOLUTIONS=1`: the recorded scans resampled to each resolution (needs `SCANSNAP_FIXTURES`).
  - `SCANSNAP_LONG=1`: long synthetic sessions (`SCANSNAP_LONG_DIR` keeps them).
  - `SCANSNAP_FIRMWARE`: the firmware file for the checks on the real file; it defaults to the installed copy.
- `SCANSNAP_SKIP_VISION=1` does the opposite: it skips the tests of Vision text recognition, which fails on GitHub's macOS runners. Only the CI workflow sets it.

## Rules

- No private data in any file of the repository or in a commit message: no scanned documents or text read from them, no names, addresses, or amounts from them, no paths of personal folders, and nothing from a user's `names.toml`. Tests use synthetic data. Recorded scans are read only through `SCANSNAP_FIXTURES`, and only numbers are reported from them. `local/`, `local.mk`, and `CLAUDE.local.md` are ignored by git and hold local material.
- Everything is MIT, with a REUSE header or an entry in `REUSE.toml`. Test fixtures, the printed charts in `Calibration/charts/`, and the grid's PDF and analysis are "MIT OR CC-BY-4.0". No file whose license is unknown, and no code ported from GPL sources such as SANE: protocol facts may be used, code may not be copied.
- The firmware (`1300_0C26.nal`) is the manufacturer's: never in git, never in a published binary (`make firmware` embeds it, for local builds only). The print lab's ICC profiles in `Calibration/profiles/` stay out of git too.
- At runtime, only Apple's on-device frameworks (IOUSBHost, Vision, Core Graphics, ImageIO, NaturalLanguage, and the Foundation Models `SystemLanguageModel`) and the two Swift packages already in use (ArgumentParser, TOMLDecoder). No network access and no external programs; `output.open` hands files to the system with `NSWorkspace`.
- The scanner is used, and paper fed, only with the user present. Tests never touch the scanner, never read `~/.config/scansnap`, and never write to `~/Library/Caches/scansnap`; kept sessions there may be read, and are reprocessed only as copies.
- Driver: one owner of the device; set configuration 1 only when none is set; never clear a halt or reset the device as routine; never abandon a command between its write and its read; read each reply as one transfer and check its length.
- Tests that call Vision or the language model run one suite at a time, on an otherwise quiet machine: under load they time out.
- Formats stay compatible: old session folders reprocess, and old profiles, `names.toml`, and `sizes.toml` keep working. A renamed key gets an error that names the new key.
- History is linear: rebase, then fast-forward `master`. Never amend a commit that is on `master`.
