# Modular context: the method

[Back to the README](README.md)

modularOS shows you what your agents are doing. Modular context is about what they work from: a vault of Markdown
files, kept in git, opened in Obsidian and in Claude Code. You curate the sources and make the calls; the agent does
the bookkeeping. This page is version 2.0 of the method. The setup agent in the Obsidian plugin works from the same
text, in [`onboarding-prompt.ts`](core/packages/shared/src/skills/onboarding-prompt.ts); the starter vault that the
app's setup creates (menu bar icon › **Get started…**) lives in [`enabler/vault/starter/`](enabler/vault/starter/).

## Three layers

**Sources → Wiki → Schema** (credit: Andrej Karpathy, "LLM Wiki").

1. **Sources.** The curated raw material. Immutable: read, never rewritten. Transcripts sorted by category, plus a
   backlog folder that acts as the inbox.
2. **Wiki.** Not a pile of topic documents. A graph of typed entities: every node has a type, a schema, exactly one
   legal home in the tree, and typed edges to other nodes. Project folders, each with an index file as its entry
   point.
3. **Schema.** The contract the wiki is written under, written so a machine can check it: `CLAUDE.md` (the map plus
   the rules nothing may undo), one schema file per type, and the hooks that enforce them.

The layers are unchanged since the first version of the pattern. Two things changed: the middle layer became a typed
graph instead of a document collection, and the schema layer became executable code instead of a page of conventions.

```
                    you: curate sources, make the calls, ask
                                      |
+------------------------------ your vault (git) -------------------------------+
|                                                                               |
|   SOURCES                 ->   WIKI                    ->   SCHEMA            |
|   raw, write-once              typed graph                  the contract      |
|   _transcripts/                project folders              CLAUDE.md         |
|   _transcripts-backlog/        osoby/  _events/             _schemas/         |
|   (the inbox)                  entities + edges             lint + hooks      |
|                                                                               |
+-------------------------------------------------------------------------------+
          ^ reads                       ^ writes back                 | checks every write
          |                             |                             v
+-------------------------------------------------------------------------------+
|                         your agent: Claude Code or Codex                      |
+-------------------------------------------------------------------------------+
```

## Entities, not notes

> A note has no type. An entity does.

Six types in three families. The schema identifiers are the method's own words, some of them Polish; they are part of
the contract and stay the same in every vault language.

| Type | Schema value | Family | Home in the starter vault | Edit contract |
|---|---|---|---|---|
| module | `type: modul` | knowledge | numbered project folders (`1_work/`) | living-state |
| deal | `type: deal` | knowledge | `_sales/pipeline/` | living-state while open, write-once after won or lost |
| person | `type: osoba` | people | `osoby/` | living-state |
| meeting | `type: spotkanie` | record of time | `_transcripts/{category}/` | write-once |
| event | `type: event` | record of time | `_events/YYYY/` | write-once |
| log | `type: log` | record of time | `_workspace/{YYYY-MM}/wN/` | write-once |

The starter vault adds a seventh write-once type, session (`type: sesja`), for records of work sessions with AI
agents in `_sessions/`.

Type is resolved by a MECE cascade in a fixed order. First match wins, so it is never a matter of taste:

```
log? -> spotkanie? -> event? -> osoba? -> deal? -> modul
        (meeting)               (person)           (module, the default)
```

In the starter vault the cascade starts one step earlier, with `sesja?`. A file without `type:` gets the type of its
folder (`_schemas/map.yaml`, `default-type`), so most files need no field at all. A `type:` is mandatory in the
knowledge tree: a new file there with no resolvable type is what the schema lint rejects. The inverse matters just as
much. A file that is not an entity (the standards, the runtime config, a folder map) carries no `type:`, because a
declared type hands a file a staleness budget, and the rulebook should never be reported as stale knowledge.

## Edges, not sentences

Instead of grepping prose for "what do we know about this person", you follow an edge. The frontmatter fields
`owner:`, `osoby:` (people), `uczestnicy:` (participants) and `dotyczy:` (concerns), and the wiki-links in the body,
point at entities, never at loose text. A name typed as prose is not an edge. A first name that matches two people
lands in an unresolved field (`uczestnicy-nierozpoznani:`) on purpose instead of being guessed.

