# What happens to a page

Every side of every sheet goes from the scanner's raw frame to a page in the saved file through the steps below, in this order. The raw frame is kept in the session folder, so all of this can be done again later with other settings (`scansnap --reprocess`). Processing runs in the background while the scanner feeds, two sheets at a time, so saving after Enter takes almost no time.

## 1. The raw frame

The scanner reads both sides in one pass with two sensors, one above and one below the paper, at the chosen `scan.resolution`. What it delivers for a side is a frame the full width of the feed (about 8.7 in), from a little before the sheet's leading edge to a little after its trailing edge, with the gray plastic backing around the sheet. The tool takes the frame as the scanner sends it, sorts the sensor's interleaved pixels into order, and applies the scanner's own calibration of black and white levels. This frame is what the session folder keeps, one file per side (`sheet-003-front.ppm`).

## 2. Streaks

A speck of dust on the glass in front of a sensor shows as a thin vertical line through every sheet, dark where the speck blocks the light, and light where a speck sat on the white strip while the scanner calibrated and was gone when it scanned. The frame shows the backing before the sheet (front) or after it (back); a column that is darker or lighter there than its neighbors is a candidate. It is repaired along the whole page only when the plain paper of the sheet shows it too, by the same share and all along the sheet. Lines printed along the feed are not touched: they are far darker than a speck makes a column, and they are missing from the backing. Debris that arrives with the sheet, or lies on the strip where the sheet covers it, shows in the backing but not on the paper, and is left alone too. On a page with little plain paper (a dense grid or a picture to the edges), a streak may stay unrepaired.

A column that reads off by the same share everywhere has the wrong gain. Its share is measured on the plain paper of the sheet, for each column of the streak and each color channel, and the column is divided by its gain, so that print in it, such as the edge of a ruled line, keeps its contrast. A reading clipped at full white is only a lower bound; it takes the value filled in from its neighbors where that is higher. A column off by 30 percent or more, as behind dust that blocks most of the light, is filled in from its neighbors instead. With `-v`, each page names the columns corrected by their gain and those filled in, with their shares.

A light column 5 percent or more above the paper shows as a line on plain paper, and gets a warning to clean the strip. The calibration holds for the whole batch, so the same columns come back on every sheet: the warning is given once per run for each head, at the first sheet that shows such a column, and the sheets after it, like fainter light columns, are named with `-v` only. `image.streaks` turns all of this off.

## 3. The edge bands

Each sensor leaves a band of slightly different brightness where the sheet enters or leaves it: a dark band along the top of each front, a light one along the bottom of each back. They are measured against the paper next to them and evened out, so that a white page is white to its edges.

## 4. Finding the sheet

With `page.size = "auto"`, the sheet is whatever differs from the gray backing, in brightness or in color, so white, tinted, and dark paper are all found, and so is a photograph printed to the edge. The outline is fitted to the sheet's side edges and, from the scanner's own end-of-sheet report, its length. The two sides of a sheet share one outline: when one side shows no edges (a dark picture to the very edge, say), it takes them from the other side.

A sheet as wide as one of the `page.snap` sizes but longer than every snap size of that width by more than `scan.multifeed_tolerance` gets a warning that two sheets may have gone through together (`scan.multifeed`).

## 5. Straightening, cropping, and the size

