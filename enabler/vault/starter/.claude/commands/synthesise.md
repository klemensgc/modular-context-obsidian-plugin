---
description: Processes the whole backlog in one session — splits it into transcripts and other files, runs the phases of /process-transcripts and /process-files, answers the owner's focus notes, and ends with one report and one proposed commit.
argument-hint: [--dry-run] [focus notes: "- file name: what to look for"]
---

# Synthesise — the whole backlog at once

You take everything in `_transcripts-backlog/` in one session. Answer in the vault language from `CLAUDE.md`. The privacy rules in `CLAUDE.md` apply throughout.

This command does not repeat the logic of its siblings. Read them as the source of every phase:

- `.claude/commands/process-transcripts.md` for conversations;
- `.claude/commands/process-files.md` for everything else.

## Steps

1. **Phase 0 of both commands** once: `git status --short`, list the backlog, read `_claude/zgody.md`, split the backlog into transcripts and files.
2. **Focus notes:** if the owner gave notes like `- file: look for the budget decision`, attach each note to its file. They guide what you look for; they never widen what you may read.
3. **Transcripts first** (phases 1–3 of `/process-transcripts`), then **files** (phases 1–3 of `/process-files`). One shared list of open questions.
4. **One check** with `consistency-checker` over everything you touched.
5. **One report:** processed and skipped items, modules changed and created, people proposed as cards (wait for the owner's yes), answers to the focus notes, numbered open questions, one proposed commit message. No commit without approval.

With `--dry-run`: steps 1–2 and the plan of changes, nothing written.

If more than 3 files changed, write one session record (`_claude/2-templates/session-log.md`).
