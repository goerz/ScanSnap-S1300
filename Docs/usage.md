# Using scansnap

```
scansnap [OPTIONS] [OUTPUT]
```

One run is one session, and one session makes one document: a PDF, or a set of image files. Status and prompts go to stderr. The paths of the files written go to stdout, one per line, and nothing else does, so `open "$(scansnap)"` scans and opens the result.

## A session, step by step

```
$ scansnap
scansnap: waiting for the scanner (open the chute to power it on)
scansnap: ScanSnap S1300 connected, firmware loaded
scansnap: ready. Load paper and press Scan. Enter saves, Ctrl+C cancels.
scansnap: scanning, sheet 3 (6 pages)
scansnap: chute empty, 6 pages so far. Load more and press Scan, or save.
scansnap: proposed name: 2026-10-20_Request_for_Information.pdf
Save as: 2026-10-20_Request_for_Information.pdf
scansnap: single-sided: dropped 3 blank backs
scansnap: saved 3 pages
/Users/alex/Documents/Inbox/2026-10-20_Request_for_Information.pdf
```

1. **Start.** Quit ScanSnap Manager first if it is installed and running: it holds the scanner and nothing else can reach it. Run `scansnap`. If the scanner is off, the tool waits for it.
2. **Power on.** Open the paper chute; it is the scanner's power switch. The Scan button flashes blue while the scanner has no firmware, and turns solid blue the moment the tool has loaded it. A solid light after opening the chute is the sign that the tool is connected.
3. **Scan.** Load the paper face down, top edge first, and press the Scan button. The light flashes while the paper feeds. Pages are written to the session folder as they arrive and processed in the background: cropped, straightened, turned upright, cleaned, and read for their text.
4. **Add pages.** When the chute is empty, load more paper and press Scan again. Every batch is added to the same document.
5. **See the proposed name.** A few seconds after the first sheet, the proposed file name appears above the prompt, worked out from the document's text and the names already in the destination folder (see [naming.md](naming.md)). It is printed again whenever it changes. When the document's date could not be found, the line says so, for example `(date: today, none found in the document)`.
6. **Save.** The prompt holds the proposed name, and follows it while it changes, until you edit the line. Press Enter to save under it, or edit it or type another name first. A bare name goes into `output.directory`; a name with `/` or starting with `~` is a path; a missing extension comes from `output.format`, and another extension selects that format (`letter.jpg` saves JPEG). Enter on an empty line, or before the proposal is ready, waits for it and uses it. Ctrl+D on an empty line saves like Enter. Where stdin or stderr is not a terminal, the prompt reads `Save as (Enter for the proposed name):` and the line starts empty.
7. **After the save.** The file is written first, and the text layer is added as soon as the text recognition is done, usually within seconds. The session folder stays for `output.keep_raw` (30 days by default).

### Keys and signals

| Input | While waiting | While paper is feeding |
|---|---|---|
| Scan button | Scan the chute and add the pages | Ignored |
| Enter, Ctrl+D | Save under the proposed name | Save once the chute runs empty |
| A name, then Enter | Save under that name | Same, once the chute runs empty |
| Ctrl+C | Cancel: save nothing, keep the raw pages | Stop the feed after the sheet being read; keep it, and wait again. A second Ctrl+C cancels the session after that sheet |
| Closing the chute | Save (unless `scan.finish_on_close = false`) | Discard the sheet being read, then save |
| SIGTERM, SIGHUP | Save | Save once the chute runs empty |

Nothing is lost by cancelling: the raw pages are already in the session folder, and the cancel message prints the command that saves them later. Closing the terminal window sends SIGHUP and therefore saves.

### Editing the name

On a terminal, the line after the prompt is edited with the keys of a shell. Left and Right (Ctrl+B, Ctrl+F) move the cursor, Home and End (Ctrl+A, Ctrl+E) go to the start and the end, and Alt+Left and Alt+Right (Alt+B, Alt+F, or Ctrl with the arrows) move by words, where `-`, `_`, and `.` separate words. Backspace and Delete remove a character; Ctrl+W and Alt+D remove a word, Ctrl+U everything before the cursor, Ctrl+K everything after it, and Ctrl+Y puts back what was removed last. Up puts the proposed name back on the line, Down what was typed before. A pasted line break does not save.

