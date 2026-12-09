# Stage 2 · Files

Agent name: `Vault · Files`. Consent needed: `d.files`. Done marker: `_claude/budowniczy/stan/02-files.done`.

Read `_claude/budowniczy/README.md` first and follow its protocol.

## What you read

- The file list `files.manifest.tsv` in the scan folder named in `_claude/zgody.md`. modularOS made it from the folders the owner picked: one line per file with the path, size, date and kind, newest first, at most 300 files. Lines starting with `#` are comments.
- Only the files on that list, and only inside the folders listed under `d.files` in `_claude/zgody.md`. Never list or open other files in those folders, and never change, move or delete an original.

## How

- Batch size: 25 files. The checkpoint `stan/02-files.checkpoint` holds the number of the last manifest line you finished.
- `pdf`, `txt`, `md`, `csv`: read with the Read tool. `doc`, `docx`, `rtf`: read the text with `textutil -convert txt -stdout "<path>"` (Claude Code asks the owner the first time).
- A file that holds a password, token, key or card number: stop reading it, do not quote it, count it as skipped and name the file in the report (privacy rule 8).
- Money, health and evaluations of people: do not write them into the draft; mention in the report that the file has such content, so the owner can decide about `_private/`.

## What you write

For each file worth keeping, one draft in `_transcripts-backlog/files-{slug}.md`:

```markdown
---
title: [What this document is, in a few words]
status: draft
zrodlo: files
plik: [the original path]
---

# [Title]

[Up to 200 words in your own words: what the document says that matters, which area of the vault it belongs to, names of people and organisations as written in the document.]
```

Files that hold nothing worth keeping (empty, duplicates, receipts, installers' readmes) are counted as skipped, without a draft.

## Finish

Done marker with created / skipped / waiting, then the report from the protocol.