A sheet that went in at a slant is straightened (`page.deskew`): by its side edges, or, where the sheet shows no edge, by its lines of text. Those are measured on the frame turned upright by the projection profile (Postl's method, in the form Leptonica uses), and only a clear peak counts, so that pictures and scattered marks do not tilt a page. It is then cut out along its outline (`page.crop`), with nothing of the sheet cut away.

When the measured size is within `page.snap_tolerance` of one of the `page.snap` sizes, the page is set to exactly that size, fed either way round: a letter comes out at exactly 8.5 × 11 in. The small difference in length is the feed's own error, so the page is rescaled along the feed rather than cropped. Other sheets, such as checks and receipts, keep their measured size, so one document can hold pages of several sizes. A fixed `page.size` is the last step, after all of the processing below: the finished page is placed in the middle of a white page of that size (upright as named, turned only where the page fits no other way), or cut to it around its middle, so that the paper color, the blank test, and the cleanup see the sheet as with `"auto"`.

With `page.dewarp`, the page is also straightened row by row. A sheet-fed scan is distorted along the feed only: each scan line is a straight, undistorted line across the sheet, and what changes from line to line is where the sheet was and at what angle. The sheet turns about a pivot upstream of the sensors, so its angle θ at a sensor and the slope of its sideways path there obey θ - l θ' = -slope, with l the distance from the pivot to the sensor (22.6 mm for the front sensor and 9.8 mm for the back one on the S1300). The side edges are traced from corner to corner and smoothed with a penalized spline that ignores torn corners and punched holes; their departure from a straight line is the sheet's sideways path, and the equation, integrated from the sheet's end toward its start, gives its angle at every row. Each row is shifted back by the path and turned back by the angle, about the column where the pivot is (11 mm right of the sensor's middle as the front sensor sees it), and the deskew takes its angle from the same edges. One edge is enough when it is traced over most of the sheet. A sheet as wide as the scan goes by the angles of its top and bottom edges instead, as a turn spread along the feed. This correction is added to the same single resampling, and pages whose edges are not traced well enough are only deskewed.

The geometry of this scanner unit (how its two sensors lean, how its feed stretches the page) can be measured from printed charts and stored in `~/.config/scansnap/calibration/geometry.toml`; see the README.

## 6. Turning upright

With `page.rotate = "auto"`, the tool reads the text on a small preview of the page and turns it so the text stands upright, whichever way the sheet was fed. A side without readable text (a blank back, a photograph) takes the turn of its sheet's other side, so that both sides share their top edge. A fixed angle in `page.rotate` (and `page.rotate_back` for the backs) turns every page by that much instead.

Steps 5 and 6 are carried out in one resampling of the frame, so the page is interpolated once, not once per step.

## 7. The paper

With `image.background = "auto"`, a page on neutral paper (white or grayish) has its paper flattened to pure white, including the paper's grain and most of what shows through from the other side, while pale colors stay. Tinted paper and pages without a plain paper background, such as a check with a pattern or a photograph, keep their tones. The decision is per page.

## 8. Show-through

With `image.bleed_through`, print that shows through from the other side of a thin sheet is removed. The other side's continuous-tone page is mirrored the way that fits (left to right for a sheet turned over about its long side, top to bottom for its short side), allowing 0.5 mm of misregistration. A faint mark of this side is show-through when most of it lies on the other side's print, it is at most 0.6 as dark as that print, it is no larger than 25 mm square, and what surrounds it is paper; it is then brought to the paper's level, channel by channel, so that tinted paper keeps its tint. Only pages with paper on 80% of their area are treated. This is a simplified form of show-through cancellation (Sharma, IEEE Trans. Image Processing 10, 2001): instead of subtracting a scaled copy of the other side, it paints over the marks that copy explains.

## 9. Blank pages

Each page's ink is measured: marks of a dozen pixels or more, clearly darker than the paper, inside a margin of 0.3 in. On a back, marks that are the front's print showing through are left out. A page with less ink than `page.blank_threshold` counts as blank. Whether blank pages are left out is decided for the whole document when it is saved (`page.blank`): with the default, a stack whose backs are all blank is saved single-sided. A dropped page that held faint marks, such as a pencil note, is named in a warning.

## 10. Color, gray, or black and white

With `image.mode = "auto"`, each page is stored in the smallest form that keeps what is on it: color when it has colored content away from its edges, gray when it has shades between ink and paper (photographs, shaded boxes), and black and white otherwise. A page also stays gray when black and white would lose faint marks of its own, such as pencil notes; a fold's crease and marks showing through from the other side do not count.

Black and white is decided by comparing each pixel with its surroundings (`image.binarize = "adaptive"`), which keeps faint print on uneven paper; `image.brightness` makes the result darker or lighter. With `image.text_contrast`, strokes on gray and color pages are darkened relative to the paper around them: wherever a closing of the page (its local maximum, then the local minimum of that, over a window of 2.5 mm) is at the paper's level, the pixel is part of a thin mark, and its brightness is set to the square of its share of that local paper. Large areas such as shaded boxes and photographs close to their own tone and are left alone. Gray and color pages then get `image.gamma`, and gray pages are rounded to 16 or 4 shades when `image.depth` is 4 or 2.