While the prompt shows, a click on the line moves the cursor there. For that the tool takes the mouse from the terminal, so until the prompt is answered, selecting text and scrolling with the wheel need a modifier held down: Shift in WezTerm, kitty, and Ghostty, Option in iTerm2. Ctrl+Z does nothing while the tool reads keys, since a stopped session would leave the terminal in this mode.

If the save fails for a reason another name could fix (the folder of a typed path does not exist, say), the tool says so and asks again. There, the line holds the name that failed, Enter retries, Ctrl+C cancels, and Ctrl+D gives up and prints the `--reprocess` command.

Ctrl+C while the pages are being saved cancels the save: no file is left, under its final name or a temporary one, and the message prints the `--reprocess` command, with exit status 130. The same holds for a save by `--reprocess`. SIGTERM and SIGHUP (closing the terminal window) do not interrupt a save, which runs to its end. Ctrl+C while the text layer is being added after the save keeps the saved file without its text layer and prints the command that adds it.

## Options

Settings come from the built-in defaults, then the profile, then the command line; see [configuration.md](configuration.md) for every key. On the command line, options apply in the order typed, a later one overriding an earlier one: `--raw --rotate 180` turns the pages, `--rotate 180 --raw` does not.

| Option | What it does | Key |
|---|---|---|
| `OUTPUT` | Save under this path, relative to the current folder, instead of the proposed name. Its extension selects the format | |
| `-p`, `--profile NAME` | Use `~/.config/scansnap/profiles/NAME.toml`, or a file when `NAME` contains `/` or ends in `.toml`. The last one given counts | |
| `--duplex`, `--simplex` | Scan both sides, or the front only | `scan.sides` |
| `-r`, `--resolution DPI` | 150, 200, 300, or 600 | `scan.resolution` |
| `--color`, `--gray`, `--mono`, `--auto-color` | Store every page in color, gray, or black and white, or decide per page | `image.mode` |
| `--paper SIZE` | `auto`, a size name, or `"WIDTH x HEIGHT"` | `page.size` |
| `--rotate VALUE` | `auto`, 0, 90, 180, or 270 | `page.rotate` |
| `--auto-blank`, `--keep-blank`, `--drop-blank` | Which blank pages to leave out | `page.blank` |
| `--raw` | Turn off all page and image processing except the color mode; `page.rotate_back` follows `page.rotate` again | `[page]`, `[image]` |
| `--ocr`, `--no-ocr` | Recognize the text, or not | `ocr.enabled` |
| `--lang TAG[,TAG]` | Recognition languages, such as `en-US,de-DE` | `ocr.languages` |
| `-f`, `--format FORMAT` | `pdf`, `jpeg`, `tiff`, or `png` | `output.format` |
| `-d`, `--directory DIR` | Where files are saved | `output.directory` |
| `-n`, `--name TEMPLATE` | The name template, such as `"{date}_{sender}"`; it outranks the folder's names and the naming rules | `name.template` |
| `--open` | Open the result after saving | `output.open` |
| `-s`, `--set SECTION.KEY=VALUE` | Set any key for this run; the value is TOML. Repeatable | any |
| `--once` | Scan what is in the chute now, without the button, save, and exit. For scripts; needs no terminal | |
| `--reprocess SESSION` | Process and save a session again (below) | |
| `--skip-damaged` | With `--reprocess`: save the readable pages when a raw page is missing or damaged | |
| `--no-wait` | Exit with status 3 if the scanner is not connected, instead of waiting | |
| `--show-config` | Print the resolved settings as a TOML profile, with where each value came from, and exit | |
| `--list-profiles` | List the profiles with their descriptions, and exit | |
| `--list-sizes` | List the size names with their sizes and where each comes from (built in or `sizes.toml`), and exit | |
| `-q`, `--quiet` | Print only warnings and errors | |
| `-v`, `--verbose` | Print processing details, including where the proposed name's form came from | |
| `--version`, `-h`, `--help` | | |

