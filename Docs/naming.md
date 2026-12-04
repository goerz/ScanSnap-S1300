# How a file name is proposed

When a session ends, `scansnap` proposes a name for the document and prints it above the prompt; Enter accepts it, and a typed name replaces it. The proposal comes from two sources: the names already in the destination folder (`output.directory`), which decide the form, and the document's text, which gives the content. A name given as `OUTPUT` on the command line, or typed at the prompt, is used as it is.

The form is chosen in this order, and the first that applies wins:

1. **A rule** of yours, from `names.toml`, if the document's text holds its phrases.
2. **A family of names**, if the folder holds little else.
3. **The folder's general form**, if most of its names share one.
4. **The template**, `name.template`.
5. **The fallback**, `name.fallback`, when the document gives nothing to name it by.

With `-v`, a line beginning `name:` says which of these applied and why.

All examples on this page are invented.

## Rules

Rules are your own word on what a document is called. They live in one file, `~/.config/scansnap/names.toml` (next to the profiles), which is read on every run and applies whatever the profile, since what a document is called does not depend on how it was scanned:

```toml
# ~/.config/scansnap/names.toml
[[rule]]
match = ["Riverton Water", "Amount Due"]
template = "{date}_Water_Bill"

[[rule]]
in = "~/Documents/Taxes"
match = ["Form 1099-INT", "Example Bank"]
template = "1099-INT_{folder_year}_Example_Bank"

[[rule]]
match = ["Example Bank", "Statement Period"]
template = "Example_Bank_Statement_{date:%Y-%m}"
```

A rule applies when every phrase in `match` occurs in the recognized text of the document's first three pages. Case, accents (`ü` and `u` are the same, as are `ß` and `ss`), line breaks, spacing, and punctuation do not count, and neither do word boundaries: "Water Bill" is found in "Tidewater Billing". Since recognition makes mistakes, one wrong, missing, or extra character is allowed for every eight letters and digits of a phrase: a phrase of up to seven must match exactly, "Riverton Water Authority" (22) may have two wrong. Phrases are plain text, not patterns. Only the new document's text is compared; the names in the folder play no part.

`in` limits a rule to a folder and the folders below it, so the same document can be named differently in different places. The path may start with `~`, and a `*` stands for one folder name or a part of one: `~/Documents/Taxes/*/Receipts` is that folder under every year. Case counts as written. Without `in`, a rule applies everywhere.

Rules are tried in the order written, and the first that applies wins, so a rule with `in` goes before the general rule it is an exception to. Its template is used exactly as written. It takes the fields of `name.template`, a date field may carry its own format (`{date:%Y-%m}`), and rules have `{folder_year}` in addition: the year named by the destination folder or its nearest parent whose whole name is a year. In a tree with one folder per year, that is usually the year a name should carry (a tax form for 2026 arrives in January 2027). A rule with `{folder_year}` where no folder on the path is named for a year is skipped, and the next rule is tried.

The date of a rule's name is picked by a fixed rule, not by the language model: the first date in the upper third of the first page, else the first date on that page, else the scan date. Dates on later pages are left out: they are mostly terms and instructions. A rule whose template needs only dates and fixed text therefore works without the model, gives the same name every time, and is known as soon as the first page's text is. A template with `{title}`, `{sender}`, or `{kind}` waits for the model as any other.

An unknown key in a rule, an empty `match`, a phrase without letters or digits, or an unknown field in a template is an error at start. With `-v`, a `name:` line says which rule applied and which phrases were found, and `--show-config` says how many rules the file holds and how many can apply to the destination. `name.rules = false` in a profile turns rules off, and `OUTPUT` or `--name` outrank them for one run.

## Families

Many folders hold series of documents named the same way, where only a date or a number changes from one to the next:

```
Utilities/
├── 2026-09-02_Water_Bill.pdf
├── 2026-10-01_Water_Bill.pdf
├── 2026-11-03_Water_Bill.pdf
├── Acme_Power_Statement_2026-10.pdf
└── Acme_Power_Statement_2026-11.pdf
```

These are two families: `DATE_Water_Bill` and `Acme_Power_Statement_YEAR-MONTH`. A family is two or more names that share their fixed text (which must contain a letter) and differ only in parts of these kinds:

- a date, in any of the common forms (`2026-11-03`, `20261103`, `03.11.2026`, `11-03-2026`, `2026-11`, `2026_Q3`, `Nov_2026`, ...);
- a year (`2025`), a quarter (`Q3`), or a month name (`March`, `Mar`, `märz`), standing on its own;
- a number of three or more digits, such as an account or invoice number (`Invoice_10234`).

