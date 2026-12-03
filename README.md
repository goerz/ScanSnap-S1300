# scansnap

A command-line replacement for ScanSnap Manager, for one scanner: the Fujitsu ScanSnap S1300 (USB `04c5:11ed`) on an Apple silicon Mac. It talks to the scanner directly over USB, cleans up the pages (crop, deskew, white paper, black-and-white where that suffices), adds a text layer with Apple's on-device OCR, and proposes a file name from the content with the on-device language model. Nothing leaves the machine, and it runs no external programs.

**Status:** under construction. Profiles, settings, and `--show-config` work. Scanning sessions work (button, Enter, Ctrl+C, the chute, `--once`, `--reprocess`), and pages are saved as PDF, JPEG, TIFF, or PNG, named from the fallback template. Pages are saved as the scanner read them: cropping, deskewing, tone processing, OCR, and names from the content do not exist yet.

## Build and install

You need macOS 27 and the Command Line Tools (`xcode-select --install`). Xcode is not required.

```sh
make                 # release build
make install         # installs ~/.local/bin/scansnap
make test            # unit tests, no scanner needed
```

`make help` lists every target. To install elsewhere, set `PREFIX` on the command line or in `local.mk` (copy `local.mk.example`).

## Firmware

The S1300 has no firmware of its own: the computer uploads 64 KB to it every time it powers on. The file is `1300_0C26.nal` from ScanSnap Manager, and it is not part of this repository. Put it at

```
~/.config/scansnap/firmware/1300_0C26.nal
```

or run `make firmware`, which finds the file there or in an installed ScanSnap Manager (or takes `FIRMWARE=/path/to/1300_0C26.nal`), checks it, and puts a copy into the source tree. Builds made after that carry the firmware inside the binary, so the installed tool needs no separate file. PFU's license does not allow passing the firmware on, so never publish or share such a binary; `make no-firmware` removes the copy again. The tool refuses any firmware whose md5 is not `0132e3264bab0d64eb81b39b564fde6e`.

## A first scan

Quit ScanSnap Manager if it is running, because it holds the scanner exclusively. Then:

```sh
scansnap
```

Open the paper chute (it is the scanner's power switch). The Scan button light stops flashing and stays on once the tool has connected. Load paper face down, top edge first, and press Scan. Load more and press Scan again to add pages. Press Enter to save under the proposed name, or type a name first. Ctrl+C during a feed stops it once the sheet being read is out; Ctrl+C while waiting cancels without saving, and the raw pages stay in `~/Library/Caches/scansnap/sessions/` for `scansnap --reprocess`.

Status goes to stderr and the saved file's path to stdout, so `open "$(scansnap)"` works. For scripts, `scansnap --once` scans whatever is in the chute without waiting for the button.

## Profiles

A profile is a TOML file. Without `--profile`, the tool reads `~/.config/scansnap/default.toml`; `--profile photos` reads `~/.config/scansnap/profiles/photos.toml`. Profiles don't inherit from each other: each one starts from the built-in defaults, and only the command line overrides it. An unknown key or a bad value is an error, never a silent default.

```toml
description = "Letters and bills: searchable PDF, named from content"

[scan]
resolution = 300

[output]
directory = "~/Pictures/ScanSnap"

[name]
template = "{date}_{title}"
```

`scansnap --show-config` is the complete reference: it prints every key with its value, where the value came from, and the values it allows, as a TOML file you can save and edit as a profile. `scansnap --list-profiles` lists the profiles. Any key can be set for one run with `-s SECTION.KEY=VALUE`, and the common ones have their own options (`--mono`, `-r 600`, `--simplex`, ...; see `scansnap --help`).

## Acknowledgments

Everything this tool knows about the scanner's USB protocol (the commands, the scan windows, the raw line layout, and how calibration works) comes from the epjitsu backend of [SANE](http://www.sane-project.org/), by m. allan noah and contributors. [holgerkrupp/Scan](https://github.com/holgerkrupp/Scan), a Swift app for ScanSnap scanners, was a reference for driving this scanner family from Swift and IOUSBHost.

## License

MIT, see [LICENSE](LICENSE). The repository follows the [REUSE](https://reuse.software) specification, so every file states its copyright and license, either in a header or in [REUSE.toml](REUSE.toml).
