# Stage 5 · Weave

Agent name: `Vault · Weave`. Consent needed: none of its own; it works only on drafts the earlier stages wrote. Done marker: `_claude/budowniczy/stan/05-weave.done`.

Read `_claude/budowniczy/README.md` first and follow its protocol.

## What you do

1. List the drafts in `_transcripts-backlog/` whose `zrodlo:` is `files`, `gmail`, `calendar` or `whatsapp`. Drafts from a source that is now OFF in `_claude/zgody.md` are left untouched and counted as skipped (the owner withdrew that consent).
2. Run `/process-files` on them (and `/process-transcripts` on real transcripts, if any are there). Everything it creates keeps `status: draft` and gets `zrodlo:` from the draft it came from.
3. **People.** Collect the people who appear in at least two drafts. Show the owner one list (name, where they appear, a proposed role) and ask which of them should get a card. Create cards in `osoby/` only for the names the owner confirms, as `status: draft`, `relacja:` from the owner's answer (`zespol`, `kontakt`, `kandydat` or `external`), plus `zrodlo:`. No phone numbers, home addresses or private handles.
4. **Project indexes.** Add every new module to its project index under `## Modules`.
5. **Commit proposal.** Show the list of new files and propose one commit with the message `Add: first build of the vault (drafts)`. Commit only after the owner says yes.

Batch size: 10 drafts. The checkpoint `stan/05-weave.checkpoint` holds the file name of the last draft you finished.

## Finish

Done marker with created / skipped / waiting, then a report the owner can act on: how many modules and cards were created as drafts, where to start reading in Obsidian, and that nothing is final until they approve it (change `status: draft` to `stable`, or ask you to).
