# Configuration reference

Every setting of `scansnap` is a key in a profile: a TOML file with sections such as `[scan]` and `[output]`. This page explains each key: what it does to the pages and files you get, when you would change it, and which keys work together. `scansnap --show-config` prints the same keys with their current values, where each value came from, and the values it allows.

## Where settings come from

The configuration lives in `~/.config/scansnap/`:

```
~/.config/scansnap/
├── default.toml            the profile used without --profile
├── sizes.toml              size names of your own (see "Size names of your own")
├── profiles/
│   ├── photos.toml         used with --profile photos
│   └── receipts.toml
├── calibration/
│   └── geometry.toml       measured corrections of this scanner (see the README)
└── firmware/
    └── 1300_0C26.nal       the scanner's firmware (see the README)
```

None of these files has to exist: without them, every key has its built-in default.

A run uses one profile. Without `--profile` it is `default.toml`; `--profile photos` reads `profiles/photos.toml`, and `--profile path/to/file.toml` reads that file. When `--profile` is given more than once, the last one counts. Profiles do not inherit from each other or from `default.toml`: a profile states only what differs from the built-in defaults.

The value of a key is decided in this order, each step overriding the one before:

1. The built-in default.
2. The profile.
3. The command line, in the order typed: `--raw`, each `--set SECTION.KEY=VALUE`, and the other options (`--mono`, `-r 600`, `--directory`, ...) each override what comes before them. `--raw --drop-blank` drops blank pages, `--drop-blank --raw` keeps them. When an option other than `--set` is given more than once, its last place counts. The format that the extension of `OUTPUT` implies comes before all options, so `-f` or `--set output.format=...` overrides it.

An unknown key, a key in the wrong section, or a value that is not allowed is an error that names the file or option and the key, and nothing is scanned. Values are never replaced silently by a default.

`--set` takes the value as TOML, so strings need quotes inside the shell's quotes: `--set 'output.directory="~/Documents/Inbox"'`, `--set image.gamma=1.2`, `--set 'page.snap=["letter", "a4"]'`.

To start a profile, save the output of `--show-config` and delete what you do not change:

```sh
scansnap --show-config > ~/.config/scansnap/profiles/letters.toml
```

### Example profiles

The folder [examples/profiles](examples/profiles/) holds profiles for common jobs. Each states only what differs from the built-in defaults, with comments on its choices.

| Profile | For | Keys that matter |
| --- | --- | --- |
| [`photos`](examples/profiles/photos.toml) | Photo prints: fronts only, 600 dpi color, one JPEG per print, common print sizes exact, dust specks painted over, named by scan date and time | `scan.sides`, `scan.resolution`, `page.snap`, `page.rotate`, `image.dust`, `output.format`, `name.extract`, `name.fallback` |
| [`letter`](examples/profiles/letter.toml) | Every page US Letter: a check, a receipt, or a small note in the stack is centered on a white letter page | `page.size` |
| [`a4`](examples/profiles/a4.toml) | Every page A4, with smaller sheets centered as in `letter`, and the text read as German first, then English | `page.size`, `ocr.languages` |
| [`bw`](examples/profiles/bw.toml) | Black-and-white text at 300 dpi: the smallest sharp files, about 50 to 100 kB a page | `image.mode` |
| [`email`](examples/profiles/email.toml) | Small files to send: text pages sharp in black and white at 300 dpi, color and gray pages stored at 150 dpi, gray in four shades, strong compression, still searchable | `image.depth`, `output.color_resolution`, `output.pdf.quality` |
| [`archive`](examples/profiles/archive.toml) | Originals to keep as they are (certificates, contracts, deeds): 600 dpi color, with the paper's tone, blank sides, and edges kept | `scan.resolution`, `page.blank`, `image.mode`, `image.background`, `image.edge_fill`, `output.pdf.quality` |
| [`receipts`](examples/profiles/receipts.toml) | Receipts and slips: fronts only, each at its own size and length, faint thermal print darkened, named by date and shop | `scan.sides`, `page.snap`, `image.mode`, `image.text_contrast`, `name.template` |
| [`cards`](examples/profiles/cards.toml) | Recipe, index, business, and ID cards: both sides at 600 dpi in color, with the card's own tone, standard card sizes exact | `scan.resolution`, `scan.multifeed`, `page.snap`, `image.background`, `image.text_contrast` |
| [`paper`](examples/profiles/paper.toml) | Scientific papers and lecture notes: formulas made searchable as Unicode (minutes for a page of formulas), and the text as Markdown next to the PDF | `ocr.refine`, `ocr.sidecar` |

