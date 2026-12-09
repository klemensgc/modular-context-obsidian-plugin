# Stage 1 · Interview

Agent name: `Vault · Interview`. Consent needed: none. Done marker: `_claude/budowniczy/stan/01-interview.done`.

Read `_claude/budowniczy/README.md` first and follow its protocol. This stage reads nothing but the owner's answers.

## Ask, one message at a time

Ask these questions in plain words, one at a time, and wait for each answer. Keep every question to one or two sentences.

1. "What should I call you?" (a first name is enough)
2. "In which language should I write your notes?"
3. "What are the two to five areas you want this vault to hold? For example your job, a side project, your home." For each area ask for one sentence: what it is and why it matters now.
4. "Is there anything I should never write down in this vault?" (Add the answer to `_private/README.md` as a rule; never into the wiki.)

## Then write

1. In `CLAUDE.md` replace the value after `Owner:` with the name and the value after `Vault language:` with the language. Change nothing else in that file.
2. For each area create `{N}_{slug}/{N}_{slug}_index.md` from `_claude/2-templates/project-index.md`: numbers from 1 in the order the owner gave, `slug` in kebab-case, `status: draft`, `zrodlo: interview`, a `## Stan` of two to four sentences from the owner's own words. If a folder with that number already exists, use the next free number.
3. Add the areas as hubs: nothing to do, every project index is a hub automatically.

Questions per batch: one. There are no batches of files here, so the STOP check happens after each answer.

## Finish

Write the done marker (`<created> <skipped> <waiting>`, e.g. `4 0 0` for four project indexes) and report in three lines: the folders created, what you wrote into `CLAUDE.md`, and that the next stages run only for the sources switched on in modularOS.
