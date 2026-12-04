# Math test fixture

Reference data for `ocr.refine = "math"`, from one scanned document: a five-page list of symbols, printed from LaTeX and fed through the scanner. Pages 1 to 4 hold a table of 149 rows. Each row has a symbol cell (one or more formulas), a line of prose saying what the symbol means (56 of them with formulas inline), and a reference.

| Path | Content |
|---|---|
| `pages/gray/p1.png` ... `p5.png` | The pages as `scansnap` processes them, in gray at 300 dpi |
| `pages/mono/p1.png` ... `p5.png` | The same pages in black and white |
| `cells/gray/`, `cells/mono/` | The symbol cell of every row (`p2_07.png` is page 2, row 7), cut at 300 dpi with a 12 px margin, holding only that cell's ink |
| `lines/gray/` | The prose cell of every row, cut the same way |
| `boxes.json` | Where each row's cells lie on its page: `cell` and `line` as `[x, y, w, h]`, the bounding box of the cell's ink in page pixels (300 dpi, origin at the top left). A cut image adds 12 px on every side, so its ink starts at (12, 12) |
| `expected.json` | One entry per row: `id`, `page`, `latex` (the cell's LaTeX source, with the document's own macros), `unicode` (what the text layer should hold for the cell), `meaning_latex` and `meaning` (the same for the prose cell) |

The `unicode` values follow the notation of [Docs/configuration.md](../../../Docs/configuration.md) for `ocr.refine`: Greek letters as `unicode-math` gives them, accents as combining characters, scripts of digits and signs as Unicode sub- and superscripts and others with `_` and `^`.

The cells measure reading apart from finding regions on the page: a cell is shown to the reader, its LaTeX answer converted, and the result compared with `unicode`, spaces aside. A cell counts as right when every character and every script position match. In the cuts, large pieces of ink went to the nearest text line and small pieces (accents, dots, commas) to the line whose large pieces they are nearest to; assigning every piece to the nearest line center puts the hat of a capital letter into the row above.

The tests that ask Apple's on-device language model need Apple Intelligence and take minutes, so they run only with `SCANSNAP_MATH_MODEL=1`:

```
SCANSNAP_MATH_MODEL=1 swift test --filter MathModelAccuracy
```

Measured with macOS 27.2 when the fixture was made: 136 of 149 cells right from the gray cells, 123 from the black-and-white ones, and 16 for Vision's own reading.
