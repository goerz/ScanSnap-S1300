# Naming rule fixture

`rule-vectors.json` holds synthetic cases for the naming rules of `names.toml` (see [Docs/naming.md](../../../Docs/naming.md)). Every phrase, folder, and name in it is made up.

| Key | Cases |
|---|---|
| `match` | A phrase and a text, and whether the phrase is found: case, accents, spacing, punctuation, ligatures, and recognition errors (one for every eight letters and digits of the phrase) |
| `in` | A rule's `in` and a destination folder, and whether the rule may apply there; `~` is the folder given as `home` |
| `folder_year` | A destination folder and the year `{folder_year}` takes, or null |
| `rules` | A list of rules, the text of a document's pages, its destination, and the date the fixed rule picked; the rule that applies (counted from 1) and the name it gives, or null |

The comparison key of a phrase or a text is its compatibility decomposition in lower case, without combining marks, with ß as ss, and with letters and digits only. A phrase is found where some stretch of the text's key is within k edits of the phrase's key, with k the length of the phrase's key divided by 8, rounded down.
