# Existing PDFs

The `scansnap` tool builds a PDF from the raw pages of its own scan session, and `--reprocess` rebuilds it from those pages for as long as the session is kept. It does not edit other PDFs. This page shows how to bring a PDF from any other source (an old scan, a file from another scanner or another computer) close to what `scansnap` writes, with three existing tools: [OCRmyPDF](https://ocrmypdf.readthedocs.io/), [qpdf](https://qpdf.readthedocs.io/), and [Ghostscript](https://ghostscript.readthedocs.io/).

Every command here was run on scanned PDFs in color, gray, and black and white, with OCRmyPDF 17.14.2, its plugin `ocrmypdf-appleocr` 0.4.2, qpdf 12.4.1, Ghostscript 10.08, and Tesseract 5.5.3 on macOS 27. "Images unchanged" below means that the image data in the output was compared with the input and was identical byte for byte.

## Installing the tools

```sh
uv tool install ocrmypdf --with ocrmypdf-appleocr
brew install qpdf ghostscript tesseract
```

The plugin makes OCRmyPDF read text with Apple's Vision framework, the recognizer that `scansnap` uses, so the text comes out the same. With it, adding a text layer needs neither Tesseract nor Ghostscript. Tesseract is needed only for `--rotate-pages`, and Ghostscript for the two Ghostscript commands below.

## Adding a text layer

```sh
ocrmypdf --ocr-engine appleocr --appleocr-recognition-mode accurate -l eng \
    --output-type pdf --optimize 0 in.pdf out.pdf
```

This corresponds to `ocr.enabled = true`. The page images stay unchanged, the text is invisible, and the file grows by a few kilobytes per page. On a five-page test document it found 2,079 words where `scansnap` found 2,070 on the same pages.

What the options do:

- The engine `--ocr-engine appleocr` is Apple's recognizer, used instead of Tesseract.
- The mode `--appleocr-recognition-mode accurate` is the one that `scansnap` uses. Without it, the plugin uses Live Text on current versions of macOS, which is a different recognizer and found slightly fewer words in the test.
- The language is named with a three-letter code, as in `-l eng`. Repeat the option for several languages (`-l eng -l deu`); the form `eng+deu` is refused. With `-l und`, Vision detects the language, which corresponds to `ocr.languages = "auto"`.
- A plain PDF is written with `--output-type pdf`. The default is PDF/A, which also left the images unchanged in the test.
- Image optimization is turned off with `--optimize 0`, so that nothing is compressed a second time.

## Files that already have text

Without further options, OCRmyPDF refuses a file in which any page already has text.

- Add `--skip-text` to read only the pages that have none. Pages with text stay as they are.
- Add `--redo-ocr` to replace an existing invisible text layer, including one that `scansnap` wrote.

To remove a text layer without adding a new one:

```sh
ocrmypdf --mode strip --output-type pdf --optimize 0 in.pdf out.pdf
```

This removes invisible text only and leaves the images unchanged. Ghostscript does the same more bluntly:

```sh
gs -q -o out.pdf -sDEVICE=pdfwrite -dFILTERTEXT in.pdf
```

It also left the images unchanged in the test (JPEG and CCITT), but it removes all text, visible text included, and rewrites the rest of the file. Use it for scans only.

## Rotating pages

To turn pages you know to be wrong, use qpdf. It changes the page's rotation and nothing else:

```sh
qpdf in.pdf out.pdf --rotate=+90:2        # turn page 2 clockwise by 90 degrees
qpdf in.pdf out.pdf --rotate=+180:3-5,8   # turn pages 3 to 5 and 8 upside down
```

To let the text decide, as `page.rotate = "auto"` does, add `--rotate-pages` to the OCRmyPDF command. It needs Tesseract, which detects the orientation, and it also changes only the rotation of the page.

One case went wrong in testing: a page that already carried a wrong rotation of 90 degrees was turned upright, but lost most of its text layer in the same run (70 of 541 words). A page scanned sideways without such a rotation came out complete. If a file has rotations set that look wrong in a viewer, reset them first and then run OCRmyPDF:

```sh
qpdf in.pdf fixed.pdf --rotate=0:2-3      # pages 2 and 3 back to their stored orientation
```

Either way, compare the number of words per page afterwards (`pdftotext -f 2 -l 2 out.pdf - | wc -w`).

Where `scansnap` turns the pixels of a page, these tools set the page's rotation instead, which every viewer honors.

## Straightening pages

Adding `--deskew` to the OCRmyPDF command straightens tilted pages. Unlike everything above, it renders each page anew and compresses it again, so a JPEG page loses a little quality. In `scansnap`, the raw page is straightened before it is compressed for the first and only time. Use `--deskew` only where the tilt disturbs.

## Removing pages

```sh
qpdf in.pdf --pages . 1-2,4-z -- out.pdf  # everything except page 3 (z is the last page)
```

## Finding blank pages

No existing tool does what `page.blank` does. For a clean black-and-white scan, Ghostscript's ink coverage is a usable guide:

```sh
gs -q -o - -sDEVICE=inkcov in.pdf
```

It prints one line per page with the share of the page that is inked. In the test, full pages of text were between 0.04 and 0.06 and a page with a few lines at 0.01. For color and gray scans it does not work: paper that is not pure white counts as ink, and every page is reported as fully covered. Remove the pages you identify with qpdf as shown above.

## What cannot be done afterwards

Cropping to the sheet, snapping to a paper size, correcting the feed geometry, choosing between color, gray, and black and white, whitening the paper, removing print that shows through, recognizing a single-sided stack, and proposing a name all work from the raw scan: the backing around the sheet, the unclipped tones, and the two sides of each sheet as a pair. A finished PDF no longer has them. For scans made with `scansnap`, `--reprocess` redoes all of these with other settings.

## Checking a result

```sh
pdfimages -list out.pdf      # one line per image: size, color, and compression
pdftotext out.pdf - | wc -w  # number of words in the text layer
pdffonts out.pdf             # an invisible text layer shows up as a font
```

These are part of Poppler (`brew install poppler`).