To use an example, copy it into `~/.config/scansnap/profiles/` (the commands below run in the repository's root). The file name without `.toml` becomes the profile's name, which `--profile` takes and `scansnap --list-profiles` shows next to the profile's description:

```sh
mkdir -p ~/.config/scansnap/profiles
cp Docs/examples/profiles/receipts.toml ~/.config/scansnap/profiles/
scansnap --profile receipts
```

Rename the copy to give the profile another name, and edit it to suit, for instance to add an `output.directory`. To try an example without copying it, give its path instead of a name: `scansnap --profile Docs/examples/profiles/receipts.toml`. A value of `--profile` that contains a `/` or ends in `.toml` is read as a file, relative to the current directory. With `--show-config`, the same option prints every setting the example leads to without scanning.

### Kinds of values

Lengths are strings with a unit: `"10mm"`, `"1.5cm"`, `"0.25in"`, `"12pt"`. Zero needs none: `"0"`.

Paper sizes are names or custom sizes. The built-in names are those of ScanSnap Manager, `letter` (8.5 × 11 in), `legal` (8.5 × 14 in), `a4` (210 × 297 mm), `a5` (148 × 210 mm), `a6` (105 × 148 mm), `b5` (182 × 257 mm, JIS), `b6` (128 × 182 mm, JIS), `postcard` (100 × 148 mm), and `business-card` (55 × 90 mm), and in addition `half-letter` (5.5 × 8.5 in), the index cards `index-3x5`, `index-4x6`, and `index-5x8` (3 × 5, 4 × 6, and 5 × 8 in), and `credit-card` (53.98 × 85.6 mm, the ID-1 size of ISO/IEC 7810). Each is upright, its width the shorter side. A custom size is `"WIDTH x HEIGHT"` with units, such as `"100mm x 148mm"` or `"6in x 2.75in"`. A size must fit the scanner: at most 8.5 in (216 mm) wide. More names can be defined in `sizes.toml`.

### Size names of your own

The optional file `~/.config/scansnap/sizes.toml` gives names to sizes you scan often, one line per size:

```toml
check = "6in x 2.75in"
photo-5x7 = "5in x 7in"
```

A name is made of lowercase letters, digits, and hyphens, and begins with a letter; `auto` cannot be a name. The value is a custom size that fits the scanner as written, not another name. A name from the file works wherever a built-in name does: in `page.size` and `page.snap` of every profile, and with `--paper` and `--set`. A name that is also built in replaces the built-in size. A profile that uses a name from the file works only where the file has that name, so a profile meant for others should use built-in names or custom sizes.

The file is read at every start. A wrong line stops the run with an error that names the file, the name, and the reason, as a wrong `names.toml` does, and a size name that is not known lists the built-in names and those of the file.

`scansnap --list-sizes` lists every name with its size in inches and millimeters and where it comes from: built in, `sizes.toml`, or `sizes.toml` in place of a built-in size. `--show-config` lists the names among the values `page.size` and `page.snap` allow, and ends with the number of sizes in the file. The example [examples/sizes.toml](examples/sizes.toml) defines 16 common sizes (checks, cards, photo prints, paper, and envelopes) to copy from.

### Keys that are not built yet

No key describes a feature that is planned but not built at present. Such a key accepts only its default, so a profile can state it, but any other value is refused with "not implemented yet", and `--show-config` marks it.

## Top level

### `description`

Default: `""`. A string.

A line about the profile, shown by `scansnap --list-profiles` next to its name. It does not affect scanning.

```toml
description = "Letters and bills: searchable PDF, named from the content"
```

## `[scan]`: what the scanner does

### `scan.sides`

Default: `"duplex"`. One of `"duplex"`, `"front"`, `"back"`.

Which sides of each sheet are read. The S1300 reads both sides in one pass, so duplex costs no time. With `"duplex"`, blank backs are usually left out afterwards (see `page.blank`), so single-sided letters come out right without changing this key. Use `"front"` for a stack you know is single-sided and want saved without the blank-page decision, and `"back"` for the rare stack loaded face up. The options `--duplex` and `--simplex` set this key.

```toml
sides = "front"
```

### `scan.resolution`

Default: `300`. One of `150`, `200`, `300`, `600`.

Dots per inch. These are the scanner's four modes. 300 suits text, the text layer, and black-and-white storage; 600 is for photographs and small print, and takes four times the space and about twice the time per sheet. 150 is enough for a record of a receipt. 200 is read as 225 × 200 dpi by the scanner and resampled. The option `-r` sets this key.

```toml
resolution = 600
```

### `scan.duplex_order`

Default: `"normal"`. One of `"normal"`, `"swapped"`.

Which face of a sheet comes first in the document. `"normal"` gives reading order for a stack loaded the way the scanner's manual says: face down, top edge first. Use `"swapped"` if you habitually load the stack the other way up; the pages then still come out in reading order.

```toml
duplex_order = "swapped"
```

### `scan.multifeed`

Default: `"length"`. One of `"off"`, `"length"`.

Warns when two sheets may have gone through together. The scanner has no sensor for this, so the length of the sheet is the evidence: a sheet whose width matches one of the `page.snap` sizes but whose length is beyond every snap size of that width (two overlapping letters, say) gets a warning. Sheets of other widths, such as checks and receipts, are never flagged, so batches of mixed sizes work. The pages are kept either way; the warning tells you to look. `"off"` turns the check off.

```toml
multifeed = "off"
```

### `scan.multifeed_tolerance`

Default: `"10mm"`. A length.

How much longer than the longest snap size of its width a sheet may be before `scan.multifeed` warns. Raise it if long sheets of a standard width (a letter with a stub, say) cause warnings.

```toml
multifeed_tolerance = "20mm"
```

### `scan.finish_on_close`

Default: `true`. `true` or `false`.

With `true`, closing the paper chute (the scanner's power switch) finishes the session as Enter would. With `false`, closing the chute pauses: the tool waits for it to open again, loads the firmware anew, and the session goes on. Use `false` when you close the chute between batches out of habit.

```toml
finish_on_close = false
```

## `[page]`: the page's outline, orientation, and blank pages

### `page.size`

Default: `"auto"`. `"auto"`, a size name (built in or from `sizes.toml`), or a custom size.

With `"auto"`, each sheet is found against the scanner's gray backing and cropped to its own outline, so a letter and a check can share one document, each at its size. Tinted and dark paper are found as well as white, and nothing of the sheet is cut away, including print at its very edge. A fixed size gives every page exactly that size: the sheet is found, straightened, cropped, turned upright, and cleaned as with `"auto"`, and only then placed in the middle of a white page of the fixed size, or cut to it around its middle where it is larger. Both sides of a sheet are placed alike. The size is upright as named (letter is 8.5 × 11 in) wherever the page fits that way, so a check or a receipt comes out upright in the middle of an upright letter page; it is turned only for a page that fits turned and not as written, such as a letter sheet lying sideways. A page within `page.snap_tolerance` of the size is that size. The padding is white in every mode. Use a fixed size when every page must come out the same, such as a document of letter pages from a stack of letters, checks, and receipts. The option `--paper` sets this key.

```toml
size = "a4"
```

### `page.snap`

Default: `["letter", "legal", "a4", "a5"]`. A list of size names (built in or from `sizes.toml`) or custom sizes.

With `page.size = "auto"`, a sheet found within `page.snap_tolerance` of one of these sizes comes out at exactly that size, in whichever orientation it was fed. The page is rescaled along the feed direction rather than cropped, because the small excess length is the feed's own error. Both sides of a sheet get the same size. Add the sizes you scan often, such as `"6in x 2.75in"` for US personal checks; an empty list keeps every sheet at its measured size. The widths in this list also decide which sheets `scan.multifeed` checks.

```toml
snap = ["letter", "legal", "6in x 2.75in"]
```

### `page.snap_tolerance`

Default: `"4mm"`. A length.

How far a measured sheet may be from a `page.snap` size, in width and in length, and still snap to it. Raise it if letters come out a few millimeters off size; lower it if odd sizes are snapped wrongly.

```toml
snap_tolerance = "6mm"
```

### `page.crop`

Default: `true`. `true` or `false`.

With `false`, the page is not cropped: the full scan width, gray backing included, is kept. Useful mainly to look at what the scanner delivered.

```toml
crop = false
```

### `page.deskew`

Default: `"auto"`. One of `"off"`, `"edges"`, `"text"`, `"auto"`.

Straightens a page that went in at a slant. `"edges"` measures the angle from the sheet's side edges (or its top and bottom edges when no side shows). `"text"` measures it from the lines of text, and uses the edges where the page has no clear lines of text or no ink at all (a blank back). `"auto"` uses the edges, and the lines of text where the sheet shows no edge at all (a sheet wider than the scan, or one whose edges vanish against the backing). `"off"` keeps the slant. The edges are the better measure of how the sheet went in, since print can sit slightly askew on its paper; `"text"` is for documents where the print matters more than the paper, such as a copy made at a slant.

```toml
deskew = "edges"
```

### `page.dewarp`

Default: `false`. `true` or `false`.

Straightens a page whose sheet moved sideways and turned as it went through the scanner. A sheet-fed scan is distorted along the feed only: each scan line is a straight line across the sheet, but where the sheet was, and at what angle, changes from line to line. The sheet turns about a pivot upstream of the sensors, so its sideways path, which a side edge shows, also gives its angle at every row. With `true`, the side edges are traced from corner to corner and smoothed, each row of the scan is shifted back by the sheet's sideways path, and its content is turned back by the angle that path gives. This is part of the one resampling that also deskews and crops the page, so the image is not interpolated twice, and the page keeps its size. The deskew then takes its angle from the same edges.

One side edge is enough when it is traced well over at least 80 percent of the sheet's length, which matters for a sheet fed crooked enough that its other edge leaves the scan. An edge traced over less, or whose points scatter about a smooth curve, is set aside. Since the sheet moves as a whole, two edges that bend differently mean that one of them is damaged (torn, folded, or worn), and the one that bends more is set aside too. With both edges set aside, the page is only deskewed. A sheet as wide as the scan, which shows no side edge, goes by its top and bottom edges instead: a difference between their angles is taken as a turn spread evenly along the feed. A bend or turn larger than a feed plausibly gives is not corrected either. With `-v`, each page says what the dewarp found and did, and which edge it set aside and why.

On a sheet fed straight, the side edges of this scanner's scans bend by at most about 0.2 mm (2.5 pixels at 300 dpi), so the gain is small. On a millimeter grid fed crooked on purpose (the sheet turned by 1° during the feed and back), the dewarp brought the grid's lines from 3 to 4.5 pixels off straight to 0.5 to 0.8 pixels, at 300 dpi. It costs about 20 milliseconds per page. Where the feed turns the sheet is built in for the S1300 and can be overridden in the geometry calibration (see the README).

```toml
dewarp = true
```

### `page.rotate`

Default: `"auto"`. One of `"auto"`, `0`, `90`, `180`, `270`.

Turns the page upright. `"auto"` reads the orientation from the text, so a sheet fed upside down or sideways comes out right; it needs `ocr.enabled`. A side without readable text, such as a blank back or a photograph, takes the turn of the sheet's other side, so that both share their top edge. A sheet without text on either side stays as scanned. A number turns every page by that many degrees clockwise. The option `--rotate` sets this key.

```toml
rotate = 0
```

### `page.rotate_back`

Default: the value of `page.rotate`. The same values as `page.rotate`.

The rotation of the backs, where it differs from the fronts. Set it to `180` for originals bound on the short edge (flip-chart style), whose backs are upside down relative to their fronts.

```toml
rotate = 0
rotate_back = 180
```

### `page.blank`

Default: `"auto"`. One of `"auto"`, `"keep"`, `"drop"`.

Which blank pages are left out. `"auto"` decides for the whole document when it is saved: if the back of every sheet is blank, the document is single-sided and the backs are dropped. If any back has content, the document is double-sided and every page stays, including the blank backs of single-sided sheets, so that the fronts stay on odd pages; only a blank last page is dropped. The outcome is reported, for example `single-sided: dropped 5 blank backs`. `"drop"` removes every blank page on its own; `"keep"` removes nothing. With `scan.sides = "front"` or `"back"` there is nothing to decide, and `"auto"` works like `"keep"`. A dropped page that held faint marks, such as pencil, is named in a warning. The options `--auto-blank`, `--keep-blank`, and `--drop-blank` set this key, and `--reprocess` with one of them changes the decision afterwards.

```toml
blank = "drop"
```

### `page.blank_threshold`

Default: `0.0001`. A number from 0 to 1.

The share of a page's area that must be ink for the page to count as not blank. The default is about four printed characters on a letter page. Ink means marks of a dozen pixels or more, clearly darker than the paper, inside a margin of 0.3 in, after print showing through from the other side is left out. Raise it if pages with only a stamp or a page number should count as blank.

```toml
blank_threshold = 0.0005
```

## `[image]`: tones and pixels

### `image.mode`

Default: `"auto"`. One of `"auto"`, `"color"`, `"gray"`, `"mono"`.

How each page is stored. `"auto"` decides per page: color when the page has colored content away from its edges, gray when it has shades between ink and paper (photographs, shaded boxes, pencil), black and white (`mono`) otherwise. One PDF can mix all three. Black and white is the smallest by far, about 50 KB per letter page against several hundred for gray. A fixed mode applies to every page. The options `--color`, `--gray`, `--mono`, and `--auto-color` set this key.

```toml
mode = "gray"
```

### `image.depth`

Default: `8`. One of `8`, `4`, `2`.

The bits per pixel of gray pages: 4 bits give 16 shades of gray, 2 bits give 4. Fewer shades make smaller files for pages that need some gray but no smooth tones, such as forms with shaded boxes or pencil notes. In a PDF, such pages are stored with 4 or 2 bits per pixel and compressed with Flate, since JPEG has no form with fewer than 8 bits, so `output.pdf.color_compression` and `output.pdf.quality` do not apply to them. PNG and TIFF files keep the 16 or 4 shades in 8-bit samples (macOS's image writer stores gray with 8 bits), and JPEG files get the shades with JPEG's usual artifacts. Color pages always have 8 bits per channel, and black-and-white pages 1 bit.

`2` is the setting that shrinks files: on a six-page gray letter, 8 bits as JPEG came to 4.5 MB, 4 bits to 3.7 MB, and 2 bits to 1.0 MB. Four bits save little, because the paper's grain still varies in all 16 shades and Flate compresses it poorly.

```toml
depth = 2
```

### `image.background`

Default: `"auto"`. One of `"auto"`, `"white"`, `"keep"`.

Whether the paper is flattened to pure white. `"auto"` decides per page: neutral paper (white or grayish) becomes white, with its grain and most show-through, while tinted paper and pages without a plain paper background, such as a check with a pattern or a photograph, keep their tones. `"white"` flattens every page, `"keep"` none. Black-and-white pages are always flattened first.

```toml
background = "keep"
```

### `image.binarize`

Default: `"adaptive"`. One of `"adaptive"`, `"fixed"`.

How a black-and-white page decides what is black. `"adaptive"` compares each pixel with its surroundings, which keeps faint print and copes with uneven paper. `"fixed"` compares with one threshold, `image.threshold`, over the whole page; it can suit very clean printed pages.

```toml
binarize = "fixed"
```

### `image.threshold`

Default: `165`. An integer from 0 to 255.

The threshold for `image.binarize = "fixed"`, on the flattened page: pixels darker than this are black. Higher values make more of the page black. It has no effect with `"adaptive"`.

```toml
threshold = 150
```

### `image.brightness`

Default: `0`. An integer from -5 to 5.

Makes black and white darker (positive) or lighter (negative), as the slider in ScanSnap Manager does. Use a positive value when thin or faint print breaks up, a negative one when gray backgrounds turn into speckles.

```toml
brightness = 2
```

### `image.text_contrast`

Default: `false`. `true` or `false`.

Makes text and lines on gray and color pages darker, as ScanSnap Manager's "Increase text contrast" does. Strokes standing on paper (text, handwriting, rules) are darkened relative to the paper around them: a mid-gray stroke at half the paper's brightness comes out at a quarter. The paper itself stays as it is, and so do photographs, shaded boxes, and tinted areas larger than about 2.5 mm, including text printed on them. Use it for faint print, pencil, and handwriting that should stay in gray or color. Black-and-white pages are not affected; for them, `image.brightness` does the same job. It applies before `image.gamma`.

```toml
text_contrast = true
```

### `image.bleed_through`

Default: `false`. `true` or `false`.

Removes print that shows through thin paper from the other side of the sheet. The other side's image is mirrored onto this one, and a faint mark here counts as show-through when most of it lies on the other side's print, it is at most 0.6 as dark as that print, and it stands on plain paper; such marks are painted over with the paper. Print of this side's own is darker than show-through and stays, also where it lies on top of the other side's print. Only pages that are mostly paper (80% of their area or more) are treated, so pictures and advertisements keep their pale details. It needs both sides (`scan.sides = "duplex"`). On ordinary white paper, `image.background` already removes mild show-through; this key is for thin paper and strong show-through. It changes the page before the color mode is decided, so a back with show-through comes out cleaner in black and white too.

```toml
bleed_through = true
```

### `image.despeckle`

Default: `6`. An integer from 0.

On black-and-white pages, isolated specks smaller than this many pixels at 300 dpi are removed; at other resolutions the limit covers the same area on paper (6 pixels at 300 dpi are 1.5 at 150 dpi and 24 at 600). A period in small print is about 10 pixels at 300 dpi and 2 to 3 at 150, so an unscaled limit would remove punctuation at low resolutions. Raise it for dusty or grainy originals; set `0` to keep every dot, such as for a page of fine punctuation.

```toml
despeckle = 10
```

### `image.streaks`

Default: `true`. `true` or `false`.

Repairs thin vertical streaks caused by dust on the scanner's glass or its white strip. A streak is repaired only when it shows both on the backing next to the sheet and, by the same amount, on the sheet's plain paper, so lines printed along the feed are never touched. A column that reads off by less than 30 percent is divided by its gain, which keeps print in the column; one further off is filled in from its neighbors. A column that reads 5 percent or more light gets a warning to clean the white strip, once per run for each head. Cleaning the glass and the strip is the lasting fix.

```toml
streaks = false
```

### `image.dust`

Default: `false`. `true` or `false`.

Finds specks of dust and lint on gray and color pages and paints them over from their surroundings, for photo prints. Without an infrared channel a speck cannot be told from a real detail of the same size, so only clear cases count: a dot 0.15 to 0.5 mm across, much darker or lighter than a smooth area around it (sky, skin, paper), with nothing else within 1 mm. Specks in textured areas, and anything near a letter or a line, stay. `-v` reports how many were painted over.

```toml
dust = true
```

### `image.edge_fill`

Default: `"1mm"`. A length.

Paints over the dark shadow along the sheet's edges: within this margin, whatever touches the page border and does not reach further into the page becomes paper colored. Print close to the edge stays, and so does a picture that runs off the edge. `"0"` keeps the edges as scanned.

```toml
edge_fill = "2mm"
```

### `image.gamma`

Default: `1.0`. A number from 0.1 to 10.

Gamma correction for gray and color pages: above 1 lightens the midtones, below 1 darkens them; black and white stay. It does not affect black-and-white pages.

```toml
gamma = 1.2
```

## `[ocr]`: the text layer

### `ocr.enabled`

Default: `true`. `true` or `false`.

Recognizes the text of each page with Apple's Vision framework, on the Mac. The PDF gets an invisible text layer, so you can search, select, and copy its text. Recognition also gives `page.rotate = "auto"` its orientation and the name proposal its content (`[name]`). The file is saved first and the text added when it is ready, so a failed recognition only costs the text layer. The options `--ocr` and `--no-ocr` set this key.

```toml
enabled = false
```

### `ocr.languages`

Default: `"auto"`. `"auto"` or a list of BCP 47 language tags.

The languages to recognize. `"auto"` lets Vision detect them. Naming the languages helps with short pages and mixed documents, keeps Vision from reading a logo as a character of another script, and limits the language the proposed name's title is written in to these. The option `--lang en-US,de-DE` sets this key.

```toml
languages = ["en-US", "de-DE"]
```

### `ocr.pages`

Default: `"all"`. `"all"`, `"first"`, or a page count from 1.

How many pages, from the start of the document, get recognized text. Fewer pages save time on long documents; the first page is all that the name proposal needs in most cases, though a cover sheet makes it read up to three.

```toml
pages = 2
```

### `ocr.sidecar`

Default: `"off"`. One of `"off"`, `"txt"`, `"md"`.

Also writes the recognized text to a file next to the output, with the same name and the extension `.txt` (plain text) or `.md` (Markdown paragraphs, with a comment marking where each page starts). The name's counter (`output.overwrite`) counts the sidecar too: with `doc.txt` in the folder, the document becomes `doc_002.pdf` with `doc_002.txt`. A sidecar whose name a file takes after the save is not written: the PDF still gets its text layer, and a warning names the sidecar and the command that writes it.

```toml
sidecar = "md"
```

### `ocr.refine`

Default: `"off"`. `"off"` or `"math"`.

With `"math"`, formulas in printed text are read a second time by Apple's on-device language model (the one that also proposes names; Apple Intelligence must be on) and written into the text layer as Unicode: `Ψ₀`, `ΔΦ = Φ⁽⁻⁾ − Φ⁽⁺⁾`, `ω_±(t)`, `ℏ`. Vision, which reads the text first, has no Greek and turns formulas into look-alike Latin letters (`Ω₀` as `No`) or skips them. Nothing leaves the Mac.

Only the parts of a page that look like mathematics are read: a stretch of ink in which Vision found no ordinary word, and a line of prose with a suspect token in it. Prose Vision read is never sent to the model, and in a line of prose only the formulas are taken from the model's reading. Each answer is checked against the ink before it is used, and it is used only where it adds mathematics: a phone number, an address, or a code that the model reads with the same letters and digits keeps Vision's text, and ink Vision found no text in (a logo, a bullet, a rule) gets text only if the model reads a formula there. The PDF is saved first with Vision's text layer, and the refined layer replaces it in one step at the end; Ctrl+C keeps the saved file as it is. A page of formulas takes minutes, about 2 s per formula.

Formulas become readable symbols, not structure: subscripts that are digits or signs use the Unicode characters (`Ω₀`, `R²`), others are written with `_` and `^` (`V_ring`, `Φ_(W,2)`), fractions with a slash, and bold or calligraphic letters as plain ones. About one formula in eleven still has an error, typically one character (an `l` in a subscript read as `1`, a bar invented over a letter), which cannot be told on the Mac. A symbol that Vision read as an ordinary word in an otherwise ordinary line stays as Vision read it.

The session folder keeps Vision's reading and a record of every region read (`math/`), so `--reprocess` repeats a refinement without reading the regions again, and `--reprocess` with `"off"` undoes it.

```toml
refine = "math"
```

## `[output]`: the files

### `output.format`

Default: `"pdf"`. One of `"pdf"`, `"jpeg"`, `"tiff"`, `"png"`.

The file format. A PDF holds all pages and the text layer. JPEG and PNG are one file per page, numbered (`name-001.jpg`), unless the document has a single page. TIFF holds all pages unless `output.split = 1`. An `OUTPUT` given on the command line selects the format by its extension, and `--format` sets this key.

```toml
format = "jpeg"
```

### `output.directory`

Default: `"."`. A path.

Where files are saved. `~` means your home folder, and `"."` is the folder `scansnap` was started in. The folder must exist; it is never created, so that a typo cannot make a stray folder, and it is checked before anything is scanned. The names already in this folder also shape the proposed name (`name.follow`). The option `--directory` sets this key.

```toml
directory = "~/Documents/Inbox"
```

### `output.split`

Default: `0`. An integer from 0.

For PDF and TIFF: start a new file every this many pages, numbered like `name-001.pdf`, `name-002.pdf`. `0` puts the whole document in one file. Use it to scan a stack of two-page forms in one go.

```toml
split = 2
```

### `output.color_resolution`

Default: `"scan"`. `"scan"` or one of `150`, `200`, `300`, `600`.

Stores gray and color pages at this resolution when it is below the page's scan resolution (`scan.resolution`), in every output format; at or above it, and with `"scan"`, nothing changes. Black-and-white pages always keep the scan resolution. Each stored pixel is a weighted average of the scanned pixels around it, so the halftone screen of a printed photo is smoothed toward an even tone instead of turning into a moiré pattern. Text recognition reads the page before it is reduced, and in a PDF the page size and the text layer stay as they are. Gray pages with `image.depth` below 8 keep their 16 or 4 shades. Image files record the lower resolution, so their size in inches may differ from the scan's by part of a pixel.

This is how ScanSnap Manager's automatic mode stores documents (text pages in black and white at 300 dpi, color and gray pages at 200 dpi), and at 200 dpi a color page takes about half the space it takes at 300 dpi.

```toml
color_resolution = 200
```

### `output.overwrite`

Default: `false`. `true` or `false`.

With `false`, an existing file is never replaced: the new name gets a counter, `name.separator` and `name.counter_digits` digits starting at 2 (`letter.pdf`, then `letter_002.pdf`). The counter is chosen for every file the save writes under the name (each file of a split, and the text sidecar), and the proposed name shown at the prompt already includes it. With `true`, a file of the same name is replaced, in one step where the volume can exchange two files. A save that fails after that puts the old file back; on a volume that cannot exchange files (exFAT, for example), the new file stays and the error names it.

```toml
overwrite = true
```

### `output.keep_raw`

Default: `"30d"`. `"always"`, `"never"`, or a duration in `h`, `d`, or `w`.

How long the raw pages of a session are kept in `~/Library/Caches/scansnap/sessions/`, so that `scansnap --reprocess` can rebuild a document with other settings. Older session folders are removed at the next start. With `"never"` the folder is removed after a successful save. A cancelled or failed session always keeps its folder.

```toml
keep_raw = "2w"
```

### `output.open`

Default: `false`. `true` or `false`.

Opens the saved files in their default application, such as Preview, as a double click in Finder would. A PDF is opened once its text layer is in, so the viewer never shows the file before it is replaced. The option `--open` sets this key.

```toml
open = true
```

### `output.pdf.color_compression`

Default: `"jpeg"`. One of `"jpeg"`, `"flate"`.

How gray and color pages are compressed in a PDF. JPEG is small and suits paper and photographs; Flate is lossless and several times larger.

```toml
[output.pdf]
color_compression = "flate"
```

### `output.pdf.quality`

Default: `80`. An integer from 1 to 100.

JPEG quality of gray and color pages in a PDF, on the usual scale of JPEG tools. At 80 a color letter page at 300 dpi comes to about 1 MB or less; lower values give smaller files with visible blocks around text.

```toml
[output.pdf]
quality = 70
```

### `output.pdf.mono_compression`

Default: `"g4"`. One of `"g4"`, `"flate"`.

How black-and-white pages are compressed in a PDF. CCITT Group 4 (`"g4"`) is the standard for faxed and scanned documents, about 50 KB per letter page at 300 dpi.

```toml
[output.pdf]
mono_compression = "flate"
```

### `output.pdf.metadata`

Default: `true`. `true` or `false`.

Writes the document's title, creation date, and keywords (sender and kind) from the name proposal into the PDF's properties, where Finder and Spotlight show them.

```toml
[output.pdf]
metadata = false
```

### `output.jpeg.quality`

Default: `90`. An integer from 1 to 100.

The quality of JPEG files (`output.format = "jpeg"`).

```toml
[output.jpeg]
quality = 95
```

### `output.tiff.compression`

Default: `"lzw"`. One of `"lzw"`, `"zip"`, `"jpeg"`, `"none"`.

How gray and color pages are compressed in a TIFF file. Black-and-white pages always use CCITT Group 4, whatever this says.

```toml
[output.tiff]
compression = "zip"
```

## `[name]`: the proposed file name

How a name is put together is explained in [naming.md](naming.md). In short: the destination folder's names decide the form where they share one, the document's text gives the content, and the keys below give the form otherwise. A name typed at the prompt, or an `OUTPUT` on the command line, replaces the proposal.

A template is text with fields in braces:

| Field | Value |
|---|---|
| `{date}` | The document's own date (such as the date of a letter), or the scan date when the document shows none |
| `{scan_date}`, `{scan_time}` | When the first sheet of the session was fed |
| `{title}` | A short title of the document, from its text |
| `{sender}` | Who the document is from, from its text |
| `{kind}` | The kind of document: letter, invoice, statement, ... |
| `{pages}` | The page count |
| `{profile}` | The profile's name, or `default` |
| `{n}` | A counter: the next free number from 1 (`photo_001`, `photo_002`) |

A date field may carry its own strftime format after a colon, in every template: `{date:%Y-%m}`, or `{date}_Tax_Notice_{date:%Y}`. Without one, `name.date_format` (or `name.time_format`) applies. Month and day names (`%b`, `%B`) are in English, whatever the system's language. The naming rules of `names.toml` have one more field, `{folder_year}` ([naming.md](naming.md#rules)).

### `name.template`

Default: `"{date}_{title}"`. A template with any of the fields.

The form of the name where the destination folder has no form of its own, or with `name.follow = false`. A field that cannot be filled (no title found, for example) makes the whole template fail, and `name.fallback` names the file instead. An unknown field is an error at start. The extension comes from `output.format`. The option `--name` sets this key, and a template given that way is used whatever the destination folder holds: the folder's form and series and the naming rules do not apply to that run.

```toml
template = "{date}_{sender}_{title}"
```

### `name.follow`

Default: `true`. `true` or `false`.

Gives the new name the form of the names already in `output.directory`. Where nearly all names there form one family, such as `2026-11-03_Water_Bill`, `2026-10-02_Water_Bill`, and so on, new documents are named exactly like it; otherwise the folder's general habits (where the date stands and in which format, how words are joined and capitalized) apply where most names agree. When the folder lies in a tree with one folder per year (`Taxes/2026/...`), the same folders of neighboring years are read too. With `false`, only the profile's keys decide the form. See [naming.md](naming.md).

```toml
follow = false
```

### `name.fallback`

Default: `"{scan_date}-{scan_time}"`. A template with any field but `{title}`, `{sender}`, and `{kind}`.

The name when the document gives nothing to name it by: no text, no language model, or no usable answer. It can only use fields that are always known; its `{date}` is the scan date. The default gives names like ScanSnap Manager's, `2026-12-03-10-15-22`. Names in this form are not taken as the folder's habit by `name.follow`.

```toml
fallback = "scan_{scan_date}_{n}"
```

### `name.extract`

Default: `true`. `true` or `false`.

Reads the title, sender, kind, and date of the document from its text with Apple's on-device language model (Apple Intelligence must be on), Nothing leaves the Mac. The model only chooses and fills fields; the code assembles the name, cuts each field to `name.max_words`, and drops a sender or number that is not in the text. It needs `ocr.enabled`. With `false`, names come from the templates with the always-known fields, and `{date}` is the scan date.

```toml
extract = false
```

### `name.examples`

Default: `20`. An integer from 0.

How many of the newest names in the destination folder the language model sees, so that its titles are worded like yours. `0` shows none.

```toml
examples = 40
```

### `name.instructions`

Default: `""`. A string.

Your own guidance for the language model, added to its instructions, such as `"Use German titles for German documents"` or `"Name the account holder as the sender for bank statements"`. It cannot change the form of the name, only the wording of the fields.

```toml
instructions = "Write titles in English, even for documents in other languages."
```

### `name.date_format`

Default: `"%Y-%m-%d"`. A strftime format.

The format of `{date}` and `{scan_date}` in templates: `%Y` year, `%m` month, `%d` day, `%b` abbreviated month name. A folder's own date format (with `name.follow`) wins over this one.

```toml
date_format = "%Y%m%d"
```

### `name.time_format`

Default: `"%H-%M-%S"`. A strftime format.

The format of `{scan_time}`. Colons are removed from names (Finder shows them as slashes), hence the dashes.

```toml
time_format = "%H%M"
```

### `name.separator`

Default: `"_"`. A string without `/`.

Joins the words inside `{title}`, `{sender}`, and `{kind}`, and comes before a counter added on a collision. A folder's own habit (with `name.follow`) wins over this one. `""` joins the words as CamelCase.

```toml
separator = " "
```

### `name.max_words`

Default: `6`. An integer from 1.

The most words of each field taken from the document, so that names stay short.

```toml
max_words = 4
```

### `name.ascii`

Default: `true`. `true` or `false`.

Turns names into plain ASCII (`Müller` becomes `Mueller`, `é` becomes `e`) and removes characters that cause trouble in file names (`/ \ : * ? " < > | %`). With `false`, letters with accents and other scripts stay; the troublesome characters are removed either way. A family's fixed text, copied from existing names, is kept as it is.

```toml
ascii = false
```

### `name.counter_digits`

Default: `3`. An integer from 1 to 9.

The digits of a counter, both `{n}` in a template and the counter added when a name exists (`letter_002`).

```toml
counter_digits = 2
```

### `name.rules`

Default: `true`. `true` or `false`.

Applies the naming rules of `names.toml` in the configuration directory (`~/.config/scansnap/names.toml`): phrases that identify a document, and the template such a document is named by. A rule that applies outranks a family, the folder's general form, and `name.template`; `OUTPUT` and `--name` outrank rules. The rules need `ocr.enabled`. They are described in [naming.md](naming.md#rules). With `false`, the profile ignores the file. `--show-config` ends with how many rules the file holds and how many can apply to the destination.

```toml
rules = false
```

## A complete example

`~/.config/scansnap/default.toml`, for letters and bills filed into an inbox folder:

```toml
description = "Letters and bills: searchable PDF, named from the content"

[ocr]
languages = ["en-US", "de-DE"]

[output]
directory = "~/Documents/Inbox"
keep_raw = "2w"

[name]
template = "{date}_{sender}_{title}"
instructions = "Use German titles for German documents."
```

Profiles for other jobs (photo prints, receipts, cards, originals to archive) start best from the [example profiles](#example-profiles).
