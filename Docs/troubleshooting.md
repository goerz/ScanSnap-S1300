# Troubleshooting

Run with `-v` to see what the tool does step by step: the USB exchange with the scanner, the processing of each page, the text recognition, and how the name was proposed.

## The scanner is not found

`scansnap: waiting for the scanner (open the chute to power it on)` and nothing happens.

- The paper chute is the power switch: open it fully. The Scan button should light up blue.
- Check the cable, and try another USB port or cable. The S1300 draws its power over USB (or its AC adapter); a hub without its own power supply may not be enough.
- Check that macOS sees it: `system_profiler SPUSBDataType | grep -A3 -i scansnap` should list a device with product ID `0x11ed`.
- The scanner sleeps after a while with the chute open; pressing the Scan button or closing and reopening the chute wakes it.

With `--no-wait`, the tool exits with status 3 instead of waiting, which suits scripts.

## ScanSnap Manager holds the scanner

`scansnap: error: the scanner is in use by another program (ScanSnap Manager, usually)`, exit status 1.

Only one program can talk to the scanner at a time, and ScanSnap Manager claims it whenever it runs. Quit it (its menu bar icon, then Quit), and also quit any helper it keeps running in the background. Other scanning software, such as Image Capture or a SANE frontend, can hold it too. Then start `scansnap` again.

## The firmware is missing or wrong

`no firmware at /Users/alex/.config/scansnap/firmware/1300_0C26.nal`, or `... has md5 ..., expected ...; refusing to upload it`, exit status 1.

The scanner needs its firmware loaded every time it powers on, and the tool does not ship it. The README's Firmware section lists where to get `1300_0C26.nal` and how to check it. Put the file at `~/.config/scansnap/firmware/1300_0C26.nal`, or run `make firmware` and build again. A file with another checksum is refused, because uploading the wrong firmware can leave the scanner unusable until it is unplugged.

When the Scan button keeps flashing blue after the chute is open, no firmware has been loaded yet: the tool has not connected.

## Names come out as dates and times

The proposed name looks like `2026-12-03-10-15-22.pdf` (the `name.fallback`) instead of a name from the content. With `-v`, a line beginning `name:` says why:

- `no extractor, Apple Intelligence is turned off`: names from the content use Apple's on-device language model, which needs Apple Intelligence. Turn it on in System Settings, Apple Intelligence & Siri. The folder's naming habits still apply without it, but a title cannot be read.
- `the system language model is not ready yet (downloading)`: after Apple Intelligence is turned on, macOS downloads the model in the background. Wait and try again; `--reprocess` names a session again later.
- `this Mac cannot run the system language model`: the Mac does not support Apple Intelligence.
- `no answer within 20 s`, or `the content filter refused both answers`: the model did not give a usable answer for this document. The name falls back; type a name at the prompt instead.
- `no text to name by`: the pages had no readable text, such as a photograph or handwriting the text recognition could not read, or `ocr.enabled` is off.

The language model's content filter refuses structured answers for some documents, such as letters about insurance or health. The tool then asks once more for a plain answer, which `-v` reports as `plain answer ... (structured refused by the content filter)`; that is expected and the name still comes from the content.

## The name has the wrong form

The proposed name follows the names already in the destination folder (`name.follow`); [naming.md](naming.md) explains how. With `-v`, the `name:` line says where the form came from, for example `like 14 names such as 2026-11-03_Water_Bill` or `following 34 names in ~/Documents/Inbox: date first as 2026-12-03, words joined by _`. If the folder's habit is not what you want for this document, type the name at the prompt; to ignore folders altogether, set `name.follow = false`.

## A setting is refused

```
scansnap: error: /Users/alex/.config/scansnap/default.toml: image.mode: invalid value "bw". Allowed: "auto", "color", "gray", "mono"
```

Exit status 2, before anything is scanned. The message names the file or the option, the key, and the allowed values. Unknown keys and keys in the wrong section are refused the same way, so a typo cannot fall back to a default silently. `scansnap --show-config` prints every key with its allowed values, and [configuration.md](configuration.md) explains them.

