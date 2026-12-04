# scansnap

A command-line replacement for ScanSnap Manager, for one scanner: the Fujitsu ScanSnap S1300 (USB `04c5:11ed`) on an Apple silicon Mac. It talks to the scanner directly over USB, cleans up the pages (crop, deskew, white paper, black-and-white where that suffices), adds a text layer with Apple's on-device OCR, and proposes a file name from the content with the on-device language model. Nothing leaves the machine, and it runs no external programs.

**Status:** under construction. Profiles, settings, and `--show-config` work. Scanning sessions work (button, Enter, Ctrl+C, the chute, `--once`, `--reprocess`), and pages are saved as PDF, JPEG, TIFF, or PNG, named from the fallback template. Pages are cropped to the sheet (found by its difference from the backing, so that blue paper and dark pictures are found as well as white paper, with the two sides of a sheet sharing one outline), straightened, snapped to a standard size (fed either way round), and turned upright (a side without readable text takes the other side's turn), in the background while the scanner feeds. Every sheet keeps its own size, so a letter and a check can share one PDF. When every back in a session is blank, the backs are left out; when any back has content, every page stays, so the fronts stay on odd pages, except a blank last page (`--drop-blank` drops each blank page, `--keep-blank` none). A page is blank when it holds no marks larger than specks; on a back, marks that are the front's print showing through do not count, and a dropped page that held faint marks gets a warning. A sheet longer than any `page.snap` size of its width gets a warning, since it may be two sheets fed together. White paper is flattened to white, with the paper's grain taken to white as well, while tinted paper and pictures keep their tones (`image.background`), and the gray band the scanner leaves along the top of each front, like the light one along the bottom of each back, is evened out. Each page is stored as black and white, gray, or color as its content requires (`image.mode`), with black and white by a local adaptive threshold (`image.brightness` darkens or lightens it), then cleared of specks and of the sheet edge's shadow. In automatic mode a page stays gray when black and white would lose faint marks of its own, such as pencil notes, while a fold's crease, and marks that the other side shows too, do not count. Gray and color pages take `image.gamma` and, with `image.text_contrast`, darker strokes; `image.bleed_through` paints over print showing through thin paper from the other side, and their JPEG quality is on the standard scale (`output.pdf.quality`). Streaks from dust on the glass are repaired (`image.streaks`), and specks of dust on photo prints can be painted over (`image.dust`). Pages with no sheet edge are straightened by their lines of text, the depth of gray pages can be reduced (`image.depth`), and the saved files can be opened when done (`output.open`). A sheet whose feed drifted sideways can be straightened row by row along its side edges (`page.dewarp`, off by default). Each kept page is read with Apple's Vision framework in the background, and the saved PDF gets an invisible text layer, word by word on the glyphs, so that search, selection, and copying work (`ocr.languages`, `ocr.pages`); the text can also go to a plain-text or Markdown file next to the output (`ocr.sidecar`). Formulas in printed text can be read again by the on-device language model and written as Unicode (`ocr.refine = "math"`). The file is saved first and the text added when it is ready, so a failure of the recognition only costs the text layer. The recognized text stays in the session folder. Names are proposed from the content: where the destination folder holds a series of names and little else (the same fixed text, with a date, year, quarter, month, or number that changes), new documents continue it, otherwise the folder's general form or the template applies, with the title, sender, kind, and date read by Apple's on-device language model from closed lists of what the text contains.

The [Docs](Docs) folder has the full reference: [usage](Docs/usage.md), [every setting](Docs/configuration.md), [naming](Docs/naming.md), [processing](Docs/processing.md), [troubleshooting](Docs/troubleshooting.md), and [PDFs that scansnap did not create](Docs/existing-pdfs.md).

## Build and install

You need macOS 27 and the Command Line Tools (`xcode-select --install`). Xcode is not required.

```sh
make                 # release build
make install         # installs ~/.local/bin/scansnap
make test            # unit tests, no scanner needed
```

`make help` lists every target; `make completions` writes shell completions (see [usage.md](Docs/usage.md#shell-completions)). To install elsewhere, set `PREFIX` on the command line or in `local.mk` (copy `local.mk.example`).

## Firmware

The S1300 has no firmware of its own: the computer uploads 64 KB to it every time it powers on. The file is `1300_0C26.nal`, part of the manufacturer's ScanSnap Manager software. It is the manufacturer's copyrighted work, so this repository does not carry it. The right file is 65,793 bytes long with this SHA-256:

```
d693c9150fb00442d3f33f103ffb028410cd3cc53cf3d6df0817fb9d596b17f3  1300_0C26.nal
```

Check any copy with `shasum -a 256 1300_0C26.nal` before using it. The ways to get it, shortest first:

1. If ScanSnap Manager is installed on the Mac, the file is at `/Applications/ScanSnap/Sub/SSMagAdjust.app/Contents/Resources/Firmware/1300_0C26.nal` (and a second copy in `/Applications/ScanSnap/ScanSnap Manager.app/Contents/Resources/Firmware/`). `make firmware` finds it there by itself.

2. Two independent sites serve the file directly. Neither is affiliated with the manufacturer or with this project; both served a byte-identical copy when checked on 2026-12-03, but check the checksum yourself:

   - The [scansnap-firmware](https://github.com/stevleibelt/scansnap-firmware) repository, which collects the firmware files of the ScanSnap models:

     ```sh
     curl -LO https://raw.githubusercontent.com/stevleibelt/scansnap-firmware/master/1300_0C26.nal
     shasum -a 256 1300_0C26.nal
     ```

   - An [article on using the S1300 under Linux](https://www.josharcher.uk/code/install-scansnap-s1300-drivers-linux/), which links the file:

     ```sh
     curl -LO https://www.josharcher.uk/static/files/2016/10/1300_0C26.nal
     shasum -a 256 1300_0C26.nal
     ```

3. The manufacturer no longer offers ScanSnap Manager for download, but the Internet Archive keeps the last Mac version, ScanSnap Manager V7.2L70 ([MacManagerV72L70WW.dmg](https://web.archive.org/web/20240822211750/https://origin.pfultd.com/downloads/IMAGE/driver/ss/inst/ix1500/m-software/MacManagerV72L70WW.dmg), 1,299,359,967 bytes, SHA-256 `e7b42b7708139baee513c52929c8a1c6a93f5061c97da2fcbbcc763b623e3491`, identical to the original). The firmware can be taken out of it without installing anything; this needs about 1.3 GB of temporary space and takes seconds:

   ```sh
   mkdir mnt work
   hdiutil attach -nobrowse -readonly -mountpoint mnt MacManagerV72L70WW.dmg
   cd work
   xar -xf "../mnt/ScanSnap Manager.pkg" ScansnapManager.pkg/Payload
   tar -xf ScansnapManager.pkg/Payload --strip-components 6 "./ScanSnap/ScanSnap Manager.app/Contents/Resources/Firmware/1300_0C26.nal"
   cd .. && hdiutil detach mnt
   shasum -a 256 work/1300_0C26.nal
   ```

   (The `xar` of macOS cannot write to a pipe, hence the two extraction steps.)

4. The Windows version of ScanSnap Manager contains the same file; the [SANE documentation for the epjitsu backend](http://www.sane-project.org/man/sane-epjitsu.5.html) describes that route.

Then put the file at

```
~/.config/scansnap/firmware/1300_0C26.nal
```

or run `make firmware`, which finds the file there or in an installed ScanSnap Manager (or takes `FIRMWARE=/path/to/1300_0C26.nal`), checks its SHA-256, and puts a copy into the source tree. Builds made after that carry the firmware inside the binary, so the installed tool needs no separate file. The manufacturer's license does not allow passing the firmware on, so never publish or share such a binary; `make no-firmware` removes the copy again. At runtime the tool refuses any firmware whose md5 is not `0132e3264bab0d64eb81b39b564fde6e` (the same file).

## A first scan

Quit ScanSnap Manager if it is running, because it holds the scanner exclusively. Then:

```sh
scansnap
```

Open the paper chute (it is the scanner's power switch). The Scan button light stops flashing and stays on once the tool has connected. Load paper face down, top edge first, and press Scan. Load more and press Scan again to add pages. Press Enter to save under the proposed name, or type a name first. Ctrl+C during a feed stops it once the sheet being read is out; Ctrl+C while waiting cancels without saving, and the raw pages stay in `~/Library/Caches/scansnap/sessions/` for `scansnap --reprocess`.

Status goes to stderr and the saved file's path to stdout, so `open "$(scansnap)"` works. Every file records the session it came from, so `scansnap --reprocess FILE --keep-blank` rebuilds it from the raw pages with other settings and saves the result next to it, as long as the session folder is still there (`output.keep_raw`). For scripts, `scansnap --once` scans whatever is in the chute without waiting for the button.

## Profiles

A profile is a TOML file. Without `--profile`, the tool reads `~/.config/scansnap/default.toml`; `--profile photos` reads `~/.config/scansnap/profiles/photos.toml`. Profiles don't inherit from each other: each one starts from the built-in defaults, and only the command line overrides it. An unknown key or a bad value is an error, never a silent default. Ready-made profiles for common jobs (photo prints, receipts, cards, originals to archive, and more) are in [Docs/examples/profiles](Docs/examples/profiles), described in [the configuration reference](Docs/configuration.md#example-profiles).

```toml
description = "Letters and bills: searchable PDF, named from content"

[scan]
resolution = 300

[output]
directory = "~/Pictures/ScanSnap"

[name]
template = "{date}_{title}"
```

`scansnap --show-config` is the complete reference: it prints every key with its value, where the value came from, and the values it allows, as a TOML file you can save and edit as a profile. `scansnap --list-profiles` lists the profiles, and `scansnap --list-sizes` the size names, including those you define in `~/.config/scansnap/sizes.toml` ([details](Docs/configuration.md#size-names-of-your-own)). Any key can be set for one run with `-s SECTION.KEY=VALUE`, and the common ones have their own options (`--mono`, `-r 600`, `--simplex`, ...; see `scansnap --help`).

## Geometry calibration

A sheet-fed scanner moves the paper past its sensor in a direction that is not quite perpendicular to it, so the scan is slightly sheared as well as turned. The tool straightens each page by its side edges and corrects the shear with two constants for the scanner unit, one per sensor head. They differ between units, so they are not built in (the default is no correction). Put them in `~/.config/scansnap/calibration/geometry.toml`:

```toml
note = "measured on 2026-12-03 from text against side edges, 25 pages"
shear_front_deg = 0.10   # text angle minus side-edge angle, front head
shear_back_deg = -0.07   # the same for the back head
# feed_scale = 1.004     # scanned over true length, for sheets that don't snap to a size
# cross_scale = 0.995    # scanned over true width, if a ruler says the scan is narrow
```

For `page.dewarp`, the file can also override where the feed turns the sheet, which belongs to the mechanism, so the S1300's values are built in: `pivot_distance_mm = 9.8` (from the pivot to the back head along the feed), `head_distance_mm = 12.8` (from the back head to the front head), and `pivot_offset_mm = 11` (the pivot's column, right of the sensor's middle as the front head sees it). [Calibration/grid](Calibration/grid/README.md) describes how they were measured.

Each session folder gets a `processing.toml` with what was measured on every page (angle, feed scale, size, ink), which is where such values come from.

## Acknowledgments

Everything this tool knows about the scanner's USB protocol (the commands, the scan windows, the raw line layout, and how calibration works) comes from the epjitsu backend of [SANE](http://www.sane-project.org/), by m. allan noah and contributors. [holgerkrupp/Scan](https://github.com/holgerkrupp/Scan), a Swift app for ScanSnap scanners, was a reference for driving this scanner family from Swift and IOUSBHost.

## License

MIT, see [LICENSE](LICENSE). The repository follows the [REUSE](https://reuse.software) specification, so every file states its copyright and license, either in a header or in [REUSE.toml](REUSE.toml).
