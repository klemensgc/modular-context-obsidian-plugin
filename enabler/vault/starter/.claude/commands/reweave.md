---
description: Updates the neighbours of recently changed modules — finds modules that should carry the same fact, proposes concrete edits (update, link, challenge, split) and applies the safe ones after the owner agrees.
argument-hint: [module path, or nothing for the modules changed in the last commit]
---

# Reweave — update the neighbours

A fact written into one module often belongs in its neighbours too: the project index, a related module, a person card. You find those places and propose the edits. Answer in the vault language from `CLAUDE.md`.

## Input

- With a path: that module.
- Without: the `.md` files changed in the last commit (`git show --name-only --format= HEAD`) plus uncommitted changes (`git status --short`).

## Steps

1. For each source module collect neighbours: wiki-links out, backlinks in (`Grep` for its name), shared `owner:`/`osoby:` edges, the project index. Skip `_transcripts/`, `_claude/`, `_workspace/`, `_private/` and files with `status: archive`.
2. For each neighbour compute the staleness ratio from git (days since the last commit without the `Meta: true` trailer, divided by the budget: hub 7, `modul` 60, `osoba` 180). Hand the ratios to the `reweave-scanner` agent; it cannot run git itself.
3. `reweave-scanner` proposes one action per neighbour:
   - **UPDATE** — the neighbour states something the source has made out of date; rewrite that sentence in `## Stan`;
   - **LINK** — the neighbour should point at the source; add a `[[wiki-link]]`;
   - **CHALLENGE** — the neighbour contradicts the source and it is not clear which is right; never edit, it is a question for the owner with both versions;
   - **SPLIT** — the neighbour is too big or mixes topics; a recommendation only.
4. Show the table of proposals. Apply UPDATE and LINK after the owner agrees (one "yes" for the whole table is enough). Never apply CHALLENGE or SPLIT yourself.
5. Drafts (`status: draft`) are not promoted; a reweave edit keeps the draft status.

## Report

Changed files, the questions from CHALLENGE, the SPLIT recommendations, a proposed commit message. No commit without approval.