A missing output folder is also refused at the start (`the output directory ... does not exist`), because it is never created: a typo cannot make a stray folder.

## The save was interrupted, or the session cancelled

Nothing scanned is lost: every page is written to the session folder in `~/Library/Caches/scansnap/sessions/` as soon as the scanner delivers it. A cancelled session prints the command that saves it, for example:

```
scansnap: cancelled, nothing saved. The 6 raw pages are in /Users/alex/Library/Caches/scansnap/sessions/2026-12-03-101522; to save them: scansnap --reprocess /Users/alex/Library/Caches/scansnap/sessions/2026-12-03-101522
```

Ctrl+C while the text layer is being added keeps the saved file without its text layer, and says how to add it:

```
scansnap: cancelled: letter.pdf is saved without the text layer; to add it: scansnap --reprocess 'letter.pdf' --set output.overwrite=true
```

A save is written under a temporary name and moved into place, so an interrupted save never leaves a damaged file under the final name. Session folders are kept for `output.keep_raw` (30 days by default); a cancelled or failed session always keeps its folder.

## A sheet that turned while it was fed

The warning `sheet 1 back turned while it was fed (its side edges bend by 19 px), so part of the page may come out crooked; scan it again` means the sheet slipped and turned partway through the feed, so no single angle straightens the whole page. Scan the sheet again, squarely against the guides. Such a sheet often also reads a few millimeters too long, so it may not snap to its standard size.

## A jam, or two sheets at once

On a paper jam or a read error, the pages completed so far are kept, the sheet being read is discarded, and the tool asks for the stack to be reloaded from that sheet. Before that, it reads whatever the scanner still sends, turns the lamp off, and checks that the scanner answers. If it does not, the session ends with exit status 1 and prints the `--reprocess` command for the pages scanned so far. A scanner that stops answering holds the tool for at most 36 seconds; the message printed on Ctrl+C says so. A sheet much longer than any standard size of its width gets a warning that two sheets may have gone through together (`scan.multifeed`); its pages are kept, so check the result and rescan if needed.

## Pages are missing or extra

- Blank backs are left out of single-sided documents by default (`page.blank = "auto"`). If any back has content, every page stays, so that fronts stay on odd pages. `--reprocess FILE --keep-blank` or `--drop-blank` changes the decision afterwards.
- A page with very little on it, such as a single stamp, can count as blank. A dropped page that held faint marks is always named in a warning; lower `page.blank_threshold` or use `--keep-blank`.
- A page that is upside down had too little text to tell its orientation; set `page.rotate` to a fixed angle for such documents.

## Text recognition or the language model stops answering

Vision and the system language model run in system services, which can stop answering, most likely on a busy Mac. Every wait on them has a limit, so a stuck service never holds a scan or a save: 60 s per page for text recognition, 30 s per page for turning a page upright by its text, 30 s per formula for `ocr.refine = "math"`, and 20 s for the question that proposes a name. A page whose recognition runs out of time gets no text, and a warning names it and says how to add the text later with `--reprocess`; the files are saved all the same, and the exit status stays 0. Since a service that stopped answering once is not likely to answer the next request, the pages after it in the same run are not sent to it and get the same warning. A formula the model does not read in time keeps Vision's text, and a name question that runs out of time falls back to the template.

## Reporting a problem

`scansnap --version` names the commit the tool was built from, as in `scansnap 0.1.0 (abc1234)`, with `-dirty` when the checkout had changes; a build outside a checkout shows only `0.1.0`. The session folder of the scan in question (`~/Library/Caches/scansnap/sessions/`, or the path that `-v` and the error messages print) holds what is needed to look into it: the raw pages, `session.toml` with the settings and the version that scanned, `processing.toml` with what was measured and the version that processed, and `log.txt` with every message of every run on it. With `output.pdf.metadata` on, a saved PDF names the version in its Producer field too.