A family names a new document only where the folder holds little else: it needs at least three members, and they must be at least four fifths of the names read for the destination (the folder's own, and those of neighboring years, see below). The folder above has two series, three water bills of five names, so neither applies there. A folder of nothing but water bills continues its series, and so does one with a stray file among a dozen bills. A folder with two series, or with one series among other documents, applies none: the document is named by the folder's general form or the template, because the tool cannot tell from the text alone which series, if any, a new document belongs to. Measured on real archives, guessing that from the text gave a wrong series to many one-off documents, and a wrong series looks right at a glance, while a plain name is obviously one to check.

Where a family applies, the new name is made exactly like the family's: the fixed text is copied as it stands, the date is written in the family's own format, a number keeps the family's zero padding, and a month name keeps its language, length, and capitals. A water bill dated December 2, filed in a folder of water bills, becomes `2026-12-02_Water_Bill.pdf`, whatever `name.template` and `name.separator` say.

### Parts that follow a rule

Some parts follow from the date or the folder instead of the document's text. In a tax tree with one folder per year,

```
Taxes/
├── 2025/
│   └── Bank/
│       ├── 1099-INT_2025_Example_Bank.pdf
│       └── Example_Bank_Statement_2025-12.pdf
└── 2026/
    └── Bank/
        ├── 1099-INT_2026_Example_Bank.pdf
        └── Example_Bank_Statement_2026-12.pdf
```

the year in `1099-INT_YEAR_Example_Bank` is always the year of the folder the file is in, even though the form arrives in the following January. The tool finds such rules from the names themselves: a part's value can be the folder's year, the document date's year (or the year before or after it), the document date's month, or a fixed table from the document's month (a statement dated in January names the December before, say). A rule needs at least two names that agree with it and none against it. A number with no rule is taken from the text only when exactly one number there begins like the family's numbers. A part that can be filled neither way means the family does not apply to this document. With `-v`, the `name:` line names each rule, such as `year from the folder's year, as in all 3 names`.

### Folders by year

When the destination folder lies in a tree with one folder per year, month, or day (named `2026`, `2026-11`, or `2026-11-03`), the tool also reads the same relative folder in up to five neighboring years, newest first: for `Taxes/2026/Bank`, it reads `Taxes/2025/Bank`, `Taxes/2024/Bank`, and so on. A family that so far has only one member this year, or none, is then found from earlier years. The neighbor folders are only read, never written.

## The folder's general form

When no family applies, the folder's names may still agree on a general form: where the date stands (first, last, or not at all) and in which format, what joins the date to the rest, what joins the words, and how they are capitalized. Each of these is settled on its own when at least 70% of at least five names that show it agree. For example, in a folder of names like

```
2026-10-14_Dentist_Appointment.pdf
2026-10-20_Request_for_Information.pdf
2026-11-02_Car_Registration_Renewal.pdf
...
```

a new document gets the date first as `2026-12-03`, joined by `_`, words joined by `_` and capitalized: `2026-12-03_Lease_Renewal_Offer.pdf`. The words come from the document's title. Where the folder capitalizes its words, a title printed all in capitals is capitalized the same way (`Spring_Sale`, not `SPRING_SALE`), while a single word in capitals among others is taken for an acronym and stays (`IRS_Notice`).

Whatever the folder does, a title, sender, or kind from the document is first freed of capitals used for emphasis: a word in capitals that is in macOS's English word list, with three letters or more, is put in title case, and a function word such as `FOR` or `THE` in lowercase. `SUMMARY OF BENEFITS FOR Northwind 403(b) Plan` becomes `Summary of Benefits for Northwind 403(b) Plan`. Acronyms are not in the word list and stay (`IRS`, `USPS`, `HOA`), as do two-letter words such as `IT` and `US`, and letters next to digits (`W2`). Names in the fallback's form (scans named by date and time) do not count. The folder's form is used only when it settles where the date stands; otherwise the template applies.

## The template and the fallback

Without a family or a general form, or with `name.follow = false`, the name comes from `name.template`, by default `{date}_{title}`; [configuration.md](configuration.md) lists the fields. Every field of the template must have a value: if the title is missing, the whole template fails rather than giving a name with a gap.

The fallback, `name.fallback`, takes over when nothing else gives a name: the pages have no readable text, the language model is not available, or it gave no usable answer. It uses only fields that are always known, by default the scan date and time: `2026-12-03-10-15-22.pdf`.

## What the language model decides, and what the code decides

The document's text is read by Apple's on-device language model (`name.extract`; Apple Intelligence must be on, and nothing leaves the Mac). It sees the text of the first page, or of up to three pages when the first is a cover sheet with little text, together with:

- the dates found in the text, as a numbered list;
- the newest names of the folder, as examples of your wording (`name.examples`), and your own guidance (`name.instructions`).

The model chooses which of the listed dates is the document's own date, or none, and writes the title, the sender, and the kind of document in its own words. The title is asked for in the document's language, which the code finds first (with Apple's NaturalLanguage, among the languages of `ocr.languages` when that is a list) and names in the question, so that a logo misread as a character of another script does not turn the title of an English letter into Japanese. It cannot invent a date, because the answer is restricted to the list. It is not asked about families.

The code then decides everything else, and checks the answer:

- The form of the name, from the family, the folder, or the template, as above.
- A family's fixed text and formats, and the parts that follow a rule.
- Whether a family applies, by its share of the folder's names alone, and whether its parts can be filled. When they cannot, the name falls through to the folder's form or the template, and `-v` says why.
- A sender whose words do not all occur in the text is dropped, and so is a number in the title or kind that does not.
- Each field is cut to `name.max_words` words, turned into ASCII with `name.ascii`, and stripped of characters that file names should not have.
- A counter is added if the name is taken, unless `output.overwrite` is set.

The date in a proposed name is the date found in the document: the date of a letter or a statement, and for a check the date written on it, even when the date it was cashed would suit you better; type the name to use another. When the model picks no date, or the text has none, `{date}` is the scan date, and the proposal says so: `proposed name: 2026-12-03_Lease_Renewal_Offer.pdf (date: today, none found in the document)`.

The model starts on the proposal as soon as enough text is recognized, usually a few seconds after the first sheet, while the rest of the stack is still feeding. A later page can change it, and the proposal is printed again when it does. Pressing Enter before it is ready waits for it. The proposal is saved in the session folder, so `--reprocess` into the same folder proposes the same name.

### When the content filter refuses

The language model's content filter declines some documents when asked for a structured answer, often letters about insurance, health, or legal matters. The tool then asks once more for a plain-text answer in a fixed line format, which it parses and checks the same way. `-v` reports this as `plain answer ... (structured refused by the content filter)`. If both are refused, or no answer comes within 20 seconds, the fallback names the file.
