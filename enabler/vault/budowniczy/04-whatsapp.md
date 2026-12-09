# Stage 4 · WhatsApp

Agent name: `Vault · WhatsApp`. Consent needed: `d.whatsapp`. Done marker: `_claude/budowniczy/stan/04-whatsapp.done`.

Read `_claude/budowniczy/README.md` first and follow its protocol.

## What you read

Only the extract that modularOS made: the files `whatsapp/*.md` in the scan folder named in `_claude/zgody.md`, one file per chat the owner picked, messages from the last 30 days, at most 5000 messages in total. `whatsapp/manifest.tsv` lists them.

**Never open the WhatsApp database or anything in `~/Library` yourself**, and never ask for wider access. Phone numbers in the extract are already replaced with `[phone]` and unknown senders with `Contact 1`, `Contact 2` …; keep them that way.

## How

- Batch size: one chat. The checkpoint `stan/04-whatsapp.checkpoint` holds the file name of the last chat you finished.
- Secrets, money, health, evaluations of people: as in the README (rules 7 and 8).
- Quote at most one short line when the exact words matter; everything else in your own words.

## What you write

For each chat, one draft `_transcripts-backlog/whatsapp-{chat-slug}.md`:

```markdown
---
title: [Chat name] — what is going on
status: draft
zrodlo: whatsapp
---

# [Chat name]

[Up to 250 words: topics, decisions, open questions, who is involved, which area of the vault it belongs to.]
```

## Finish

Done marker with created / skipped / waiting, then the report from the protocol. Remind the owner in one sentence that the extract stays in the scan folder and is deleted by modularOS.
