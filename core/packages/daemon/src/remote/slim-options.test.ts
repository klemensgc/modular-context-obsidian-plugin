/** Opcje pytania na telefonie: telefon odpowiada indeksem opcji, więc dwie różne opcje nigdy nie wyglądają tak samo. */
import test from "node:test";
import assert from "node:assert/strict";
import type { DockAgent } from "../core/dock-server";
import { buildAgentDetail, optionsOf } from "./slim";

const labelsOf = (opts: { label: string; description?: string }[]) => opts.map((o) => o.label + (o.description ? ` | ${o.description}` : ""));

test("options that differ only by path stay distinct on the phone", () => {
  const row = {
    id: "c:11112222-3333-4444-8555-666677778888", sessionId: "11112222-3333-4444-8555-666677778888", name: "Ops", group: "needs",
    kind: "interactive", provider: "claude", where: "Terminal · ttys004", ageMs: 1000, lastActive: 1, closed: false, empty: false,
    request: { id: "req-00000001", type: "question", tool: "AskUserQuestion", summary: "",
      questions: [{ question: "Where should I deploy?", options: [{ label: "Deploy to /srv/prod/app" }, { label: "Deploy to /srv/staging/app" }], multiSelect: false }] },
  } as unknown as DockAgent;
  const d = buildAgentDetail(row, 2000, null, []);
  const labels = labelsOf(d.question!.parts[0].options);
  assert.notEqual(labels[0], labels[1]);
  assert.deepEqual(labels, ["Deploy to /srv/prod/app", "Deploy to /srv/staging/app"]);
});

test("distinct options keep their short path labels", () => {
  assert.deepEqual(labelsOf(optionsOf([{ label: "Open /Users/me/a/notes.md" }, { label: "Open /Users/me/b/todo.md" }])), ["Open notes.md", "Open todo.md"]);
});

test("a different description keeps short labels", () => {
  const out = optionsOf([{ label: "Use /srv/a/app", description: "prod" }, { label: "Use /srv/b/app", description: "staging" }]);
  assert.deepEqual(labelsOf(out), ["Use app | prod", "Use app | staging"]);
});

test("labels that stay equal after the full text get the option number", () => {
  const long = "x".repeat(300);
  const out = labelsOf(optionsOf([{ label: long + "a" }, { label: long + "b" }, { label: "Other" }]));
  assert.equal(new Set(out).size, 3);
  assert.ok(out[0].endsWith("(option 1)") && out[1].endsWith("(option 2)"), JSON.stringify(out));
  assert.equal(out[2], "Other");
});
