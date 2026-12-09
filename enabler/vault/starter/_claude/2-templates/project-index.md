---
title: Template — Project Index
status: stable
updated: 2026-11-15
---

# Template: Project Index

Every project folder `{N}_{slug}/` has exactly one entry point: `{N}_{slug}/{N}_{slug}_index.md`. It is a hub (7-day staleness budget), so keep it short: what the project is, where it stands, and links to every module. Facts live in the modules, not here.

Folder names: a number and a short slug in kebab-case, e.g. `1_work/`, `2_side-project/`, `3_home/`. The number fixes the order in Obsidian's sidebar.

---

## Template

```markdown
---
title: [Project name]
type: modul
status: draft
zrodlo: interview
---

# [Project name]

## Stan

[Two to four sentences: what this project is, why it matters to the owner, where it stands now.]

## Modules

- [[{N}_{slug}/module-name]] — [one line: what this module holds]

## People

- [[osoby/first-last]] — [role in this project] (only cards the owner has confirmed)

## Log

### YYYY-MM-DD — [what changed in the project's structure]
```

---

## Rules

- `status: draft` until the owner has read and approved the index.
- Links are full paths (`[[1_work/roadmap]]`), because an index is read from everywhere.
- New module → add a line under `## Modules` in the same change.