> A graph whose edges are sentences is not a graph.

## Two edit contracts

**Living-state** (module, person): a state section kept current in place, plus a dated log. A fact from a
conversation is woven into the state. Instead of appending "(2026-07-24: ...)" or a Change History section, you
rewrite the sentence that is now wrong. "The file describes now, not its own archaeology."

```markdown
---
title: Pricing
type: modul
status: stable
owner: "[[osoby/first-last]]"
---

## Stan
Two plans. The annual plan is the default; the monthly plan stays for pilots.

## Log
### 2026-03-14
Annual plan made the default after the pricing review.
```

`## Stan` is the state section ("state" in Polish). Dated headings are legal only under `## Log`. The fields
`updated:` and `projekt:` are not written by hand: the pre-commit hook stamps them.

**Write-once** (meeting, event, log): written once, never edited. A transcript is evidence, not a working document.
A dated happening becomes its own event file, and it has to actually change the entity it points at through
`dotyczy:`. Otherwise the fact stays in the meeting summary. Without that threshold, "event" quietly becomes a way to
append to a module.

```markdown
---
title: Annual plan becomes the default
type: event
data: 2026-03-14
rodzaj: decyzja
dotyczy: "[[1_work/pricing]]"
osoby: "[[osoby/first-last]]"
---
```

The file name carries the date and the kind: `_events/2026/2026-03-14-decyzja-annual-default.md`.

**Deal crosses over**, and it is the only type that does: living-state while the deal is open, write-once from the
moment it is won or lost. Closing it freezes the record instead of tidying it, because the reason it went the way it
went is the part worth keeping.

> The split keeps the journal away from the state. Journals swell and nobody reads them. State stays short, and that
> is why it stays true.

## Where does this go?

There are exactly two legal answers: an entity under a schema, or a workspace folder with an expiry date. The test is
one sentence:

> will anyone edit this after the action ends? No -> workspace. Yes -> entity.

Deliverables, drafts and one-off reports go to `_workspace/{YYYY-MM}/wN/` (w1 is days 1 to 7, w2 days 8 to 14, w3
days 15 to 21, w4 the rest of the month). Everything else is an entity with a type and its one legal home.

## The schema is code

> A reminder in a prompt does not hold a contract up.

Three enforcement lines do: a PostToolUse hook, then pre-commit, then CI. A FAIL blocks the write instead of warning
about it. Changing a schema changes how the system behaves, so it gets reviewed like code, not like a note.

What the hooks enforce is the write contract, and only that: `type:` present and resolvable, `status:` within its
values (`stable | draft | needs-update | archive` for a module), dated headings only where they are legal, no `type:`
added to a raw transcript, no link from the wiki into a private tree, no bare operational numbers, a size budget for
hubs. Retired fields (`cadence:`, `audience:`, `depends-on:`) get a warning. Judgment calls stay judgment calls.

A vault gets that guarantee only once the hooks are installed. Where they come from depends on how the vault started:

- **A new vault from the app's setup** ships two of the three lines, not all three. `.claude/settings.json` runs
  `schema_lint.py --hook` after every Write or Edit, and `.githooks/pre-commit` stamps `updated:` and `projekt:`, then
  runs the lint on staged files; setup switches it on with `git config core.hooksPath .githooks` when it creates the
  vault. There is no CI line: the starter vault has no online copy by design. Hooks installed during a session do not
  run in that same session, so after a batch you run `python3 _claude/9-automation/schema_lint.py --all` by hand.
- **A vault you already have** gets no lint script and no pre-commit hook. Setup adds the vault builder's files and,
  only if the vault has none, a permissions file for Claude Code; nothing else in the vault is touched. The plugin's
  setup agent installs nothing on its own either. Until someone wires the first gate, the contract is agent
  discipline, and the agent is told to "say so plainly rather than implying a gate that is not there".

## Freshness comes from git, not from frontmatter