## 11. Cleanup

On gray and color pages, `image.dust` paints over specks of dust and lint: dots up to about half a millimeter, found as what a morphological closing (for dark specks) or opening (for light ones) removes, kept only where the area around is smooth and nothing else lies within a millimeter, and filled from their rim inward with the mean of their neighbors. On black-and-white pages, isolated specks smaller than `image.despeckle` pixels are removed. On every page, the shadow along the sheet's edges is painted over within `image.edge_fill`, as long as it touches the border and does not reach further into the page, so print close to the edge stays.

## 12. Text

Each kept page is read with Apple's Vision framework (`ocr.enabled`, `ocr.languages`, `ocr.pages`), in the background while the next sheets are processed. The recognized text and the position of every word are stored in the session folder. The text gives the name proposal its content (see [naming.md](naming.md)), and the saved PDF its text layer.

With `ocr.refine = "math"`, formulas are read again once the file is saved with Vision's text layer. The page's ink is split into lines and runs: pieces of ink side by side whose centers lie close (so a subscript stays with its letter), with dots, commas, and accents joined to the letter nearest them, and a run ends at a gap wider than 0.6 of the line's height. Vision's words are placed on the runs they overlap. A run with at most two ordinary words (from the system's English word list, or seven letters and more) and no more of them than other tokens is a formula; a run with more words and a suspect token (a single capital, letters mixed with digits, a script the page does not otherwise use) is a line with formulas in it; all others are left alone. Each run is cropped from the gray page with a margin, the ink of other runs painted out, and read by the on-device model as LaTeX, which the code converts to Unicode. An answer is used only if it converts without unknown commands, holds only characters that can be mathematics, and predicts about as many pieces of ink as the run has (within 3 or 30 percent). Where Vision read plain text, the answer must hold something mathematical: a Greek letter, a subscript or superscript, an accent on a single letter, or a symbol that ordinary print does not use (not a minus sign, a bullet or dot, a bar, a degree sign, ×, a dash, an ellipsis, or a prime, and not an accented letter in a word, as in a name). Where the answer has the same letters and digits as Vision's text (case, spaces, punctuation, and symbols aside) and Vision's text is ordinary print, Vision's text stays, so phone numbers, addresses, and codes are never rewritten. Where Vision read nothing (logos, bullets, rules, pictures, handwriting), the answer is used only if it holds a Greek letter or a letter with a script or accent, and no word of three letters or more (letter-spaced or not). A lone stroke at least eight times as wide as tall, and ink without text within 6 mm of the page's edge (a form number printed sideways, a punch hole), are not read at all. Where Vision read another script, which is what it makes of many formulas, plain Latin may replace it. In a line with formulas, the answer is aligned with Vision's characters and only the stretches that differ and hold something mathematical replace Vision's words; ordinary words always stay, and a line whose answer differs in more than a fifth of them is not used. Every region read, with what Vision had, the answer, what was written, and why, is recorded in the session folder's `math/` folder, together with the system version. On the test scan of a list of symbols, 121 of 149 formulas come out exactly right (Vision alone: 8), and none of the lines without formulas changes.

## 13. The file

The pages are written in page order: in a PDF, black-and-white pages compressed with CCITT Group 4 (about 50 KB per letter page at 300 dpi) and gray and color pages as JPEG (`output.pdf.quality`), each page at its own size and resolution; gray pages with `image.depth` below 8 are stored with 4 or 2 bits per pixel and Flate. JPEG, PNG, and TIFF files are written with the settings of their sections. The file is written under a temporary name and moved into place, so an interrupted save never leaves a partial file under the final name.

The PDF is saved before its text is ready. When the text recognition is done, the text layer is added and the file replaced in one step: an invisible layer of the recognized words, each word placed over its image on the page, so that search, selection, and copying work in Preview and other readers. `ocr.sidecar` also writes the text next to the file. If recognition fails, the file stays as saved, without a text layer, and a warning says so.

With `-v`, every step reports what it measured and did for each page, and the session folder's `processing.toml` keeps the same record.
