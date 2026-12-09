---
title: Template — Session Record
status: stable
updated: 2026-11-15
---

# Template: Session Record

A session record is the short note of what happened in one working session with an AI agent. It is `type: sesja`: **write-once**. You write it at the end of the session and never edit it afterwards; the next session gets its own file. Records carry no staleness budget.

**Privacy:** a session record carries no file contents, no quotes from tool output, no amounts and no secrets. Describe what changed, not what the files say. The lint (`content-denylist`) blocks money, evaluations, phone numbers and keys in `_sessions/`.

## Naming convention

`_sessions/YYYY-MM/YYYY-MM-DD-{agent}-{slug}.md`, where `{agent}` is `claude-code` or `codex`.

Example: `_sessions/2026-06/2026-06-12-claude-code-first-ingest.md`

---

## Template

```markdown
---
title: [Short title]
type: sesja
data: [YYYY-MM-DD]
agent: claude-code
---

# [Short title]

## Goal
[What the owner asked for, in one or two sentences]

## Done
- [What changed, file by file or step by step: `path/file.md` — created / updated / moved]

## Result
[Where it ended: what works now, what is left, what waits for the owner's decision]
```

---

## When to create

- After every session where more than 3 files were modified
- After finishing a plan
- When the owner asks for it