> An updated: field treated as a signal is a lie by the second week

People forget it, agents refresh it selectively, and one mass operation across a hundred files zeroes the whole
signal at once. So staleness is computed from repository history, separately per type: hubs 7 days, module 60,
person 180, active deal 30. Hubs are the project index files plus anything listed under `hubs:` in
`_schemas/map.yaml`. Meetings, events, logs and sessions are never stale.

Mechanical batches (sweeps, renames, lint fixes) are committed with `MC_SKIP_STAMP=1 git commit` and a `Meta: true`
trailer in the message, and drop out of the count. In the starter vault, `freshness.py --digest` runs at the start of
every Claude Code session and prints up to 12 lines: stale hubs, the backlog, drafts waiting. It is a to-do list for
that session.

## Numbers are pointers

The wiki holds qualitative intelligence: relationships, objections, the reason behind a decision. Operational numbers
live in whatever system is canonical for them, and the file keeps a pointer in one format:

```
N (as of YYYY-MM-DD, canon: SYSTEM)
```

The canonical system does not have to be a CRM: a spreadsheet, a billing dashboard, or one tab someone updates on
Fridays works the same, as long as the file names it. Instead of a bare number that was true once, the number carries
its provenance and its date. The starter lint fails a sentence like "12 customers live" written as a fact.

## Conventions

- Files are `kebab-case.md`. One index per folder, named `{folder}_index.md`. Wiki-links are the visible graph.
- `sources:` exists in one place only: the `-summary.md` file paired with a transcript. The transcript keeps whatever
  frontmatter it arrived with; a half-recognized name or a claim worth checking is resolved in the summary.
- Names in transcripts are often misheard. A name is true when it matches a file in `osoby/` or a module; a name that
  is not in the vault is a question for the owner, not a new card.
- Hubs have a size budget (25 KB in the starter vault). Past it, a hub splits into a short state hub plus child
  modules instead of growing.
- Anything irreversible (sending mail, pushing outside the vault, publishing) is shown as a draft and done by the
  owner.
- Git versions everything: a free changelog, blame and rollback.

## Onboarding: the agent scans your vault

In the Obsidian plugin, **Start Here →** opens a terminal tab, starts Claude Code and hands it the methodology with
one mission: scan. The vault may be anything: empty, a heap of notes, or a mature base. "Show, don't tell."

1. **Scan.** Does `CLAUDE.md` exist (read in full if it does)? Which top-level folders, how many `.md` files in each?
   Is there a sources layer, is the wiki a graph or just files, is there a schema layer with a linter and hooks?
2. **Diagnose** the weakest layer and say why:
   - no `CLAUDE.md`, no schema, no lint: the schema layer is missing, and every rule is a suggestion;
   - no source pipeline: nothing compounds, because nothing new arrives in a fixed shape;
   - "Flat files, no type:, no edges -> the wiki is documents, not a graph";
   - all three present, but state sections older than the logs: a maintenance gap, not a structure gap.
3. **Recommend** at most three actions, in order, each labelled with the layer it repairs. Done means one of: a
   schema a machine can check; one type real end to end; one source taken through the pipeline in front of you, with
   the entity it changed shown before and after.

The boundaries hold throughout. An existing `CLAUDE.md` is never rewritten silently, missing input is a question and
not a guess, files you have not seen are never mass-edited, and a convention in your vault that contradicts this
method is shown to you with both versions, for you to settle.

> whatever you build here, build it so that the schema is enforced by a hook rather than remembered by a prompt.

## Working with agents

Two habits follow from the same idea. Repeatable multi-agent work belongs in a deterministic graph (fan-out,
pipeline, adversarial verification, judge panel) rather than an open-ended loop: the plan lives in a script, the
intermediate results live in its variables, and the main session receives only the answer. And a skill is a contract
plus references, not a recipe: cut the procedure, keep the boundaries, the scope and the definition of done, and move
verification into scripted gates. Thinning a prompt is safe only where the hard rules already moved into hooks.

---

The three-layer pattern is Andrej Karpathy's "LLM Wiki". [Back to the README](README.md)