Examples:

```sh
scansnap                              # scan with the default profile, save under the proposed name
scansnap -p photos                    # use profiles/photos.toml
scansnap --mono -d ~/Documents/Inbox  # black and white, into another folder
scansnap contract.pdf                 # save under this name in the current folder
scansnap --once --simplex             # scan the chute's contents front-only and exit
scansnap -s image.gamma=1.2 -s 'page.snap=["letter"]'
```

### Shell completions

`make completions` writes completion scripts for zsh, bash, and fish to `.build/completions/` and installs nothing. They complete the options, profile names after `--profile`, and size names (`auto`, the built-in ones, and those of `sizes.toml`) after `--paper`. The names are read from `~/.config/scansnap` each time you press Tab, so a new profile or size needs no new script. To use them, copy `_scansnap` into a folder on zsh's `fpath` (for example `~/.zfunc`, with `fpath=(~/.zfunc $fpath)` before `compinit` in `~/.zshrc`), `scansnap.bash` to `~/.local/share/bash-completion/completions/scansnap`, or `scansnap.fish` to `~/.config/fish/completions/`. A new shell picks them up.

## Sessions and `--reprocess`

Each session gets a folder `~/Library/Caches/scansnap/sessions/YYYY-MM-DD-HHMMSS/` holding the raw pages as the scanner delivered them, before any processing, with `session.toml` (the settings, the pages, and the version that scanned them) and, after processing, `processing.toml` (what was measured and done per page, and the version that processed them), the recognized text, and the proposed name. `log.txt` holds every message of the session as `-v` shows it, with its time, whatever the verbosity on the terminal, and ends with the exit status; each `--reprocess` appends its own messages, after a line that names it. A scan that came out wrong can therefore be judged from the folder alone. Folders older than `output.keep_raw` are removed when `scansnap` starts; a cancelled or failed session keeps its folder regardless.

`--reprocess SESSION` runs the processing and the save again on such a folder, with the profile and options given now. `SESSION` is a session folder, a session's name, or a file the tool wrote:

```sh
scansnap --reprocess ~/Library/Caches/scansnap/sessions/2026-12-03-101522   # after a cancel or a crash
scansnap --reprocess 2026-10-20_Request_for_Information.pdf --keep-blank    # keep the dropped pages
scansnap --reprocess letter.pdf --mono --set output.overwrite=true          # replace it in black and white
```

Given a file, the tool finds its session from the file's metadata (which survives renaming and moving) and writes the new file next to the old one under the same name, with a counter unless `output.overwrite` is set. The output is always rebuilt from the raw pages, so nothing is compressed twice and every setting can change. The name proposed during the session is recorded and proposed again for the same destination folder. If the session folder is gone, the tool says so and exits with status 1. For PDFs from elsewhere, see [existing-pdfs.md](existing-pdfs.md).

A session whose record lists a raw page that is missing, cut short, or too long is refused: nothing is saved, the folder stays as it is, the message names the page, and the exit status is 1. A document that silently lacks a page is worse than none. With `--skip-damaged` the readable pages are saved, each skipped page is named in a warning with its sheet and side, and the exit status is 0. While `--reprocess` runs, it holds the session folder, so the cleanup of another run cannot remove it.

## Output and exit status

Messages go to stderr, prefixed `scansnap:`. `-q` keeps only warnings and errors; `-v` adds details of the USB protocol, the processing of each page, the text recognition, and the name proposal. Warnings, such as a dropped page that held faint marks or a probable double feed, are always shown.

stdout gets the path of each file written and nothing else.

| Status | Meaning |
|---|---|
| 0 | Saved |
| 1 | Error, including a session that ended with no pages ("no pages scanned, nothing saved") and a save that failed without a terminal to ask for another name |
| 2 | A usage or profile error, such as an unknown key or a missing output folder; nothing was scanned |
| 3 | No scanner connected, with `--no-wait` |
| 130 | Cancelled with Ctrl+C |
